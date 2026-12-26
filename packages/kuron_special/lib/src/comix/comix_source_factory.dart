import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';
import 'package:native_dio_adapter/native_dio_adapter.dart';

import '../webview_proxy/webview_proxy_engine.dart';
import 'comix_adapter.dart';
import 'comix_alt_host_fallback.dart';
import 'comix_descrambler.dart';
import 'comix_mirror_discovery.dart';
import 'comix_network.dart';
import 'comix_site_key.dart';

// Factory wiring for comix-family sources (comix.li + mangafire.to).
//
// Each source gets an isolated [WebViewProxyEngine] (per-origin cipher/SiteKey
// cache) and a Dio stack mirroring keiyoushi `configureClient`:
// alt-host fallback -> retry -> descrambler -> image Origin/Referer policy.

final RegExp _mainBuildIdRegex = RegExp(r'^main-([a-z0-9]+)-');
final RegExp _secureImportRegex = RegExp(r'\./(secure-[\w-]+\.js)');
const Duration _siteKeyFailureCooldown = Duration(minutes: 1);

Future<ComixSiteKeyMaterial?> _refreshComixSiteKey({
  required Dio dio,
  required WebViewProxyEngine engine,
  required String baseUrl,
  required Logger logger,
}) async {
  try {
    final userAgent =
        dio.options.headers['User-Agent']?.toString() ??
        'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';
    final homeRes = await dio.get<String>(
      baseUrl,
      options: Options(responseType: ResponseType.plain),
    );
    final homeHtml = homeRes.data ?? '';
    final mainSrc = html_parser
        .parse(homeHtml)
        .querySelector('script[src*="/dist/main-"]')
        ?.attributes['src'];
    if (mainSrc == null || mainSrc.isEmpty) return null;
    final mainUri = Uri.parse(baseUrl).resolve(mainSrc);
    final lastSegment = mainUri.pathSegments.isNotEmpty
        ? mainUri.pathSegments.last
        : '';
    final buildId = _mainBuildIdRegex.firstMatch(lastSegment)?.group(1);
    final mainRes = await dio.getUri<String>(
      mainUri,
      options: Options(responseType: ResponseType.plain),
    );
    final secureName = _secureImportRegex
        .firstMatch(mainRes.data ?? '')
        ?.group(1);
    if (secureName == null) return null;
    final secureUri = mainUri.resolve(secureName);
    final secureRes = await dio.getUri<String>(
      secureUri,
      options: Options(responseType: ResponseType.plain),
    );
    final secureSource = secureRes.data ?? '';
    if (secureSource.isEmpty) return null;
    return await engine.readSiteKey(
      baseUrl: baseUrl,
      scriptSource: secureSource,
      buildId: buildId,
      userAgent: userAgent,
    );
  } catch (e) {
    logger.w('comix: siteKey refresh failed (${e.runtimeType})');
    return null;
  }
}

({Dio dio, ComixAltHostFallbackInterceptor altHostFallback}) _buildComixDio({
  required Dio base,
  required String baseUrlHost,
  required Logger logger,
}) {
  final dio = Dio(base.options.copyWith());
  dio.httpClientAdapter = base.httpClientAdapter;
  dio.interceptors.addAll(base.interceptors);
  final altHostFallback = ComixAltHostFallbackInterceptor(dio);
  dio.interceptors.add(altHostFallback);
  dio.interceptors.add(ComixRetryInterceptor(dio));
  dio.interceptors.add(ComixDescramblerInterceptor(logger: logger));
  dio.interceptors.add(ComixImageHeaderInterceptor(baseUrlHost: baseUrlHost));
  try {
    dio.httpClientAdapter = NativeAdapter(
      createCupertinoConfiguration: () =>
          URLSessionConfiguration.ephemeralSessionConfiguration(),
    );
  } catch (e) {
    logger.w('comix: Failed to attach NativeAdapter: $e');
  }
  return (dio: dio, altHostFallback: altHostFallback);
}

class ComixSourceFactory implements SourceFactory {
  ComixSourceFactory({
    required this._dio,
    required this._engine,
    required this._logger,
  });

  final Dio _dio;
  final WebViewProxyEngine _engine;
  final Logger _logger;

  @override
  String get sourceId => 'comix';

  @override
  ContentSource create(Map<String, dynamic> config) {
    final baseUrl = (config['baseUrl'] as String?) ?? 'https://comix.li';
    final parsedHost = Uri.tryParse(baseUrl)?.host ?? '';
    final host = parsedHost.isNotEmpty ? parsedHost : 'comix.li';
    final timeoutSeconds =
        (config['network'] as Map<String, dynamic>?)?['detailTimeoutSeconds']
            as int?;
    final stack = _buildComixDio(
      base: _dio,
      baseUrlHost: host,
      logger: _logger,
    );
    final mirrorDiscovery = ComixMirrorDiscovery(
      dio: stack.dio,
      logger: _logger,
    );
    DateTime? retryAfter;
    Future<ComixSiteKeyMaterial?> refreshKey() async {
      final now = DateTime.now();
      if (retryAfter != null && now.isBefore(retryAfter!)) return null;
      final material = await _refreshComixSiteKey(
        dio: stack.dio,
        engine: _engine,
        baseUrl: baseUrl,
        logger: _logger,
      );
      if (material == null) {
        retryAfter = now.add(_siteKeyFailureCooldown);
      } else {
        retryAfter = null;
      }
      return material;
    }

    return GenericHttpSource(
      rawConfig: {'baseUrl': baseUrl, ...config},
      dio: stack.dio,
      logger: _logger,
      adapterOverride: ComixAdapter(
        dio: stack.dio,
        engine: _engine,
        logger: _logger,
        defaultBaseUrl: baseUrl,
        configuredDetailTimeoutSeconds: timeoutSeconds,
        refreshSiteKey: refreshKey,
        mirrorDiscovery: mirrorDiscovery,
        altHostFallback: stack.altHostFallback,
      ),
    );
  }
}

/// MangaFire reactivation (Phase 5): sister platform of Comix sharing the
/// URL scheme (`/title/{slug}`) and community-upload model, so the same
/// WebView proxy + cipher + 3-tier pattern applies with an isolated engine.
class MangafireSourceFactory implements SourceFactory {
  MangafireSourceFactory({
    required this._dio,
    required this._engine,
    required this._logger,
  });

  final Dio _dio;
  final WebViewProxyEngine _engine;
  final Logger _logger;

  @override
  String get sourceId => 'mangafire';

  @override
  ContentSource create(Map<String, dynamic> config) {
    final baseUrl = (config['baseUrl'] as String?) ?? 'https://mangafire.to';
    final host = Uri.tryParse(baseUrl)?.host ?? 'mangafire.to';
    final timeoutSeconds =
        (config['network'] as Map<String, dynamic>?)?['detailTimeoutSeconds']
            as int?;
    final stack = _buildComixDio(
      base: _dio,
      baseUrlHost: host,
      logger: _logger,
    );
    return GenericHttpSource(
      rawConfig: {'baseUrl': baseUrl, ...config},
      dio: stack.dio,
      logger: _logger,
      adapterOverride: ComixAdapter(
        dio: stack.dio,
        engine: _engine,
        logger: _logger,
        defaultBaseUrl: baseUrl,
        defaultSourceId: 'mangafire',
        originKind: 'mangafire',
        configuredDetailTimeoutSeconds: timeoutSeconds,
      ),
    );
  }
}
