import 'dart:async';

import 'package:kuron_native/kuron_native.dart';

import 'error_log.dart';

/// Item #227 (Codex NEEDS FIX round) — strictly typed, secret-safe
/// bridge from the native video Web Page diagnostics
/// (`kuron_native/video_diagnostic` EventChannel) into [ErrorLog].
///
/// Defense in depth: the Kotlin side already emits only allow-listed
/// typed fields; this bridge re-validates every field against the
/// same strict shapes (HTTP(S) host-only, hostname tokens, enum
/// reasons, integer codes, booleans, header KEY names) and drops
/// anything else. Free text, paths, queries, credentials and raw
/// HTML have no field to enter through.
///
/// Volume is bounded here as well as natively ([VideoDiagnosticRateLimiter]
/// caps + de-duplicates), so a redirect loop or ad-block storm cannot
/// flood the 200-entry ErrorLog FIFO. Collection is gated on the
/// ErrorLog opt-in *before* subscribing: when disabled, no stream
/// subscription is taken and the native collector is told to stay
/// off, so no payloads are built at all.
typedef VideoDiagnosticRecorder = Future<void> Function({
  required String sourceId,
  required String feature,
  int? statusCode,
  required String message,
  String? urlPath,
  bool bypassExclusion,
});

typedef VideoDiagnosticEnabledChecker = Future<bool> Function();
typedef VideoDiagnosticNativeFlagSetter = Future<void> Function(bool);

/// Item 237 — app-logger sink for informational native playback
/// events (`native-handoff`/`native-selected`/`native-recovery`).
/// Injected from the registered `Logger` in DI; info events never
/// become ErrorLog rows.
typedef VideoDiagnosticInfoLogger = void Function(String message);

/// Pure strict validators for diagnostic payloads. Hosts are either
/// parsed from HTTP(S) URLs (host only — path/query/fragment/userinfo
/// discarded, encoded authorities rejected, never decoded) or
/// validated as bare config hostnames (charset-restricted, so
/// query-as-host and `%0d`/`%0a` probes can never parse).
abstract final class VideoDiagnosticSanitizer {
  static final RegExp _hostRe = RegExp(
    r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$',
  );
  static final RegExp _tokenRe = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');

  static const Set<String> _sensitiveHeaderKeys = {
    'cookie',
    'set-cookie',
    'authorization',
    'proxy-authorization',
  };

  static bool _hasControl(String value) =>
      value.codeUnits.any((c) => c < 0x20 || c == 0x7F);

  /// Strict HTTP(S) URL -> lowercase host only, '' otherwise.
  /// Encoded authorities (`%` in authority) are rejected outright;
  /// query strings are never recovered as hosts.
  static String sanitizeHost(String? raw) {
    if (raw == null || raw.trim().isEmpty || _hasControl(raw)) return '';
    try {
      final uri = Uri.parse(raw.trim());
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return '';
      // Reject encoded hosts (%0d/%0a probes) without rejecting `%`
      // in userinfo passwords: inspect only host[:port] (after last
      // '@'), never decode it into the log.
      final authority = uri.authority;
      final at = authority.lastIndexOf('@');
      final hostPort = at >= 0 ? authority.substring(at + 1) : authority;
      if (hostPort.contains('%')) return '';
      final host = uri.host.toLowerCase();
      if (host.isEmpty || host.length > 253 || !_hostRe.hasMatch(host)) {
        return '';
      }
      return host;
    } catch (_) {
      return '';
    }
  }

  /// Bare hostname (config fields) or strict HTTP(S) URL -> host, '' otherwise.
  static String sanitizeConfigHost(String? raw) {
    if (raw == null || _hasControl(raw)) return '';
    final value = raw.trim();
    if (value.isEmpty || value.length > 253) return '';
    if (value.contains('://')) return sanitizeHost(value);
    final lower = value.toLowerCase();
    return _hostRe.hasMatch(lower) ? lower : '';
  }

  /// `scheme://host[:port]` for strict HTTP(S) inputs, '' otherwise.
  static String sanitizeOrigin(String? raw) {
    if (raw == null || raw.trim().isEmpty || _hasControl(raw)) return '';
    try {
      final uri = Uri.parse(raw.trim());
      final scheme = uri.scheme.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return '';
      final authority = uri.authority;
      final at = authority.lastIndexOf('@');
      final hostPort = at >= 0 ? authority.substring(at + 1) : authority;
      if (hostPort.contains('%')) return '';
      final host = uri.host.toLowerCase();
      if (host.isEmpty || host.length > 253 || !_hostRe.hasMatch(host)) {
        return '';
      }
      if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return '';
      return uri.hasPort ? '$scheme://$host:${uri.port}' : '$scheme://$host';
    } catch (_) {
      return '';
    }
  }

