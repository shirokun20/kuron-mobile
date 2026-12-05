import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart half of the `kuron_native/source_engine` channel contract.
///
/// Wire agreement (see `openspec/changes/native-source-engine/design.md`):
/// * channel `kuron_native/source_engine`, `StandardMethodCodec`.
/// * `execute` request `{version: 1, requestId, sourceId, configRevision,
///   operation, params}`; single batched reply per operation.
/// * `configureSource` takes `{version: 1, sourceId, configRevision, config}`
///   and returns `bool`.
/// * `cancel` takes `{requestId}` and returns `bool` (`false` when no active
///   request). Transport-level invalid configure/cancel may surface as
///   [PlatformException].
/// * reply `{version: 1, requestId, status, data?, error?}` with status `ok`,
///   `partial` or `error`. Partial requires usable data and a reason.
///   `error.recoveryUrl` is an optional transient same-source URL used only
///   by app-owned WebView recovery; callers must never log or persist it.
/// * raw payloads, credentials and session material never appear in reply
///   diagnostics ([SourceEngineError.diagnostics] is sanitized on decode).

/// Protocol version accepted on requests and required on replies.
const int sourceEngineProtocolVersion = 1;

/// Statuses of a source-engine reply.
enum SourceEngineStatus { ok, partial, error }

/// Typed failure carried by an `error`-status reply (or the reason of a
/// `partial` reply). Diagnostics are sanitized: keys that could carry raw
/// payloads, credentials, session material or query text are dropped.
class SourceEngineError {
  const SourceEngineError({
    required this.code,
    required this.retryable,
    this.diagnostics,
  });

  /// Machine-readable failure code (`invalidRequest`, `unsupported`,
  /// `network`, `authRequired`, `timeout`, `cancelled`, `parseFailure`,
  /// `invalidContinuation`).
  final String code;

  final bool retryable;

  /// Safe diagnostics only; never raw body, credentials or session headers.
  final Map<String, String>? diagnostics;
}

/// Strictly decoded source-engine reply.
///
/// `ok` and `partial` replies decode to this object. An `error` reply throws
/// [SourceEngineException] from [SourceEngineChannel.execute] instead.
/// Anything that is not a well-formed reply map throws
/// [SourceEngineProtocolException].
class SourceEngineReply {
  const SourceEngineReply({
    required this.version,
    required this.requestId,
    required this.status,
    this.data,
    this.error,
  });

  final int version;
  final String requestId;
  final SourceEngineStatus status;

  /// Normalized application data (no raw payloads by contract).
  final Map<String, Object?>? data;

  /// Present on `partial` replies as the reason; absent on `ok`.
  final SourceEngineError? error;

