part of 'generic_rest_adapter.dart';

// Reader helpers: at-home payload retries, image URL parsing and proxying.
extension _GenericRestReader on GenericRestAdapter {
  Future<dynamic> _getAtHomePayloadWithRetry(
    String url,
    Map<String, dynamic> rawConfig, {
    int maxAttempts = 3,
    CancelToken? cancelToken,
  }) async {
    Object? lastError;
    StackTrace? lastStackTrace;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await _prepareRequest(rawConfig, referer: _getBaseUrl(rawConfig));
        final response = await _executeRequest<dynamic>(
          () => _dio.get<dynamic>(
            url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.json,
              headers: const {
                'Accept': 'application/json',
                // For unstable mobile networks this can reduce half-closed
                // keep-alive socket issues on subsequent retries.
                'Connection': 'close',
              },
            ),
          ),
        );
        return response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        lastError = e;
        lastStackTrace = StackTrace.current;

        if (attempt >= maxAttempts || !_shouldRetryAtHomeDioError(e)) {
          rethrow;
        }

        _logger.w(
          '$_sourceId at-home transient error, retrying '
          '($attempt/$maxAttempts): ${e.message}',
        );
        await Future<void>.delayed(Duration(milliseconds: attempt * 250));
      } catch (e) {
        if (e is DioException && e.type == DioExceptionType.cancel) rethrow;
        lastError = e;
        lastStackTrace = StackTrace.current;
        if (attempt >= maxAttempts) {
          rethrow;
        }
        _logger.w(
          '$_sourceId at-home unknown transient error, retrying '
          '($attempt/$maxAttempts): $e',
        );
        await Future<void>.delayed(Duration(milliseconds: attempt * 250));
      }
    }

    if (lastError != null) {
      Error.throwWithStackTrace(
        lastError,
        lastStackTrace ?? StackTrace.current,
      );
    }
    throw StateError('Unexpected at-home retry flow termination');
  }

  bool _shouldRetryAtHomeDioError(DioException e) {
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionError) {
      return true;
    }

    final message = (e.message ?? '').toLowerCase();
    if (message.contains('connection closed before full header') ||
        message.contains('connection reset by peer') ||
        message.contains('socket') ||
        message.contains('stream was terminated')) {
      return true;
    }

    final error = e.error;
    if (error is SocketException) return true;
    if (error is HttpException &&
        error.message.toLowerCase().contains(
          'connection closed before full header',
        )) {
      return true;
    }

    return false;
  }

  // Extract image URLs from the response.
  ///
  // Supports two modes:
  // 1. Direct JSONPath selector under `selectors['imageUrls']` or `selectors['images']`
  // 2. Template-based URL building via `selectors['imageUrlBuilder']` — used for sources
  //    like nhentai where image URLs must be constructed from `media_id` + page extensions.
  List<String> _parseImageUrls(
    dynamic data,
    Map<String, dynamic> selectors,
    Map<String, dynamic> rawConfig,
  ) {
    final configuredPaths = _extractResolvedAssetList(
      data,
      selectors,
      key: 'imagePaths',
      rawConfig: rawConfig,
      hostKey: 'image',
    );
    if (configuredPaths.isNotEmpty) {
      return configuredPaths;
    }

    final nhentaiV2Urls = resolveNhentaiV2ImageUrls(data, sourceId: _sourceId);
    if (nhentaiV2Urls.isNotEmpty) {
      return nhentaiV2Urls;
    }

    // Mode 2: imageUrlBuilder (template + per-page extension list)
    final builder = selectors['imageUrlBuilder'] as Map<String, dynamic>?;
    if (builder != null) {
      return _buildImageUrlsFromTemplate(data, builder);
    }

    // Mode 1: direct JSONPath selector
    final imageSelector =
        _selectorOrNull(selectors, 'imageUrls') ??
        _selectorOrNull(selectors, 'images');
    if (imageSelector == null) return const [];
    return _parser.extractList(data, imageSelector);
  }

  // Apply proxy URL transformation to image URLs if configured.
  ///
  // The proxy URL template should contain `{url}` placeholder which will be
  // replaced with the URL-encoded original image URL.
  ///
  // If `proxyPatterns` is specified, only URLs matching those patterns will be proxied.
  // If `proxyPatterns` is empty or not specified, all URLs will be proxied.
  ///
  // Example config:
  // ```json
  // "images": {
  //   "proxyUrl": "https://v2.doujindesu.fun/api/image-proxy?url={url}",
  //   "proxyPatterns": ["desu.photos", "cdn.doujindesu"]
  // }
  // ```
  List<String> _applyImageProxy(
    List<String> images,
    Map<String, dynamic> imagesCfg,
  ) {
    final proxyUrl = imagesCfg['proxyUrl'] as String?;
    if (proxyUrl == null || proxyUrl.isEmpty) {
      return images;
    }

    _logger.d('$_sourceId applying image proxy: $proxyUrl');

    final proxyPatterns =
        (imagesCfg['proxyPatterns'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        [];

    return images.map((imageUrl) {
      final shouldProxy =
          proxyPatterns.isEmpty ||
          proxyPatterns.any((pattern) => imageUrl.contains(pattern));

      if (!shouldProxy) {
        _logger.d('$_sourceId skipping proxy for: $imageUrl');
        return imageUrl;
      }

      final encodedUrl = Uri.encodeComponent(imageUrl);
      return proxyUrl.replaceAll('{url}', encodedUrl);
    }).toList();
  }
}