  /// Fixed scheme allowlist enum labels only; anything else is 'other'.
  static const Set<String> schemeLabels = {
    'http',
    'https',
    'intent',
    'javascript',
    'data',
    'blob',
    'about',
    'file',
    'other',
  };

  static String sanitizeSchemeLabel(String? raw) {
    if (raw == null || _hasControl(raw)) return 'other';
    final label = raw.trim().toLowerCase();
    return schemeLabels.contains(label) ? label : 'other';
  }

  /// Fixed source-kind allowlist enum labels only; 'other' fallback.
  static const Set<String> kindLabels = {
    'native',
    'web',
    'hls',
    'mp4',
    'other',
  };

  static String sanitizeKind(String? raw) {
    if (raw == null || _hasControl(raw)) return 'other';
    final label = raw.trim().toLowerCase();
    return kindLabels.contains(label) ? label : 'other';
  }

  /// Allow-listed identifier token, '' otherwise.
  static String sanitizeToken(String? raw) {
    if (raw == null || _hasControl(raw)) return '';
    final value = raw.trim().toLowerCase();
    return _tokenRe.hasMatch(value) ? value : '';
  }

  static final RegExp _pathBasenameRe = RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$');

  /// Known nhplayer endpoints whose basename may name the 403.
  /// Arbitrary segments can be path tokens on other hosts, so
  /// emission is gated to this exact endpoint set (plus the
  /// nhplayer host gate at the bridge call sites; mirrors the
  /// Kotlin `nhPlayerEndpointBasenameOf`).
  static const Set<String> knownPathBasenames = {
    'player.php',
    'player-core-v2.php',
    'track-play.php',
  };

  /// Sanitized path basename ONLY: lowercase, charset-validated,
  /// and a known nhplayer endpoint; '' otherwise. Query strings,
  /// `%`-encoded segments and path traversal shapes never match,
  /// so tokens ride neither in nor out.
  static String sanitizePathBasename(String? raw) {
    if (raw == null || _hasControl(raw)) return '';
    final value = raw.trim().toLowerCase();
    if (!_pathBasenameRe.hasMatch(value)) return '';
    return knownPathBasenames.contains(value) ? value : '';
  }

  /// Header KEY names only, sensitive keys dropped, bounded count.
  static List<String> headerKeys(dynamic raw) {
    if (raw is! Iterable) return const [];
    final keys = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      final key = item.trim().toLowerCase();
      if (key.isEmpty || _sensitiveHeaderKeys.contains(key)) continue;
      if (RegExp(r'^[a-z0-9-]+$').hasMatch(key)) keys.add(key);
      if (keys.length >= 12) break;
    }
    keys.sort();
    return keys;
  }
}

/// Bounded per-session admission control (mirrors the Kotlin limiter).
class VideoDiagnosticRateLimiter {
  VideoDiagnosticRateLimiter({
    this.maxEventsPerSession = 48,
    this.maxDedupeKeys = 64,
  });

  final int maxEventsPerSession;
  final int maxDedupeKeys;

  final Set<String> _seen = <String>{};
  int _admitted = 0;

  int get admittedCount => _admitted;

  /// True when [event]/[key] is new within the session cap. A full
  /// dedupe set is cleared (the session cap still bounds total volume).
  bool admit(String event, String key) {
    if (_admitted >= maxEventsPerSession) return false;
    final dedupeKey = '$event|$key';
    if (_seen.contains(dedupeKey)) return false;
    if (_seen.length >= maxDedupeKeys) _seen.clear();
    _seen.add(dedupeKey);
    _admitted++;
    return true;
  }

  void reset() {
    _seen.clear();
    _admitted = 0;
  }
}

/// Item 237 — bounded per-playback admission for native playback
/// events, independent of the legacy Web Page limiter. Separate
/// caps for info (8), load errors (8) and player decisions (8), so
/// repeated load errors cannot consume decision slots. A new
/// playback reference (marked on channel arrival, before any async
/// opt-in check) resets the budget.
class NativeDiagnosticBudget {
  static const int maxPerGroup = 8;
  static const int maxDedupeKeys = 64;

  static const String groupInfo = 'info';
  static const String groupLoad = 'load';
  static const String groupDecision = 'decision';

  String? _currentPlayback;
  final Map<String, int> _admitted = {
    groupInfo: 0,
    groupLoad: 0,
    groupDecision: 0,
  };
  final Set<String> _seen = <String>{};

  String? get currentPlayback => _currentPlayback;

  /// Marks a playback change from arrival order. Returns true when
  /// the reference changed (budget reset).
  bool notePlayback(String? ref) {
    if (ref == _currentPlayback) return false;
    _currentPlayback = ref;
    reset();
    return true;
  }

