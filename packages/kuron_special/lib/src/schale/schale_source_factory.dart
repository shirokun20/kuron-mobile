import 'dart:async';

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';

import '../clearance/native_clearance_driver.dart';
import '../generic_bypass/generic_bypass_source_factory.dart';
import '../webview_session/webview_session_adapter.dart';

class SchaleSourceFactory implements SourceFactory {
  final Dio _dio;
  final Logger _logger;
  final SecureValueStore _secureStorage;
  final String _sourceId;

  /// Lazily resolves the config-driven bypass session (registry-backed in
  /// DI). Null when no session exists yet — delegation then falls through
  /// to the legacy clearance path below.
  final WebViewSessionAdapter? Function()? sessionAdapterProvider;
  final VideoStreamSniffer? videoStreamSniffer;
  final WebViewDomPageExtractor? webViewDomPageExtractor;

  SchaleSourceFactory({
    required this._dio,
    required this._logger,
    required this._secureStorage,
    this._sourceId = 'schale-network',
    this.sessionAdapterProvider,
    this.videoStreamSniffer,
    this.webViewDomPageExtractor,
  });

  /// Hybrid Koakuma-shape configs (API + `webviewDom` reader) must route
  /// through [GenericBypassSourceFactory] so the reader is wrapped in a
  /// `WebViewDomReaderSource` and API calls go through the bypass session;
  /// legacy schale-family configs (no `webviewDom`) keep the clearance path.
  static bool shouldDelegateToGenericBypass(Map<String, dynamic> config) {
    final network = config['network'];
    if (network is! Map || network['requiresBypass'] != true) return false;
    final scraper = config['scraper'];
    if (scraper is! Map) return false;
    final selectors = scraper['selectors'];
    if (selectors is! Map) return false;
    final reader = selectors['reader'];
    return reader is Map && reader['mode'] == 'webviewDom';
  }

  @override
  String get sourceId => _sourceId;

  @override
  ContentSource create(Map<String, dynamic> config) {
    if (shouldDelegateToGenericBypass(config)) {
      final sessionAdapter = sessionAdapterProvider?.call();
      if (sessionAdapter != null) {
        return GenericBypassSourceFactory(
          sourceId: _sourceId,
          dio: _dio,
          sessionAdapter: sessionAdapter,
          logger: _logger,
          videoStreamSniffer: videoStreamSniffer,
          webViewDomPageExtractor: webViewDomPageExtractor,
        ).create(config);
      }
    }
    final schaleDio = Dio(_dio.options);
    for (final interceptor in _dio.interceptors) {
      try {
        schaleDio.interceptors.add(interceptor);
      } catch (_) {}
    }
    final domainUrl = switch (_sourceId) {
      'hdoujin' => 'https://hdoujin.org/',
      _ => 'https://niyaniya.moe/',
    };
    //  switch catch-all masks typos in sourceId. Add a map/registry
    // when mapping grows beyond 2 sources so unknown IDs fail loudly at
    // construction instead of silently routing to schale.
    final clearance = ClearanceService(
      store: _secureStorage,
      driver: NativeClearanceDriver(logger: _logger),
      logger: _logger,
      sourceId: _sourceId,
      domainUrl: domainUrl,
    );
    schaleDio.interceptors.add(clearance.createInterceptor());
    unawaited(clearance.init());
    return GenericHttpSource(
      rawConfig: config,
      dio: schaleDio,
      logger: _logger,
    );
  }
}
