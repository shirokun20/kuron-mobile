import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:logger/logger.dart';

/// Discovers active Comix mirror origins from the `comix.name` hub page with
/// strict HTTPS/`comix.<tld>` host validation and a bounded TTL cache.
class ComixMirrorDiscovery {
  ComixMirrorDiscovery({
    required this._dio,
    Logger? logger,
    this.hubUrl = 'https://comix.name/',
    this.cacheTtl = const Duration(hours: 6),
  }) : _logger = logger ?? Logger();

  final Dio _dio;
  final Logger _logger;
  final String hubUrl;
  final Duration cacheTtl;

  static const List<String> fallbackMirrors = [
    'https://comix.li',
    'https://comix.ws',
    'https://comix.st',
  ];

  static final RegExp _allowedHostPattern = RegExp(r'^comix\.[a-z]{2,}$');

  List<String>? _cachedMirrors;
  DateTime? _cachedAt;

  /// Returns validated mirror origins, falling back to [fallbackMirrors] on
  /// network errors or empty/invalid hub output. Rethrows cancellation.
  Future<List<String>> discover({
    CancelToken? cancelToken,
    bool forceRefresh = false,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(path: hubUrl),
        reason: cancelToken?.cancelError,
      );
    }
    final now = DateTime.now();
    if (!forceRefresh &&
        _cachedMirrors != null &&
        _cachedAt != null &&
        now.difference(_cachedAt!) < cacheTtl) {
      return _cachedMirrors!;
    }
    try {
      final response = await _dio.get<String>(
        hubUrl,
        cancelToken: cancelToken,
        options: Options(responseType: ResponseType.plain),
      );
      final parsed = parseHubHtml(response.data ?? '');
      final result = parsed.isNotEmpty ? parsed : fallbackMirrors;
      _cachedMirrors = List<String>.unmodifiable(result);
      _cachedAt = now;
      return _cachedMirrors!;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      _logger.w(
        'comix: mirror hub discovery failed (${e.response?.statusCode})',
      );
      return fallbackMirrors;
    } catch (e) {
      _logger.w('comix: mirror hub discovery error: $e');
      return fallbackMirrors;
    }
  }

  /// Extracts normalized, deduplicated `https://comix.<tld>` origins from
  /// `section[aria-labelledby=domains-title] a[href^=https://]`.
  static List<String> parseHubHtml(String html) {
    final document = html_parser.parse(html);
    final links = document.querySelectorAll(
      'section[aria-labelledby="domains-title"] a[href^="https://"]',
    );
    final seen = <String>{};
    final out = <String>[];
    for (final link in links) {
      final rawHref = link.attributes['href']?.trim() ?? '';
      final uri = Uri.tryParse(rawHref);
      if (uri == null || uri.scheme != 'https') continue;
      final host = uri.host.toLowerCase();
      if (host.isEmpty || !_allowedHostPattern.hasMatch(host)) continue;
      final origin = 'https://$host';
      if (seen.add(origin)) {
        out.add(origin);
      }
    }
    return out;
  }
}