  bool admit(String group, String event, String key) {
    final count = _admitted[group] ?? 0;
    if (count >= maxPerGroup) return false;
    final dedupeKey = '$group|$event|$key';
    if (_seen.contains(dedupeKey)) return false;
    if (_seen.length >= maxDedupeKeys) _seen.clear();
    _seen.add(dedupeKey);
    _admitted[group] = count + 1;
    return true;
  }

  void reset() {
    for (final group in _admitted.keys) {
      _admitted[group] = 0;
    }
    _seen.clear();
  }

  /// Full detach reset: also forgets the current playback reference.
  void resetAll() {
    _currentPlayback = null;
    reset();
  }
}

/// Subscribes to native diagnostic events and records them in [ErrorLog]
/// with `bypassExclusion: true` (blocked/403-shaped events would
/// otherwise be dropped by `ErrorLog.shouldExclude`).
///
/// Lifecycle: [attach] checks the opt-in gate *before* subscribing and
/// mirrors the flag to the native collector. [ErrorLog] enable/disable
/// transitions re-sync via listener ([refreshEnabled]); [detach]
/// cancels the subscription, unregisters the listener, resets the
/// limiter and turns the native collector off.
class VideoDiagnosticBridge {
  VideoDiagnosticBridge({
    VideoDiagnosticRecorder? recorder,
    VideoDiagnosticRateLimiter? limiter,
    VideoDiagnosticEnabledChecker? isEnabled,
    VideoDiagnosticNativeFlagSetter? setNativeEnabled,
    VideoDiagnosticInfoLogger? infoLogger,
  }) : _recorder = recorder ?? _defaultRecorder,
       _limiter = limiter ?? VideoDiagnosticRateLimiter(),
       _infoLogger = infoLogger ?? _noInfoLogger,
       _isEnabled = isEnabled ?? ErrorLog.isEnabled,
       _setNativeEnabled =
           setNativeEnabled ??
           ((enabled) async {
             try {
               await KuronNative.instance.setVideoDiagnosticsEnabled(enabled);
             } catch (_) {
               // Native gate is best-effort; Dart-side checks still apply.
             }
           });

  static void _noInfoLogger(String message) {}

  static Future<void> _defaultRecorder({
    required String sourceId,
    required String feature,
    int? statusCode,
    required String message,
    String? urlPath,
    bool bypassExclusion = false,
  }) => ErrorLog.record(
    sourceId: sourceId,
    feature: feature,
    statusCode: statusCode,
    message: message,
    urlPath: urlPath,
    bypassExclusion: bypassExclusion,
  );

  static const Set<String> knownEvents = {
    'launch',
    'allowed-nav',
    'blocked-nav',
    'page-started',
    'page-finished',
    'http-error',
    'received-error',
    'ssl-error',
    'source-switch',
    'ad-block-summary',
    'console-message',
    'subframe-error',
    'subframe-http-error',
  };

  static const Set<String> consoleLevels = {'error', 'warning'};

  /// Fixed classifier allowlists mirrored from the Kotlin sanitizer
  /// (Codex round 4): shape-validated tokens are still
  /// caller-controlled (`ERR_<base64>`), so membership decides.
  static const Set<String> consoleErrorClasses = {
    'typeerror',
    'referenceerror',
    'syntaxerror',
    'rangeerror',
    'evalerror',
    'urierror',
    'aggregateerror',
  };

  static const Set<String> consoleNetErrors = {
    'err_aborted',
    'err_access_denied',
    'err_address_unreachable',
    'err_blocked_by_client',
    'err_blocked_by_response',
    'err_cache_miss',
    'err_cert_authority_invalid',
    'err_cert_common_name_invalid',
    'err_cert_date_invalid',
    'err_cert_revoked',
    'err_connection_closed',
    'err_connection_refused',
    'err_connection_reset',
    'err_disk_full',
    'err_empty_response',
    'err_failed',
    'err_file_not_found',
    'err_http2_protocol_error',
    'err_inet_disconnected',
    'err_insufficient_resources',
    'err_internet_disconnected',
    'err_invalid_response',
    'err_name_not_resolved',
    'err_network_changed',
    'err_proxy_connection_failed',
    'err_ssl_client_auth_cert_needed',
    'err_ssl_protocol_error',
    'err_timed_out',
    'err_too_many_redirects',
    'err_tunnel_connection_failed',
    'err_unexpected_proxy_auth',
  };

  static String sanitizeConsoleErrorClass(String? raw) {
    final value = VideoDiagnosticSanitizer.sanitizeToken(raw);
    return consoleErrorClasses.contains(value) ? value : '';
  }

  static String sanitizeConsoleNetError(String? raw) {
    final value = VideoDiagnosticSanitizer.sanitizeToken(raw);
    return consoleNetErrors.contains(value) ? value : '';
  }