  /// Strictly decodes [raw] into a reply for `ok`/`partial` statuses.
  ///
  /// Throws [SourceEngineProtocolException] when the shape, version,
  /// request identity, status or status-specific requirements are violated.
  /// Throws [SourceEngineException] when the reply status is `error`.
  static SourceEngineReply decode(Object? raw, {String? expectedRequestId}) {
    final map = _asStringKeyedMap(raw, 'reply');
    final version = map['version'];
    if (version is! int || version != sourceEngineProtocolVersion) {
      throw SourceEngineProtocolException(
        'unsupported source_engine protocol version: $version',
      );
    }
    final requestId = map['requestId'];
    if (requestId is! String || requestId.isEmpty) {
      throw const SourceEngineProtocolException(
        'source_engine reply misses requestId',
      );
    }
    if (expectedRequestId != null && requestId != expectedRequestId) {
      throw SourceEngineProtocolException(
        'source_engine requestId mismatch: $requestId',
      );
    }
    final statusRaw = map['status'];
    final status = switch (statusRaw) {
      'ok' => SourceEngineStatus.ok,
      'partial' => SourceEngineStatus.partial,
      'error' => SourceEngineStatus.error,
      _ => throw SourceEngineProtocolException(
        'unknown source_engine status: $statusRaw',
      ),
    };
    final data = map['data'];
    final errorRaw = map['error'];
    final errorMap = errorRaw == null
        ? null
        : _asStringKeyedMap(errorRaw, 'error');
    if (status == SourceEngineStatus.error) {
      throw SourceEngineException(
        code: _requireErrorCode(errorMap),
        retryable: _asBool(errorMap!['retryable']),
        diagnostics: _sanitizeDiagnostics(errorMap['diagnostics']),
        requestId: requestId,
        recoveryUrl: _asOptionalString(errorMap['recoveryUrl']),
      );
    }
    Map<String, Object?>? decodedData;
    if (data != null) {
      decodedData = _asStringKeyedMap(data, 'data');
    }
    SourceEngineError? decodedError;
    if (errorMap != null) {
      decodedError = SourceEngineError(
        code: _requireErrorCode(errorMap),
        retryable: _asBool(errorMap['retryable']),
        diagnostics: _sanitizeDiagnostics(errorMap['diagnostics']),
      );
    }
    if (status == SourceEngineStatus.ok) {
      if (decodedError != null) {
        throw const SourceEngineProtocolException(
          'source_engine ok reply must not carry error',
        );
      }
      // The engine guarantees non-null data on ok; enforce it here so a
      // truncated reply fails loudly instead of surfacing as empty.
      if (decodedData == null) {
        throw const SourceEngineProtocolException(
          'source_engine ok reply requires data',
        );
      }
      return SourceEngineReply(
        version: version,
        requestId: requestId,
        status: status,
        data: decodedData,
      );
    }
    // Partial requires usable data and a reason.
    if (decodedData == null || decodedError == null) {
      throw const SourceEngineProtocolException(
        'source_engine partial reply requires data and error reason',
      );
    }
    return SourceEngineReply(
      version: version,
      requestId: requestId,
      status: status,
      data: decodedData,
      error: decodedError,
    );
  }

  static String _requireErrorCode(Object? error) {
    if (error is! Map) {
      throw const SourceEngineProtocolException(
        'source_engine error reply misses error object',
      );
    }
    final map = _asStringKeyedMap(error, 'error');
    final code = map['code'];
    if (code is! String || code.isEmpty) {
      throw const SourceEngineProtocolException(
        'source_engine error reply misses code',
      );
    }
    return code;
  }

  static bool _asBool(Object? value) => value is bool && value;
}

/// Engine-reported failure (`error` reply status).
class SourceEngineException implements Exception {
  const SourceEngineException({
    required this.code,
    required this.retryable,
    this.diagnostics,
    this.requestId,
    this.recoveryUrl,
  });

  final String code;
  final bool retryable;
  final Map<String, String>? diagnostics;
  final String? requestId;

  /// Transient same-origin target for an app-owned WebView recovery. Never
  /// include this value in logs or diagnostics; it may contain search terms.
  final String? recoveryUrl;

  @override
  String toString() =>
      'SourceEngineException($code, retryable: $retryable'
      '${requestId == null ? '' : ', requestId: $requestId'})';
}

