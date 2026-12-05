// Verification-only native Home client for OpenSpec `native-source-engine`
// task 1.4 (Dart half).
//
// Implements the pure-Dart [NativeHomeExecutor] seam from kuron_generic on
// top of the `kuron_native/source_engine` channel. Routes nicomanga@1.3.5
// Home through the engine only when the verification policy enables it;
// production stays on the Dart adapter until the integrated cutover.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';

typedef NativeSearchSessionRecovery = Future<Map<String, Object?>?> Function({
  required String sourceId,
  required Map<String, dynamic> config,
  required String recoveryUrl,
});

/// Channel-backed [NativeHomeExecutor] for the verification route.
///
/// Binds each fetch to its config revision (reconfigures on change),
/// issues one `execute` per call with a unique request id, and decodes the
/// normalized reply. Engine errors propagate: after dispatch there is no
/// Dart fallback. Screen cancellation aborts the in-flight request.
class NativeSourceHomeClient
    implements
        NativeHomeExecutor,
        NativeSearchExecutor,
        NativeDetailExecutor,
        NativeReaderExecutor {
  NativeSourceHomeClient({
    SourceEngineChannel? channel,
    this.logger,
    this._searchSessionRecovery,
  }) : _channel = channel ?? SourceEngineChannel();

  final SourceEngineChannel _channel;
  final Logger? logger;
  final NativeSearchSessionRecovery? _searchSessionRecovery;

  /// Last successfully configured revision per source.
  final Map<String, String> _configuredRevisions = {};

  /// Maximum number of staged page-1 submit results retained across sources.
  static const int _maxStagedSubmitEntries = 8;

  /// One-shot staged page-1 results from `submitForm` so popping back to the
  /// results screen consumes the already-fetched page without a duplicate fetch.
  final Map<String, _StagedSubmitEntry> _stagedSubmitResults = {};

  /// Monotonically increasing submit sequence per source to reject stale
  /// in-flight `submitForm` completions.
  final Map<String, int> _latestSubmitSequence = {};

  int _sequence = 0;

  @override
  Future<AdapterSearchResult> fetchHome({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required int page,
    OnCancelRegister? onCancel,
  }) async {
    if (page < 1) {
      throw ArgumentError.value(page, 'page', 'must be >= 1');
    }
    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    final requestId =
        'nse-$sourceId-home-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    onCancel?.call(() {
      unawaited(_channel.cancel(requestId: requestId));
    });
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'home',
      params: <String, Object?>{'page': page},
    );
    final data = reply.data;
    if (data == null) {
      // Unreachable: the channel decoder requires data on ok/partial.
      throw const FormatException('native home reply has no data');
    }
    final decoded = NativeHomeResultMapper.fromEngineData(
      data: data,
      sourceId: sourceId,
      page: page,
    );
    if (kDebugMode) {
      logger?.i(
        'NativeSourceHomeClient: op=home source=$sourceId rev=$configRevision page=$page count=${decoded.items.length}',
      );
    }
    return decoded;
  }

  @override
  Future<AdapterDetailResult> fetchDetail({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String contentId,
    String? language,
    String? scanGroup,
    OnCancelRegister? onCancel,
  }) async {
    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    final requestId =
        'nse-$sourceId-detail-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    onCancel?.call(() {
      unawaited(_channel.cancel(requestId: requestId));
    });
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'detail',
      params: <String, Object?>{
        'contentId': contentId,
        'language': ?language,
        'scanGroup': ?scanGroup,
      },
    );
    final data = reply.data;
    if (data == null) {
      // Unreachable: the channel decoder requires data on ok/partial.
      throw const FormatException('native detail reply has no data');
    }
    final decoded = NativeDetailResultMapper.detailFromEngineData(
      data: data,
      sourceId: sourceId,
      contentId: contentId,
    );
    if (kDebugMode) {
      logger?.i(
        'NativeSourceHomeClient: op=detail source=$sourceId rev=$configRevision chapters=${decoded.content.chapters?.length ?? 0} tags=${decoded.content.tags.length}',
      );
    }
    return decoded;
  }

  @override
  Future<NativeChaptersResult> fetchChapters({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String contentId,
    String? language,
    String? scanGroup,
    String? volume,
    int? page,
    int? offset,
    int? limit,
    String? pageToken,
    OnCancelRegister? onCancel,
  }) async {
    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    final requestId =
        'nse-$sourceId-chapters-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    onCancel?.call(() {
      unawaited(_channel.cancel(requestId: requestId));
    });
    final trimmedVolume = volume?.trim();
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'chapters',
      params: <String, Object?>{
        'contentId': contentId,
        'language': ?language,
        'scanGroup': ?scanGroup,
        if (trimmedVolume != null && trimmedVolume.isNotEmpty)
          'volume': trimmedVolume,
        'page': ?page,
        'offset': ?offset,
        'limit': ?limit,
        'pageToken': ?pageToken,
      },
    );
    final data = reply.data;
    if (data == null) {
      throw const FormatException('native chapters reply has no data');
    }
    final decoded = NativeDetailResultMapper.chaptersFromEngineData(
      data: data,
      sourceId: sourceId,
    );
    if (kDebugMode) {
      logger?.i(
        'NativeSourceHomeClient: op=chapters source=$sourceId rev=$configRevision count=${decoded.chapters.length} page=${decoded.currentPage} hasNext=${decoded.hasNext}',
      );
    }
    return decoded;
  }

  @override
  Future<NativeReaderResult> fetchReader({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String chapterId,
    Map<String, Object?>? sessionContext,
    Future<void> Function()? onAuthRequired,
    OnCancelRegister? onCancel,
  }) async {
    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    final requestId =
        'nse-$sourceId-reader-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    onCancel?.call(() {
      unawaited(_channel.cancel(requestId: requestId));
    });
    final engineChapterId = NativeReaderRoutePolicy.toNativeEhentaiChapterId(
      sourceId,
      chapterId,
    );
    final params = <String, Object?>{
      'chapterId': engineChapterId,
      if (sessionContext != null && sessionContext.isNotEmpty)
        'sessionContext': sessionContext,
    };
    final SourceEngineReply reply;
    try {
      reply = await _channel.execute(
        requestId: requestId,
        sourceId: sourceId,
        configRevision: configRevision,
        operation: 'reader',
        params: params,
      );
    } on SourceEngineException catch (e) {
      if (e.code == 'authRequired' && onAuthRequired != null) {
        await onAuthRequired();
      }
      rethrow;
    }
    final data = reply.data;
    if (data == null) {
      throw const FormatException('native reader reply has no data');
    }
    final decoded = NativeReaderResultMapper.fromEngineData(
      data: data,
      sourceId: sourceId,
      chapterId: chapterId,
    );
    if (kDebugMode) {
      logger?.i(
        'NativeSourceHomeClient: op=reader source=$sourceId rev=$configRevision pages=${decoded.resolvedPages.pages.length} ready=${decoded.resolvedPages.isDownloadReady} hasPrev=${decoded.chapterData.prevChapterId != null} hasNext=${decoded.chapterData.nextChapterId != null}',
      );
    }
    return decoded;
  }

  @override
  Future<AdapterSearchResult> fetchSearch({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required SearchFilter filter,
    OnCancelRegister? onCancel,
  }) async {
    final rawParams = parseRawQueryValues(filter.query);
    if (rawParams != null) {
      final staged = _consumeStagedSubmitResult(
        sourceId: sourceId,
        configRevision: configRevision,
        values: rawParams,
        page: filter.page,
      );
      if (staged != null) {
        if (kDebugMode) {
          logger?.i(
            'NativeSourceHomeClient: op=fetchSearch stagedHit=true source=$sourceId rev=$configRevision page=${filter.page} count=${staged.items.length}',
          );
        }
        return staged;
      }
    } else {
      final staged = _consumeStagedSubmitResult(
        sourceId: sourceId,
        configRevision: configRevision,
        values: <String, Object?>{'query': filter.query},
        page: filter.page,
      );
      if (staged != null) {
        if (kDebugMode) {
          logger?.i(
            'NativeSourceHomeClient: op=fetchSearch stagedHit=true source=$sourceId rev=$configRevision page=${filter.page} count=${staged.items.length}',
          );
        }
        return staged;
      }
    }

    final rawQueryVal = rawParams == null
        ? null
        : (rawParams['n'] ??
              rawParams['query'] ??
              rawParams['title'] ??
              rawParams['q']);
    final effectiveQuery = rawParams != null
        ? (rawQueryVal is List
              ? (rawQueryVal.isEmpty ? '' : rawQueryVal.first.toString())
              : (rawQueryVal ?? '').toString())
        : filter.query;

    return _executeList(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
      operation: 'search',
      page: filter.page,
      params: <String, Object?>{
        'query': effectiveQuery,
        'sort': filter.sort.name,
        'page': filter.page,
        if (rawParams != null && rawParams.isNotEmpty) 'values': rawParams,
      },
      onCancel: onCancel,
    );
  }

  @override
  Future<AdapterSearchResult> fetchTagFeed({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Tag tag,
    required int page,
    OnCancelRegister? onCancel,
  }) async {
    final targetVal = tag.targetValue ?? tag.sourceKey ?? tag.slug ?? tag.name;
    final targetKind = tag.targetFilterKind ?? tag.type;
    return _executeList(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
      operation: 'tagFeed',
      page: page,
      params: <String, Object?>{
        'tag': targetVal,
        'tagType': targetKind,
        'targetFilterKind': targetKind,
        'targetValue': targetVal,
        if (tag.sourceKey != null) 'sourceKey': tag.sourceKey,
        'page': page,
      },
      onCancel: onCancel,
    );
  }

  @override
  Future<Map<String, Object?>> fetchSearchForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    OnCancelRegister? onCancel,
  }) async {
    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    final requestId =
        'nse-$sourceId-searchForm-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    onCancel?.call(() {
      unawaited(_channel.cancel(requestId: requestId));
    });
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'searchForm',
      params: const <String, Object?>{},
    );
    if (kDebugMode) {
      final fields = (reply.data?['fields'] as List?)?.length ?? 0;
      logger?.i(
        'NativeSourceHomeClient: op=searchForm source=$sourceId rev=$configRevision fields=$fields',
      );
    }
    return reply.data ?? const <String, Object?>{};
  }

  @override
  Future<Map<String, Object?>> submitForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  }) async {
    final submitSeq = (_latestSubmitSequence[sourceId] ?? 0) + 1;
    _latestSubmitSequence[sourceId] = submitSeq;
    String newRequestId() =>
        'nse-$sourceId-submitForm-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    var activeRequestId = newRequestId();
    var cancelled = false;
    var dispatched = false;
    String? stagedKey;
    onCancel?.call(() {
      cancelled = true;
      if (stagedKey != null) {
        final current = _stagedSubmitResults[stagedKey];
        if (current != null && current.requestId == activeRequestId) {
          _stagedSubmitResults.remove(stagedKey);
        }
      }
      if (dispatched) {
        unawaited(_channel.cancel(requestId: activeRequestId));
      }
    });

    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    if (cancelled || _latestSubmitSequence[sourceId] != submitSeq) {
      return const <String, Object?>{};
    }
    dispatched = true;
    Future<SourceEngineReply> dispatch({Map<String, Object?>? sessionContext}) {
      return _channel.execute(
        requestId: activeRequestId,
        sourceId: sourceId,
        configRevision: configRevision,
        operation: 'submitForm',
        params: <String, Object?>{
          'values': values,
          'page': page,
          if (sessionContext != null && sessionContext.isNotEmpty)
            'sessionContext': sessionContext,
        },
      );
    }

    SourceEngineReply reply;
    try {
      reply = await dispatch();
    } on SourceEngineException catch (error, stackTrace) {
      final recovery = _searchSessionRecovery;
      if (error.code != 'authRequired' ||
          recovery == null ||
          error.recoveryUrl == null ||
          !_supportsCloudflareBypass(config)) {
        rethrow;
      }
      final Map<String, Object?>? sessionContext;
      try {
        sessionContext = await recovery(
          sourceId: sourceId,
          config: config,
          recoveryUrl: error.recoveryUrl!,
        );
      } catch (recoveryError) {
        logger?.w(
          'NativeSourceHomeClient: search session recovery failed '
          'source=$sourceId error=${recoveryError.runtimeType}',
        );
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (cancelled || _latestSubmitSequence[sourceId] != submitSeq) {
        return const <String, Object?>{};
      }
      if (sessionContext == null || sessionContext.isEmpty) rethrow;
      activeRequestId = newRequestId();
      try {
        reply = await dispatch(sessionContext: sessionContext);
      } on SourceEngineException {
        // Recovery is deliberately one-shot. Keep the native error visible;
        // never loop or fall back to Dart scraping after native dispatch.
        rethrow;
      }
    }
    if (cancelled || _latestSubmitSequence[sourceId] != submitSeq) {
      return const <String, Object?>{};
    }
    final data = reply.data ?? const <String, Object?>{};
    if (!cancelled &&
        _latestSubmitSequence[sourceId] == submitSeq &&
        _configuredRevisions[sourceId] == configRevision &&
        data['valid'] != false &&
        data['items'] is List) {
      final decoded = NativeHomeResultMapper.fromEngineData(
        data: data,
        sourceId: sourceId,
        page: page,
      );
      final key = _stagedKey(sourceId, configRevision, values, page);
      stagedKey = key;
      _stageSubmitResult(
        key: key,
        entry: _StagedSubmitEntry(
          requestId: activeRequestId,
          sourceId: sourceId,
          configRevision: configRevision,
          result: decoded,
        ),
      );
      if (kDebugMode) {
        logger?.i(
          'NativeSourceHomeClient: op=submitForm source=$sourceId rev=$configRevision page=$page staged=true count=${decoded.items.length}',
        );
      }
    } else if (kDebugMode) {
      logger?.i(
        'NativeSourceHomeClient: op=submitForm source=$sourceId rev=$configRevision page=$page staged=false valid=${data['valid'] != false}',
      );
    }
    return data;
  }

  static bool _supportsCloudflareBypass(Map<String, dynamic> config) {
    final network = config['network'];
    if (network is! Map) return false;
    if (network['requiresBypass'] == true) return true;
    final cloudflare = network['cloudflare'];
    return cloudflare is Map && cloudflare['bypassEnabled'] == true;
  }

  /// Parses `raw:k=v&...` query strings into an ordered values map,
  /// preserving repeated keys as `List<String>` and single keys as `String`.
  /// Returns null for non-`raw:` queries.
  static Map<String, Object?>? parseRawQueryValues(String query) {
    if (!query.startsWith('raw:')) return null;
    final body = query.substring(4);
    if (body.isEmpty) return const <String, Object?>{};
    final grouped = <String, List<String>>{};
    for (final part in body.split('&')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final key = Uri.decodeQueryComponent(part.substring(0, eq));
      final val = Uri.decodeQueryComponent(part.substring(eq + 1));
      (grouped[key] ??= <String>[]).add(val);
    }
    return {
      for (final entry in grouped.entries)
        entry.key: entry.value.length == 1
            ? entry.value.single
            : List<String>.unmodifiable(entry.value),
    };
  }

  /// Parses single-value `raw:k=v&...` query strings into a parameter map,
  /// returning null for non-`raw:` queries or repeated keys.
  static Map<String, String>? parseRawQueryParams(String query) {
    if (!query.startsWith('raw:')) return null;
    final body = query.substring(4);
    if (body.isEmpty) return const <String, String>{};
    final out = <String, String>{};
    for (final part in body.split('&')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final key = Uri.decodeQueryComponent(part.substring(0, eq));
      final val = Uri.decodeQueryComponent(part.substring(eq + 1));
      if (out.containsKey(key)) return null;
      out[key] = val;
    }
    return out;
  }

  void _stageSubmitResult({
    required String key,
    required _StagedSubmitEntry entry,
  }) {
    _discardStagedForSource(entry.sourceId, keepRevision: entry.configRevision);
    _stagedSubmitResults.remove(key);
    while (_stagedSubmitResults.length >= _maxStagedSubmitEntries) {
      _stagedSubmitResults.remove(_stagedSubmitResults.keys.first);
    }
    _stagedSubmitResults[key] = entry;
  }

  void _discardStagedForSource(String sourceId, {String? keepRevision}) {
    _stagedSubmitResults.removeWhere(
      (_, entry) =>
          entry.sourceId == sourceId &&
          (keepRevision == null || entry.configRevision != keepRevision),
    );
  }

  AdapterSearchResult? _consumeStagedSubmitResult({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> values,
    required int page,
  }) {
    _discardStagedForSource(sourceId, keepRevision: configRevision);
    return _stagedSubmitResults
        .remove(_stagedKey(sourceId, configRevision, values, page))
        ?.result;
  }

  static String _stagedKey(
    String sourceId,
    String configRevision,
    Map<String, Object?> values,
    int page,
  ) {
    final entries =
        values.entries
            .where((e) => e.key != 'p' && e.key != 'page')
            .where((e) => e.value is! List || (e.value as List).isNotEmpty)
            .map((e) {
              final raw = e.value;
              final List<Object> encodedValue;
              if (raw is List) {
                final items = raw.map((v) => (v ?? '').toString()).toList();
                encodedValue = items.length == 1
                    ? <Object>['scalar', items.single]
                    : <Object>['list', items];
              } else {
                encodedValue = <Object>['scalar', (raw ?? '').toString()];
              }
              return <Object>[e.key, encodedValue];
            })
            .toList()
          ..sort((a, b) => (a[0] as String).compareTo(b[0] as String));
    return jsonEncode(<Object>[sourceId, configRevision, page, entries]);
  }

  Future<AdapterSearchResult> _executeList({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String operation,
    required int page,
    required Map<String, Object?> params,
    OnCancelRegister? onCancel,
  }) async {
    if (page < 1) {
      throw ArgumentError.value(page, 'page', 'must be >= 1');
    }
    await _ensureConfigured(
      sourceId: sourceId,
      configRevision: configRevision,
      config: config,
    );
    String newRequestId() =>
        'nse-$sourceId-$operation-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    var activeRequestId = newRequestId();
    var cancelled = false;
    onCancel?.call(() {
      cancelled = true;
      unawaited(_channel.cancel(requestId: activeRequestId));
    });
    Future<SourceEngineReply> dispatch({Map<String, Object?>? sessionContext}) {
      return _channel.execute(
        requestId: activeRequestId,
        sourceId: sourceId,
        configRevision: configRevision,
        operation: operation,
        params: <String, Object?>{
          ...params,
          if (sessionContext != null && sessionContext.isNotEmpty)
            'sessionContext': sessionContext,
        },
      );
    }

    SourceEngineReply reply;
    try {
      reply = await dispatch();
    } on SourceEngineException catch (error, stackTrace) {
      final recovery = _searchSessionRecovery;
      if (operation != 'search' ||
          error.code != 'authRequired' ||
          error.recoveryUrl == null ||
          recovery == null ||
          !_supportsCloudflareBypass(config)) {
        rethrow;
      }
      final Map<String, Object?>? sessionContext;
      try {
        sessionContext = await recovery(
          sourceId: sourceId,
          config: config,
          recoveryUrl: error.recoveryUrl!,
        );
      } catch (recoveryError) {
        logger?.w(
          'NativeSourceHomeClient: search session recovery failed '
          'source=$sourceId error=${recoveryError.runtimeType}',
        );
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (cancelled) {
        return const AdapterSearchResult(items: [], hasNextPage: false);
      }
      if (sessionContext == null || sessionContext.isEmpty) rethrow;
      activeRequestId = newRequestId();
      reply = await dispatch(sessionContext: sessionContext);
    }
    if (cancelled) {
      return const AdapterSearchResult(items: [], hasNextPage: false);
    }
    final data = reply.data;
    if (data == null) {
      throw FormatException('native $operation reply has no data');
    }
    final decoded = NativeHomeResultMapper.fromEngineData(
      data: data,
      sourceId: sourceId,
      page: page,
    );
    if (kDebugMode) {
      logger?.i(
        'NativeSourceHomeClient: op=$operation source=$sourceId rev=$configRevision page=$page count=${decoded.items.length}',
      );
    }
    return decoded;
  }

  /// Drops the cached revision so the next fetch reconfigures (config
  /// refresh path).
  void invalidate(String sourceId) {
    _configuredRevisions.remove(sourceId);
    _discardStagedForSource(sourceId);
  }

  Future<void> _ensureConfigured({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
  }) async {
    if (_configuredRevisions[sourceId] == configRevision) return;
    _discardStagedForSource(sourceId, keepRevision: configRevision);
    final ack = await _channel.configureSource(
      sourceId: sourceId,
      configRevision: configRevision,
      config: Map<String, Object?>.from(config),
    );
    if (!ack) {
      throw StateError(
        'native source engine declined config for $sourceId@$configRevision',
      );
    }
    _configuredRevisions[sourceId] = configRevision;
  }
}

class _StagedSubmitEntry {
  const _StagedSubmitEntry({
    required this.requestId,
    required this.sourceId,
    required this.configRevision,
    required this.result,
  });

  final String requestId;
  final String sourceId;
  final String configRevision;
  final AdapterSearchResult result;
}