  static const Set<String> knownReasons = {
    'outside-web-allowed-hosts',
    'redirect-loop',
    'non-http-scheme',
  };

  final VideoDiagnosticRecorder _recorder;
  final VideoDiagnosticRateLimiter _limiter;
  final VideoDiagnosticInfoLogger _infoLogger;
  final NativeDiagnosticBudget _nativeBudget = NativeDiagnosticBudget();
  final VideoDiagnosticEnabledChecker _isEnabled;
  final VideoDiagnosticNativeFlagSetter _setNativeEnabled;

  StreamSubscription<Map<String, dynamic>>? _subscription;
  Stream<Map<String, dynamic>>? _events;
  bool _listenerRegistered = false;

  /// Lifecycle serialization: transitions run one at a time on this
  /// tail, and [_generation] (bumped synchronously at call time)
  /// invalidates any in-flight transition superseded by a newer one —
  /// an attach/refresh awaiting the opt-in check cannot reattach
  /// after [detach], and a stale toggle cannot overwrite newer state.
  int _generation = 0;

  /// Bumped ONLY by [attach] (never by [refreshEnabled]): lets a
  /// queued [detach] distinguish a real new attach (preserve the new
  /// stream) from a mere preference refresh (must not resurrect).
  int _attachGeneration = 0;
  Future<void> _tail = Future<void>.value();

  bool get isAttached => _subscription != null;

  bool _isStale(int generation) => generation != _generation;

  Future<T> _enqueue<T>(Future<T> Function() op) {
    final run = _tail.then((_) => op());
    _tail = run.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return run;
  }

  void _onEnabledChanged(bool enabled) {
    unawaited(refreshEnabled());
  }

  StreamSubscription<Map<String, dynamic>>? _tryListen(
    Stream<Map<String, dynamic>> events,
  ) {
    try {
      return events.listen(
        _onEvent,
        onError: (Object _) {},
        cancelOnError: false,
      );
    } catch (_) {
      // Single-subscription stream already listened to: stay detached.
      return null;
    }
  }

  /// Opt-in gate runs BEFORE any collection: when disabled this only
  /// remembers the stream reference (no listen) and keeps the native
  /// collector off. Idempotent while attached. Superseded calls
  /// (a newer attach/refresh/detach was requested) abort silently.
  Future<bool> attach(Stream<Map<String, dynamic>> events) {
    final generation = ++_generation;
    ++_attachGeneration;
    _events = events;
    return _enqueue(() async {
      if (_isStale(generation)) return false;
      if (_subscription != null) return false;
      if (!_listenerRegistered) {
        ErrorLog.addEnabledListener(_onEnabledChanged);
        _listenerRegistered = true;
      }
      if (!await _isEnabled()) {
        if (_isStale(generation)) return false;
        await _setNativeEnabled(false);
        return false;
      }
      if (_isStale(generation)) return false;
      final sub = _tryListen(events);
      if (sub == null) {
        await _setNativeEnabled(false);
        return false;
      }
      if (_isStale(generation)) {
        await sub.cancel();
        return false;
      }
      _subscription = sub;
      await _setNativeEnabled(true);
      return !_isStale(generation);
    });
  }

  /// Re-syncs subscription + native gate with the current opt-in state.
  /// Called on every [ErrorLog.setEnabled] transition. Reads the flag
  /// fresh inside the serialized op; superseded refreshes abort.
  Future<void> refreshEnabled() {
    final generation = ++_generation;
    return _enqueue(() async {
      if (_isStale(generation)) return;
      final events = _events;
      if (events == null) return;
      if (await _isEnabled()) {
        if (_isStale(generation) || _subscription != null) return;
        final sub = _tryListen(events);
        if (sub == null) return;
        if (_isStale(generation)) {
          await sub.cancel();
          return;
        }
        _subscription = sub;
        await _setNativeEnabled(true);
      } else {
        if (_isStale(generation)) return;
        final sub = _subscription;
        _subscription = null;
        await sub?.cancel();
        await _setNativeEnabled(false);
      }
    });
  }

  /// Cancels the subscription + enable listener, resets the limiter
  /// and turns the native collector off. Invalidates any in-flight
  /// attach/refresh first, so nothing can reattach afterwards.
  ///
  /// If a real attach() was already requested when this op executes,
  /// the NEW stream reference is preserved (only the old
  /// subscription is cancelled): the queued detach must not wipe the
  /// newer attach's stream or leave later refreshes inert. A mere
  /// [refreshEnabled] does NOT count as attach intent — it must
  /// never preserve or resurrect the stream after detach.
  Future<void> detach() {
    ++_generation;
    final attachGenerationAtDetach = _attachGeneration;
    return _enqueue(() async {
      final sub = _subscription;
      _subscription = null;
      if (attachGenerationAtDetach == _attachGeneration) {
        _events = null;
      }
      if (_listenerRegistered) {
        ErrorLog.removeEnabledListener(_onEnabledChanged);
        _listenerRegistered = false;
      }
      _limiter.reset();
      _nativeBudget.resetAll();
      await sub?.cancel();
      await _setNativeEnabled(false);
    });
  }