String? _asOptionalString(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

/// Malformed reply or contract violation on the channel (bad version,
/// request identity, status, or status-specific shape).
class SourceEngineProtocolException extends FormatException {
  const SourceEngineProtocolException(super.message);
}

/// Client for the `kuron_native/source_engine` MethodChannel.
class SourceEngineChannel {
  SourceEngineChannel({MethodChannel? channel})
    : channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'kuron_native/source_engine';

  @visibleForTesting
  final MethodChannel channel;

  /// Executes one source operation and returns its normalized reply.
  ///
  /// Throws [SourceEngineException] for engine `error` replies,
  /// [SourceEngineProtocolException] for malformed replies, and
  /// [PlatformException] for transport failures.
  Future<SourceEngineReply> execute({
    required String requestId,
    required String sourceId,
    required String configRevision,
    required String operation,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    _requireNonEmpty(requestId, 'requestId');
    _requireNonEmpty(sourceId, 'sourceId');
    _requireNonEmpty(configRevision, 'configRevision');
    _requireNonEmpty(operation, 'operation');
    _checkWireValue(params, 'params');
    final raw = await channel.invokeMethod<Object>('execute', <String, Object?>{
      'version': sourceEngineProtocolVersion,
      'requestId': requestId,
      'sourceId': sourceId,
      'configRevision': configRevision,
      'operation': operation,
      'params': params,
    });
    return SourceEngineReply.decode(raw, expectedRequestId: requestId);
  }

  /// Installs or refreshes the opaque config snapshot for a source.
  ///
  /// Returns the native ack. Transport-level invalid input may throw
  /// [PlatformException].
  Future<bool> configureSource({
    required String sourceId,
    required String configRevision,
    required Map<String, Object?> config,
  }) async {
    _requireNonEmpty(sourceId, 'sourceId');
    _requireNonEmpty(configRevision, 'configRevision');
    _checkWireValue(config, 'config');
    final ack = await channel.invokeMethod<bool>(
      'configureSource',
      <String, Object?>{
        'version': sourceEngineProtocolVersion,
        'sourceId': sourceId,
        'configRevision': configRevision,
        'config': config,
      },
    );
    return ack ?? false;
  }

  /// Cancels a request by id. Returns `false` when no request is active.
  /// Transport failures may throw [PlatformException].
  Future<bool> cancel({required String requestId}) async {
    _requireNonEmpty(requestId, 'requestId');
    final ack = await channel.invokeMethod<bool>('cancel', <String, Object?>{
      'requestId': requestId,
    });
    return ack ?? false;
  }
}

void _requireNonEmpty(String value, String name) {
  if (value.isEmpty) {
    throw ArgumentError.value(value, name, 'must not be empty');
  }
}

/// Values must survive `StandardMethodCodec`: primitives, byte buffers,
/// lists and string-keyed maps only.
void _checkWireValue(Object? value, String path) {
  if (value == null || value is bool || value is num || value is String) {
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      _checkWireValue(value[i], '$path[$i]');
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is! String) {
        throw ArgumentError('non-string map key at $path: ${entry.key}');
      }
      _checkWireValue(entry.value, '$path.${entry.key}');
    }
    return;
  }
  throw ArgumentError('non-wire value at $path: ${value.runtimeType}');
}

Map<String, Object?> _asStringKeyedMap(Object? value, String name) {
  if (value is Map<String, Object?>) return value;
  if (value is Map) {
    final out = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        throw SourceEngineProtocolException(
          'source_engine $name has non-string key: $key',
        );
      }
      out[key] = entry.value;
    }
    return out;
  }
  throw SourceEngineProtocolException('source_engine $name is not a map');
}

/// Drops diagnostic entries that could carry raw payloads, credentials,
/// session material or query text. Keeps short primitive values only.
///
/// The engine sends diagnostics as a plain string; tolerate that form by
/// wrapping it as `detail` so engine errors stay typed errors instead of
/// degrading into protocol violations.
Map<String, String>? _sanitizeDiagnostics(Object? diagnostics) {
  if (diagnostics == null) return null;
  if (diagnostics is String) {
    final text = _truncate(diagnostics);
    return text.isEmpty ? null : <String, String>{'detail': text};
  }
  if (diagnostics is! Map) {
    throw const SourceEngineProtocolException(
      'source_engine diagnostics is not a map',
    );
  }
  final out = <String, String>{};
  for (final entry in diagnostics.entries) {
    final key = entry.key;
    if (key is! String || _isSensitiveKey(key)) continue;
    final value = entry.value;
    if (value is! String && value is! num && value is! bool) continue;
    out[key] = _truncate(value.toString());
  }
  return out;
}

String _truncate(String text) =>
    text.length > 500 ? text.substring(0, 500) : text;

bool _isSensitiveKey(String key) {
  final spaced = key.replaceAllMapped(RegExp('[A-Z]'), (m) => ' ${m.group(0)}');
  final tokens = spaced.toLowerCase().split(RegExp('[^a-z0-9]+'));
  return tokens.any(_sensitiveTokens.contains);
}

const Set<String> _sensitiveTokens = <String>{
  'body',
  'raw',
  'html',
  'payload',
  'cookie',
  'cookies',
  'auth',
  'authorization',
  'token',
  'tokens',
  'session',
  'credential',
  'credentials',
  'password',
  'secret',
  'secrets',
  'header',
  'headers',
  'url',
  'query',
  'text',
  'search',
};
