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
  NativeSourceHomeClient({SourceEngineChannel? channel, this.logger})
    : _channel = channel ?? SourceEngineChannel();

  final SourceEngineChannel _channel;
  final Logger? logger;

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
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'chapters',
      params: <String, Object?>{
        'contentId': contentId,
        'language': ?language,
        'scanGroup': ?scanGroup,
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
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'reader',
      params: <String, Object?>{'chapterId': chapterId},
    );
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
    final rawParams = parseRawQueryParams(filter.query);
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

    final effectiveQuery = rawParams != null
        ? (rawParams['n'] ??
                  rawParams['query'] ??
                  rawParams['title'] ??
                  rawParams['q'] ??
                  '')
              .toString()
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
    final requestId =
        'nse-$sourceId-submitForm-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    var cancelled = false;
    var dispatched = false;
    String? stagedKey;
    onCancel?.call(() {
      cancelled = true;
      if (stagedKey != null) {
        final current = _stagedSubmitResults[stagedKey];
        if (current != null && current.requestId == requestId) {
          _stagedSubmitResults.remove(stagedKey);
        }
      }
      if (dispatched) {
        unawaited(_channel.cancel(requestId: requestId));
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
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: 'submitForm',
      params: <String, Object?>{'values': values, 'page': page},
    );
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
          requestId: requestId,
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
            .map((e) => <String>[e.key, (e.value ?? '').toString()])
            .toList()
          ..sort((a, b) {
            final byKey = a[0].compareTo(b[0]);
            return byKey != 0 ? byKey : a[1].compareTo(b[1]);
          });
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
    final requestId =
        'nse-$sourceId-$operation-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    onCancel?.call(() {
      unawaited(_channel.cancel(requestId: requestId));
    });
    final reply = await _channel.execute(
      requestId: requestId,
      sourceId: sourceId,
      configRevision: configRevision,
      operation: operation,
      params: params,
    );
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