  /// Test seam / single-event entry point (still opt-in gated).
  Future<void> handleEvent(Map<String, dynamic> raw) => _onEvent(raw);

  Future<void> _onEvent(Map<String, dynamic> raw) async {
    try {
      final earlyEvent = raw['event'];
      // Item 237 — native playback events have their own strict
      // schema, budget and routing; handled before the legacy path.
      if (earlyEvent is String && nativeEvents.contains(earlyEvent)) {
        await _onNativeEvent(raw, earlyEvent);
        return;
      }
      if (!await _isEnabled()) return;
      final event = raw['event'];
      if (event is! String || !knownEvents.contains(event)) return;

      // Host fields arrive host-only from Kotlin; re-validate strictly
      // as config hosts (rejects %, ?, controls, paths, userinfo).
      final host = VideoDiagnosticSanitizer.sanitizeConfigHost(
        _string(raw['host']),
      );

      if (event == 'launch') _limiter.reset();

      final dedupeKey = _dedupeKey(event, raw, host);
      if (!_limiter.admit(event, dedupeKey)) return;

      final sourceId = _sourceId(raw['sourceId']);
      final parts = <String>[event];
      int? statusCode;
      switch (event) {
        case 'launch':
          parts.add('source=$sourceId');
          _addPart(parts, 'host', host);
          _addPart(
            parts,
            'webBaseHost',
            VideoDiagnosticSanitizer.sanitizeConfigHost(
              _string(raw['webBaseHost']),
            ),
          );
          _addPart(
            parts,
            'webBaseOrigin',
            VideoDiagnosticSanitizer.sanitizeOrigin(
              _string(raw['webBaseOrigin']),
            ),
          );
          _addPart(parts, 'webAllowedHosts', _hostList(raw['webAllowedHosts']));
          _addPart(
            parts,
            'fallbackRefererHost',
            VideoDiagnosticSanitizer.sanitizeConfigHost(
              _string(raw['fallbackRefererHost']),
            ),
          );
          final keys = VideoDiagnosticSanitizer.headerKeys(raw['headerKeys']);
          if (keys.isNotEmpty) parts.add('headerKeys=${keys.join(',')}');
          parts.add(
            'sensitiveHeaderKeys=${_count(raw['sensitiveHeaderKeyCount'])}',
          );
          parts.add('hasCookies=${raw['hasCookies'] == true}');
        case 'allowed-nav':
          _addPart(parts, 'host', host);
          parts.add('mainFrame=${raw['isForMainFrame'] == true}');
          parts.add('redirect=${raw['isRedirect'] == true}');
        case 'blocked-nav':
          statusCode = 403;
          _addPart(parts, 'host', host);
          final reason = _string(raw['reason']);
          if (reason == 'non-http-scheme') {
            parts.add('reason=non-http-scheme');
            parts.add(
              'scheme=${VideoDiagnosticSanitizer.sanitizeSchemeLabel(_string(raw['scheme']))}',
            );
          } else {
            parts.add(
              'reason=${knownReasons.contains(reason) ? reason : 'blocked'}',
            );
          }
          parts.add('mainFrame=${raw['isForMainFrame'] == true}');
          parts.add('redirect=${raw['isRedirect'] == true}');
        case 'page-started':
        case 'page-finished':
          _addPart(parts, 'host', host);
        case 'http-error':
          final status = _int(raw['statusCode']);
          statusCode = (status != null && status >= 100 && status <= 599)
              ? status
              : null;
          parts.add('status=$status');
          _addPart(parts, 'host', host);
        case 'received-error':
          parts.add('errorCode=${_int(raw['errorCode'])}');
          _addPart(parts, 'host', host);
        case 'ssl-error':
          parts.add('primaryError=${_int(raw['primaryError'])}');
          _addPart(parts, 'host', host);
        case 'source-switch':
          parts.add('sourceIndex=${_int(raw['sourceIndex'])}');
          parts.add(
            'kind=${VideoDiagnosticSanitizer.sanitizeKind(_string(raw['kind']))}',
          );
          _addPart(parts, 'host', host);
        case 'console-message':
          // Structured-only (Codex rounds 1-3): no free text field is
          // read or persisted — only allow-listed classifier tokens
          // re-validated here — so no console payload shape (bare
          // Basic credentials, JSON dumps, cookie strings, ...) can
          // reach ErrorLog.
          final level = _string(raw['level'])?.toLowerCase();
          parts.add(
            'level=${level != null && consoleLevels.contains(level) ? level : 'other'}',
          );
          _addPart(
            parts,
            'sourceHost',
            VideoDiagnosticSanitizer.sanitizeConfigHost(
              _string(raw['sourceHost']),
            ),
          );
          parts.add('line=${_count(raw['line'])}');
          _addPart(
            parts,
            'errorClass',
            sanitizeConsoleErrorClass(_string(raw['errorClass'])),
          );
          _addPart(
            parts,
            'netError',
            sanitizeConsoleNetError(_string(raw['netError'])),
          );
          final httpStatus = _int(raw['httpStatus']);
          if (httpStatus != null && httpStatus >= 100 && httpStatus <= 599) {
            parts.add('httpStatus=$httpStatus');
          }
        case 'subframe-http-error':
          final status = _int(raw['statusCode']);
          statusCode = (status != null && status >= 100 && status <= 599)
              ? status
              : null;
          parts.add('status=$status');
          _addPart(parts, 'host', host);
          _addPart(parts, 'path', _gatedPathBasename(raw, host));
          parts.add('mainFrame=false');
        case 'subframe-error':
          parts.add('errorCode=${_int(raw['errorCode'])}');
          _addPart(parts, 'host', host);
          parts.add('mainFrame=false');
        case 'ad-block-summary':
          parts.add('blockedCount=${_count(raw['blockedCount'])}');
          parts.add('extraAdHostsCount=${_count(raw['extraAdHostsCount'])}');
          parts.add(
            'webAllowedHostsCount=${_count(raw['webAllowedHostsCount'])}',
          );
      }

      var message = parts.join(' ');
      if (message.length > 300) message = message.substring(0, 300);

      await _recorder(
        sourceId: sourceId,
        feature: 'video.webpage.$event',
        statusCode: statusCode,
        message: message,
        urlPath: host,
        bypassExclusion: true,
      );
    } catch (_) {
      // Diagnostics must never break playback.
    }
  }

  // --- Item 237: native playback diagnostics -------------------------------

  static const Set<String> nativeEvents = {
    'native-handoff',
    'native-selected',
    'native-load-error',
    'native-player-error',
    'native-recovery',
  };

  static const Set<String> _nativeHandoffs = {
    'single',
    'playlist',
    'tracked',
    'other',
  };
  static const Set<String> _nativeSourceTypes = {
    'hls',
    'dash',
    'progressive',
    'web',
    'other',
  };
  static const Set<String> _nativeStages = {
    'playlist',
    'init',
    'segment',
    'other',
  };
  static const Set<String> _nativePlayerDecisions = {
    'rollback',
    'live_rejoin',
    'retry',
    'next_native',
    'web',
    'terminal',
  };
  static const Set<String> _nativeRecoveries = {
    'stall_refresh',
    'next_native',
    'web',
    'manual',
  };
  static const Set<String> _nativeSchemes = {
    'http',
    'https',
    'file',
    'content',
    'other',
  };
  static const Set<String> _nativeApprovedHosts = {
    'iwara.tv',
    'api.iwara.tv',
    'mikoto.iwara.tv',
    'hime.iwara.tv',
  };
  static const Set<String> _nativeLoadTimes = {
    'lt1s',
    '1to5s',
    '5to15s',
    'gte15s',
  };

  /// UUID v4 only (lowercase, as generated natively). Ephemeral
  /// correlation reference, never a persistent identifier.
  static final RegExp _uuidV4Re = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  static const int _maxOrdinal = 9999;

  Future<void> _onNativeEvent(Map<String, dynamic> raw, String event) async {
    // Arrival-order marking BEFORE the async opt-in check: a newer
    // playback supersedes this event even while it is parked.
    final playbackRaw = raw['playback'];
    final capturedPlayback = playbackRaw is String ? playbackRaw : null;
    _nativeBudget.notePlayback(capturedPlayback);
    final capturedGeneration = _generation;

    if (!await _isEnabled()) return;
    if (capturedGeneration != _generation) return;
    if (_nativeBudget.currentPlayback != capturedPlayback) return;

    // Strict validation: any malformed field drops the whole event.
    if (capturedPlayback == null || !_uuidV4Re.hasMatch(capturedPlayback)) {
      return;
    }
    final handoff = _string(raw['handoff']);
    if (handoff == null || !_nativeHandoffs.contains(handoff)) return;
    final scheme = _string(raw['scheme']);
    if (scheme == null || !_nativeSchemes.contains(scheme)) return;

    String? host;
    final hostRaw = raw['host'];
    if (hostRaw == null) {
      host = null;
    } else if (hostRaw is String && _nativeApprovedHosts.contains(hostRaw)) {
      host = hostRaw;
    } else {
      return; // unknown/unapproved host combination: drop
    }

    final attempt = _optionalOrdinal(raw, 'attempt');
    if (attempt == _invalid) return;
    final sourceIndex = _optionalOrdinal(raw, 'sourceIndex');
    if (sourceIndex == _invalid) return;
    final nextSourceIndex = _optionalOrdinal(raw, 'nextSourceIndex');
    if (nextSourceIndex == _invalid) return;

    String? sourceType;
    final sourceTypeRaw = raw['sourceType'];
    if (sourceTypeRaw != null) {
      if (sourceTypeRaw is! String ||
          !_nativeSourceTypes.contains(sourceTypeRaw)) {
        return;
      }
      sourceType = sourceTypeRaw;
    }
    if (event == 'native-selected' && sourceType == null) return;

    String? stage;
    if (event == 'native-load-error' || event == 'native-player-error') {
      final rawStage = _string(raw['stage']);
      if (rawStage == null || !_nativeStages.contains(rawStage)) return;
      stage = rawStage;
    }

    String? decision;
    if (event == 'native-load-error') {
      if (_string(raw['decision']) != 'load_only') return;
      decision = 'load_only';
    } else if (event == 'native-player-error') {
      final rawDecision = _string(raw['decision']);
      if (rawDecision == null ||
          !_nativePlayerDecisions.contains(rawDecision)) {
        return;
      }
      decision = rawDecision;
    }

    String? recovery;
    if (event == 'native-recovery') {
      final rawRecovery = _string(raw['recovery']);
      if (rawRecovery == null || !_nativeRecoveries.contains(rawRecovery)) {
        return;
      }
      recovery = rawRecovery;
    }

    int? statusCode;
    if (raw.containsKey('statusCode') && raw['statusCode'] != null) {
      final status = _strictInt(raw['statusCode']);
      if (status == null || status < 100 || status > 599) return;
      statusCode = status;
    }
    final errorCode = _optionalCode(raw, 'errorCode');
    if (errorCode == _invalid) return;
    final reason = _optionalCode(raw, 'reason');
    if (reason == _invalid) return;

    String? loadTime;
    final loadTimeRaw = raw['loadTime'];
    if (loadTimeRaw != null) {
      if (loadTimeRaw is! String || !_nativeLoadTimes.contains(loadTimeRaw)) {
        return;
      }
      loadTime = loadTimeRaw;
    }
    bool? wasCanceled;
    final wasCanceledRaw = raw['wasCanceled'];
    if (wasCanceledRaw != null) {
      if (wasCanceledRaw is! bool) return;
      wasCanceled = wasCanceledRaw;
    }

    final group = switch (event) {
      'native-load-error' => NativeDiagnosticBudget.groupLoad,
      'native-player-error' => NativeDiagnosticBudget.groupDecision,
      _ => NativeDiagnosticBudget.groupInfo,
    };
    final dedupeKey = switch (event) {
      'native-handoff' => 'handoff',
      'native-selected' => 'sel|$attempt|$sourceIndex|$sourceType',
      'native-load-error' =>
        'load|$attempt|$stage|$statusCode|$wasCanceled|$decision',
      'native-player-error' =>
        'player|$attempt|$decision|$nextSourceIndex|$errorCode|$stage',
      _ => 'rec|$attempt|$recovery|$nextSourceIndex',
    };
    if (!_nativeBudget.admit(group, event, dedupeKey)) return;

    // Rebuild the message from validated primitives only. Unknown
    // extra fields (messages, headers, URLs, titles) have no path in.
    final parts = <String>[
      event,
      'playback=$capturedPlayback',
      'handoff=$handoff',
      'scheme=$scheme',
    ];
    if (attempt != null) parts.add('attempt=$attempt');
    if (sourceIndex != null) parts.add('sourceIndex=$sourceIndex');
    if (sourceType != null) parts.add('sourceType=$sourceType');
    if (host != null) parts.add('host=$host');
    if (stage != null) parts.add('stage=$stage');
    if (statusCode != null) parts.add('status=$statusCode');
    if (errorCode != null) parts.add('errorCode=$errorCode');
    if (reason != null) parts.add('reason=$reason');
    if (loadTime != null) parts.add('loadTime=$loadTime');
    if (wasCanceled != null) parts.add('wasCanceled=$wasCanceled');
    if (decision != null) parts.add('decision=$decision');
    if (nextSourceIndex != null) {
      parts.add('nextSourceIndex=$nextSourceIndex');
    }
    if (recovery != null) parts.add('recovery=$recovery');
    var message = parts.join(' ');
    if (message.length > 300) message = message.substring(0, 300);

    if (event == 'native-load-error' || event == 'native-player-error') {
      await _recorder(
        sourceId: 'video',
        feature: 'video.native.${event.substring('native-'.length)}',
        statusCode: statusCode,
        message: message,
        urlPath: host,
        bypassExclusion: true,
      );
    } else {
      try {
        _infoLogger(message);
      } catch (_) {
        // Diagnostics must never break playback.
      }
    }
  }

  /// Sentinel for "present but structurally invalid" optional ints.
  static const int _invalid = -0x7fffffffffffffff;

  /// Absent/null -> null; bounded nonnegative ordinal -> value;
  /// anything else -> [_invalid].
  static int? _optionalOrdinal(Map<String, dynamic> raw, String key) {
    final value = raw[key];
    if (value == null) return null;
    final parsed = _strictInt(value);
    if (parsed == null || parsed < 0 || parsed > _maxOrdinal) return _invalid;
    return parsed;
  }

  /// Absent/null -> null; signed 32-bit code -> value; else [_invalid].
  static int? _optionalCode(Map<String, dynamic> raw, String key) {
    final value = raw[key];
    if (value == null) return null;
    final parsed = _strictInt(value);
    if (parsed == null || parsed < -2147483648 || parsed > 2147483647) {
      return _invalid;
    }
    return parsed;
  }

  /// Strict integer: int, or integral double (platform channel may
  /// widen). Fractional/string values are invalid.
  static int? _strictInt(dynamic value) {
    if (value is int) return value;
    if (value is double && value == value.truncateToDouble()) {
      return value.toInt();
    }
    return null;
  }

  String _dedupeKey(String event, Map<String, dynamic> raw, String host) {
    switch (event) {
      case 'blocked-nav':
        final reason = _string(raw['reason']);
        final tail = reason == 'non-http-scheme'
            ? VideoDiagnosticSanitizer.sanitizeSchemeLabel(
                _string(raw['scheme']),
              )
            : host;
        return '${knownReasons.contains(reason) ? reason : 'blocked'}|$tail';
      case 'http-error':
        return '${_int(raw['statusCode'])}|$host';
      case 'subframe-http-error':
        // Basename in the key: distinct nhplayer endpoints that share
        // host+status must not dedupe each other away.
        return '${_int(raw['statusCode'])}|$host|'
            '${_gatedPathBasename(raw, host)}';
      case 'received-error':
      case 'subframe-error':
        return '${_int(raw['errorCode'])}|$host';
      case 'console-message':
        final level = _string(raw['level'])?.toLowerCase();
        final levelLabel = level != null && consoleLevels.contains(level)
            ? level
            : 'other';
        final sourceHost = VideoDiagnosticSanitizer.sanitizeConfigHost(
          _string(raw['sourceHost']),
        );
        final errorClass = sanitizeConsoleErrorClass(
          _string(raw['errorClass']),
        );
        final netError = sanitizeConsoleNetError(_string(raw['netError']));
        final httpStatus = _int(raw['httpStatus']);
        final statusLabel =
            httpStatus != null && httpStatus >= 100 && httpStatus <= 599
            ? '$httpStatus'
            : '';
        return '$levelLabel|$sourceHost|$errorClass|$netError|$statusLabel';
      case 'ssl-error':
        return '${_int(raw['primaryError'])}|$host';
      case 'source-switch':
        return '${_int(raw['sourceIndex'])}|$host';
      case 'ad-block-summary':
        return '${_count(raw['blockedCount'])}';
      default:
        return host;
    }
  }

  /// Basename emission gate (defense in depth over the Kotlin
  /// allowlist): only known nhplayer endpoints on an exact
  /// nhplayer host may be named in a persisted diagnostic.
  static String _gatedPathBasename(Map<String, dynamic> raw, String host) {
    if (host != 'nhplayer.com' && host != 'www.nhplayer.com') return '';
    return VideoDiagnosticSanitizer.sanitizePathBasename(
      _string(raw['pathBasename']),
    );
  }

  static void _addPart(List<String> parts, String key, String value) {
    if (value.isNotEmpty) parts.add('$key=$value');
  }

  static String _sourceId(dynamic raw) {
    final value = raw is String
        ? VideoDiagnosticSanitizer.sanitizeToken(raw)
        : '';
    return value.isNotEmpty ? value : 'video';
  }

  static String _hostList(dynamic raw) {
    if (raw is! Iterable) return '';
    final hosts = <String>[];
    for (final item in raw) {
      final host = VideoDiagnosticSanitizer.sanitizeConfigHost(
        item is String ? item : null,
      );
      if (host.isNotEmpty) hosts.add(host);
      if (hosts.length >= 8) break;
    }
    hosts.sort();
    return hosts.join(',');
  }

  static String? _string(dynamic raw) => raw is String ? raw : null;

  static int? _int(dynamic raw) => raw is num ? raw.toInt() : null;

  static int _count(dynamic raw) {
    final value = _int(raw);
    return (value == null || value < 0) ? 0 : value;
  }
}
