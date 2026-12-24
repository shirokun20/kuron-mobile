import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// A resolved local cover plus its monotonic version (see
/// [FavoriteCoverStore.deleteCoverIfVersionMatches]).
class LocalCoverEntry {
  const LocalCoverEntry(this.file, this.version);

  final File file;
  final int version;
}

/// Durable local storage for favorite covers (Item #229).
///
/// Files live under `<applicationSupport>/favorites_covers/` — strictly
/// separate from the user download path and the ephemeral image cache.
/// The filename is the SHA-256 hex of the collision-free
/// `jsonEncode([sourceId, contentId])` key, so no user
/// input ever reaches a filesystem path (zero traversal risk) and no DB
/// migration is needed: `(source_id, id)` already is the favorites PK.
class FavoriteCoverStore {
  FavoriteCoverStore({
    this._dio,
    this._registry,
    this._logger,
    this._rootDirectory,
    Future<Directory> Function()? supportDirProvider,
    Future<List<InternetAddress>> Function(String host)? lookupHost,
    this.maxBytes = defaultMaxBytes,
    this.maxConcurrentDownloads = 2,
    this.maxCacheEntries = 1000,
    this.maxFailedKeys = 500,
    this.downloadDeadline = defaultDownloadDeadline,
  }) : _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory,
       _lookupHost = lookupHost ?? InternetAddress.lookup;

  static const int defaultMaxBytes = 5 * 1024 * 1024;
  static const String rootFolderName = 'favorites_covers';

  /// Single total budget across all redirect hops + body streaming.
  static const Duration defaultDownloadDeadline = Duration(seconds: 20);

  final Dio? _dio;
  final ContentSourceRegistry? _registry;
  final Logger? _logger;
  final Directory? _rootDirectory;
  final Future<Directory> Function() _supportDirProvider;
  final Future<List<InternetAddress>> Function(String host) _lookupHost;

  /// Maximum accepted cover payload (5 MB).
  final int maxBytes;
  final int maxConcurrentDownloads;
  final int maxCacheEntries;
  final int maxFailedKeys;
  final Duration downloadDeadline;

  Directory? _resolvedRoot;
  final Map<String, String?> _cache = <String, String?>{};
  final Map<String, ({int generation, Future<bool> future})> _inFlight =
      <String, ({int generation, Future<bool> future})>{};
  final Set<String> _failedKeys = <String>{};

  /// Per-key mutation chain tails: save/delete/versioned-delete for one
  /// key run strictly one-after-another (see [_serialized]).
  final Map<String, Future<void>> _keyTails = <String, Future<void>>{};

  /// Per-key monotonic generation, bumped by [deleteCover]. A save that
  /// captured an older generation must not commit its temp file (no
  /// resurrecting a deleted cover, no overwriting a newer save).
  /// Entries are pruned only once no operation for the key is in
  /// flight (see [_serialized]) — never evicted while active.
  final Map<String, int> _generations = <String, int>{};

  /// Monotonic per-key cover version, bumped on every committed write
  /// (and on versioned delete). Never pruned/reset: a stale captured
  /// version can therefore never alias a newer file at the same path.
  final Map<String, int> _versions = <String, int>{};

  /// Validated addresses per host for the pinned connection factory
  /// (see [_createPinnedHttpClient]); bounded, oldest evicted.
  final Map<String, List<InternetAddress>> _pinnedHosts =
      <String, List<InternetAddress>>{};
  Dio? _ownedDio;
  int _activeDownloads = 0;
  final List<Completer<void>> _waiters = <Completer<void>>[];

  static const int maxRedirects = 5;

  /// Unambiguous key encoding: `("a:b","c")` != `("a","b:c")`.
  static String coverKey(String sourceId, String contentId) =>
      jsonEncode(<String>[sourceId, contentId]);

  int _generationOf(String key) => _generations[key] ?? 0;

  void _bumpGeneration(String key) {
    _generations[key] = _generationOf(key) + 1;
  }

  int _versionOf(String key) => _versions[key] ?? 0;

  void _bumpVersion(String key) {
    _versions[key] = _versionOf(key) + 1;
  }

  bool _mutationActive(String key) =>
      _keyTails.containsKey(key) || _inFlight.containsKey(key);

  /// Resolve [uri]'s host to validated addresses, or null when any
  /// address is private/loopback/link-local/unspecified (or
  /// IPv4-mapped private), resolution is empty, or the lookup fails
  /// or exceeds the remaining total deadline. IP literals were
  /// already classified by [isSafeCoverDestination].
  Future<List<InternetAddress>?> _resolveSafeAddresses(
    Uri uri,
    Stopwatch stopwatch,
  ) async {
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return null;
    if (host.contains(':')) {
      // IPv6 literal (zone id stripped for the address itself).
      return <InternetAddress>[
        InternetAddress(host.split('%').first, type: InternetAddressType.IPv6),
      ];
    }
    final normalized = host.endsWith('.')
        ? host.substring(0, host.length - 1)
        : host;
    final literalV4 = _parseLooseIpv4(normalized);
    if (literalV4 != null) {
      return <InternetAddress>[InternetAddress(literalV4.join('.'))];
    }
    final remaining = downloadDeadline - stopwatch.elapsed;
    if (remaining <= Duration.zero) return null;
    final List<InternetAddress> addresses;
    try {
      addresses = await _lookupHost(host).timeout(remaining);
    } catch (_) {
      return null; // lookup failure/timeout fails closed
    }
    if (addresses.isEmpty) return null;
    for (final address in addresses) {
      final value = address.address.toLowerCase();
      final bool priv;
      if (value.contains(':')) {
        priv = _isPrivateIpv6Literal(value);
      } else {
        final v4 = _parseLooseIpv4(value);
        priv = v4 == null ? true : _isPrivateIpv4Bytes(v4);
      }
      if (priv) return null;
    }
    return addresses;
  }

  /// Dio used for downloads: the injected instance when given (tests),
  /// otherwise a dedicated IO Dio whose connections are pinned to the
  /// validated addresses (see [_pinnedConnectionFactory]).
  Dio get _effectiveDio => _dio ?? (_ownedDio ??= _createDedicatedDio());

  Dio _createDedicatedDio() {
    return Dio(BaseOptions())
      ..httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: _createPinnedHttpClient,
      );
  }

  HttpClient _createPinnedHttpClient() {
    return HttpClient()
      ..connectionFactory = pinnedConnectionFactory
      // Pinning replaces resolution; proxies would bypass it.
      ..findProxy = (_) => 'DIRECT';
  }

  void _pinHost(String host, List<InternetAddress> addresses) {
    _pinnedHosts[host] = addresses;
    while (_pinnedHosts.length > 64) {
      _pinnedHosts.remove(_pinnedHosts.keys.first);
    }
  }

  /// Connect only to the validated address pinned for [url]'s host
  /// (original host/port preserved for TLS SNI and the Host header
  /// by dart:io). Fails closed when nothing validated is pinned.
  @visibleForTesting
  Future<ConnectionTask<Socket>> pinnedConnectionFactory(
    Uri url,
    String? proxyHost,
    int? proxyPort,
  ) async {
    final host = url.host.toLowerCase();
    final pinned = _pinnedHosts[host];
    if (pinned == null || pinned.isEmpty) {
      throw SocketException('No validated address pinned for $host');
    }
    final port = url.hasPort
        ? url.port
        : (url.scheme.toLowerCase() == 'https' ? 443 : 80);
    if (url.scheme.toLowerCase() != 'https') {
      return Socket.startConnect(pinned.first, port);
    }
    // dart:io uses the factory socket directly even for HTTPS, so
    // upgrade to TLS here (SNI/host from the original URI, standard
    // certificate validation). Build on RawSocket/RawSecureSocket so
    // cancellation can destroy the tracked raw handle even during a
    // stalled handshake: SecureSocket.secure detaches the public
    // Socket (its destroy() becomes a no-op) and removes it from the
    // connect task's cancellation set.
    RawSocket? rawSocket;
    ConnectionTask<RawSocket>? tcpTask;
    var cancelled = false;
    final cancelCompleter = Completer<RawSecureSocket>();
    // Observe the cancel future from creation: if cancellation lands
    // while TCP is still connecting (before Future.any subscribes),
    // its error must never surface as unhandled.
    cancelCompleter.future.then((_) {}, onError: (Object _, StackTrace _) {});
    return ConnectionTask.fromSocket<Socket>(
      () async {
        final tcpStart = RawSocket.startConnect(pinned.first, port);
        tcpStart.then(
          (task) {
            tcpTask = task;
            if (cancelled) task.cancel();
          },
          onError: (Object _, StackTrace _) {
            // Surfaced via the await below.
          },
        );
        final task = await tcpStart;
        tcpTask = task;
        final raw = await task.socket;
        rawSocket = raw;
        if (cancelled) {
          unawaited(raw.close());
          throw SocketException('TLS connect cancelled');
        }
        try {
          final handshake = RawSecureSocket.secure(raw, host: url.host);
          // After a cancel wins the race below, swallow the late
          // handshake outcome (and close it if it ever completes).
          handshake.then((secure) {
            if (cancelled) unawaited(secure.close());
          }, onError: (Object _, StackTrace _) {});
          // No public abort exists for a stalled handshake (closing
          // the raw socket does not complete it), so race it against
          // cancellation: task.socket then errors promptly, and
          // onCancel still closes the raw socket so the peer sees EOF.
          final secureRaw = await Future.any<RawSecureSocket>(
            <Future<RawSecureSocket>>[handshake, cancelCompleter.future],
          );
          if (cancelled) {
            unawaited(secureRaw.close());
            throw SocketException('TLS connect cancelled');
          }
          return _PinnedSecureSocket(secureRaw);
        } catch (_) {
          unawaited(raw.close());
          rethrow;
        }
      }(),
      () {
        cancelled = true;
        tcpTask?.cancel();
        if (!cancelCompleter.isCompleted) {
          cancelCompleter.completeError(
            SocketException('TLS connect cancelled'),
          );
        }
        final raw = rawSocket;
        if (raw != null) {
          try {
            raw.shutdown(SocketDirection.both);
          } catch (_) {}
          unawaited(raw.close());
        }
      },
    );
  }

  /// Test seam: set a pin directly (production pins come only from
  /// [_resolveSafeAddresses] validation in [_downloadCover]).
  @visibleForTesting
  void pinHostForTesting(String host, List<InternetAddress> addresses) {
    _pinHost(host.toLowerCase(), addresses);
  }

  /// Test seam: wrap a (fake) [RawSecureSocket] in the pinned socket
  /// adapter so drain/backpressure behavior can be unit-tested
  /// without a TLS peer.
  @visibleForTesting
  static Socket secureSocketForTest(RawSecureSocket raw) =>
      _PinnedSecureSocket(raw);

  /// Run [operation] after every previously queued mutation for [key].
  /// The chain tail never completes with an error, so a failed op
  /// cannot poison later ops; the per-key entry is removed only when
  /// this tail is still the latest and no save is in flight.
  Future<T> _serialized<T>(String key, Future<T> Function() operation) {
    final previous = _keyTails[key];
    final prior = previous == null
        ? Future<void>.value()
        : previous.catchError((_) {});
    final completer = Completer<T>();
    late final Future<void> tail;
    tail = prior
        .then((_) async {
          try {
            completer.complete(await operation());
          } catch (e, st) {
            completer.completeError(e, st);
          }
        })
        .whenComplete(() {
          if (identical(_keyTails[key], tail)) {
            _keyTails.remove(key);
            if (!_inFlight.containsKey(key)) _generations.remove(key);
          }
        });
    _keyTails[key] = tail;
    return completer.future;
  }

  static String fileNameFor(String sourceId, String contentId) {
    final digest = sha256.convert(utf8.encode(coverKey(sourceId, contentId)));
    return '$digest.img';
  }

  /// A cover destination is safe only for http(s) URLs with a non-empty
  /// host, no userinfo, and no loopback/private/link-local/unspecified
  /// IP literals (SSRF guard for initial URL and every redirect hop).
  static bool isSafeCoverDestination(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    var host = uri.host.toLowerCase();
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    if (host.isEmpty) return false;
    if (host == 'localhost' || host.endsWith('.localhost')) return false;
    if (host == 'local' || host.endsWith('.local')) return false;
    if (host.contains(':')) return !_isPrivateIpv6Literal(host);
    final ipv4 = _parseLooseIpv4(host);
    if (ipv4 != null) return !_isPrivateIpv4Bytes(ipv4);
    return true;
  }

  /// Parse an IPv4 literal in any inet_aton spelling (dotted quad,
  /// shorthand `127.1`, single integer, hex `0x7f000001`, octal
  /// `0177...`, mixed per-part radices). Returns the 4 octets, or null
  /// when [host] is not numeric (a hostname). Malformed numeric forms
  /// return the unspecified address so callers reject them.
  static List<int>? _parseLooseIpv4(String host) {
    final parts = host.split('.');
    if (parts.isEmpty || parts.length > 4) return null;
    final values = <int>[];
    for (final part in parts) {
      final value = _parseNumericPart(part);
      if (value == null) return null; // hostname label: not an IP literal
      values.add(value);
    }
    if (values.any((v) => v < 0)) return _unspecifiedV4;
    // inet_aton width rules: leading parts are single octets, the last
    // part fills the remaining bytes big-endian.
    for (var i = 0; i < values.length - 1; i++) {
      if (values[i] > 255) return _unspecifiedV4;
    }
    final lastBits = 8 * (4 - (values.length - 1));
    final last = values.last;
    if (last >= (1 << lastBits)) return _unspecifiedV4;
    final bytes = <int>[...values.sublist(0, values.length - 1)];
    for (var shift = lastBits - 8; shift >= 0; shift -= 8) {
      bytes.add((last >> shift) & 0xFF);
    }
    return bytes;
  }

  static const List<int> _unspecifiedV4 = <int>[0, 0, 0, 0];

  static int? _parseNumericPart(String part) {
    if (part.isEmpty) return null;
    if (part.startsWith('0x') || part.startsWith('0X')) {
      final digits = part.substring(2);
      if (digits.isEmpty || !_isDigits(digits, 16)) return -1;
      return int.tryParse(digits, radix: 16) ?? -1;
    }
    if (!_isDigits(part, 10) && !_isDigits(part, 8)) return null;
    if (part.length > 1 && part.startsWith('0')) {
      // Leading zero: octal (`0177`); `08`/`09` are invalid octal.
      return int.tryParse(part, radix: 8) ?? -1;
    }
    return int.tryParse(part) ?? -1;
  }

  static bool _isDigits(String s, int radix) {
    if (s.isEmpty) return false;
    for (final unit in s.codeUnits) {
      final digit = unit >= 0x30 && unit <= 0x39
          ? unit - 0x30
          : unit >= 0x61 && unit <= 0x66
          ? unit - 0x61 + 10
          : unit >= 0x41 && unit <= 0x46
          ? unit - 0x41 + 10
          : 99;
      if (digit >= radix) return false;
    }
    return true;
  }

  static bool _isPrivateIpv4Bytes(List<int> b) {
    final a = b[0];
    final second = b[1];
    return a == 0 ||
        a == 10 ||
        a == 127 ||
        (a == 172 && second >= 16 && second <= 31) ||
        (a == 192 && second == 168) ||
        (a == 169 && second == 254);
  }

  /// Expand compressed/expanded IPv6 (incl. an IPv4 tail) to 8 hextets
  /// and reject unspecified, loopback, unique-local, link-local, and
  /// IPv4-mapped private addresses. Malformed literals are unsafe.
  static bool _isPrivateIpv6Literal(String host) {
    final h = host.split('%').first; // drop zone id
    if (h.isEmpty) return true;
    final halves = h.split('::');
    if (halves.length > 2) return true;

    List<int>? tailV4;
    var body = h;
    if (h.contains('.')) {
      final cut = h.lastIndexOf(':');
      if (cut < 0) return true;
      tailV4 = _parseLooseIpv4(h.substring(cut + 1));
      if (tailV4 == null || tailV4.length != 4) return true;
      body = h.substring(0, cut);
      if (body.endsWith(':')) body = body.substring(0, body.length - 1);
    }

    int? parseHextet(String s) {
      if (s.isEmpty || s.length > 4 || !_isDigits(s, 16)) return null;
      return int.tryParse(s, radix: 16);
    }

    final left = <int>[];
    final right = <int>[];
    bool parseInto(String part, List<int> out) {
      if (part.isEmpty) return true;
      for (final s in part.split(':')) {
        final v = parseHextet(s);
        if (v == null) return false;
        out.add(v);
      }
      return true;
    }

    if (halves.length == 2) {
      // Recompute against the (possibly v4-stripped) body.
      final bHalves = body.split('::');
      if (bHalves.length != 2) return true;
      if (!parseInto(bHalves[0], left) || !parseInto(bHalves[1], right)) {
        return true;
      }
    } else if (!parseInto(body, left)) {
      return true;
    }

    final tailGroups = tailV4 == null
        ? const <int>[]
        : <int>[(tailV4[0] << 8) | tailV4[1], (tailV4[2] << 8) | tailV4[3]];
    final explicit = left.length + right.length + tailGroups.length;
    if (halves.length == 1 && explicit != 8) return true;
    if (halves.length == 2 && explicit > 8) return true;
    final groups = <int>[
      ...left,
      ...List<int>.filled(8 - explicit, 0),
      ...right,
      ...tailGroups,
    ];
    if (groups.length != 8) return true;

    if (groups.every((g) => g == 0)) return true; // :: unspecified
    if (groups.sublist(0, 7).every((g) => g == 0) && groups[7] == 1) {
      return true; // ::1 loopback (expanded form included)
    }
    if ((groups[0] & 0xFE00) == 0xFC00) return true; // fc00::/7
    if ((groups[0] & 0xFFC0) == 0xFE80) return true; // fe80::/10
    // IPv4-mapped ::ffff:a.b.c.d: range-check the embedded address.
    if (groups.sublist(0, 5).every((g) => g == 0) && groups[5] == 0xFFFF) {
      return _isPrivateIpv4Bytes(<int>[
        groups[6] >> 8,
        groups[6] & 0xFF,
        groups[7] >> 8,
        groups[7] & 0xFF,
      ]);
    }
    return false;
  }

  static int _effectivePort(Uri uri) =>
      uri.hasPort ? uri.port : (uri.scheme.toLowerCase() == 'https' ? 443 : 80);

  static bool _sameOrigin(Uri a, Uri b) =>
      a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      _effectivePort(a) == _effectivePort(b);

  static const Set<String> _sensitiveHeaders = <String>{
    'cookie',
    'authorization',
    'proxy-authorization',
  };

  /// True when [bytes] start with JPEG/PNG/GIF/WebP magic. Rejects HTML
  /// error/Cloudflare pages served with HTTP 200.
  static bool hasValidImageMagicBytes(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true; // JPEG
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true; // PNG
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true; // GIF8
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 && // RIFF
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true; // WebP
    }
    return false;
  }

  Future<Directory> rootDirectory() async {
    final resolved = _resolvedRoot;
    if (resolved != null) return resolved;
    final base = _rootDirectory ?? await _supportDirProvider();
    final dir = _rootDirectory != null
        ? base
        : Directory(p.join(base.path, rootFolderName));
    await dir.create(recursive: true);
    _resolvedRoot = dir;
    return dir;
  }

  Future<File> _fileFor(String sourceId, String contentId) async {
    final root = await rootDirectory();
    return File(p.join(root.path, fileNameFor(sourceId, contentId)));
  }

  void _putCache(String key, String? path) {
    _cache
      ..remove(key)
      ..[key] = path;
    while (_cache.length > maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  void _markFailed(String key) {
    _failedKeys.remove(key);
    _failedKeys.add(key);
    while (_failedKeys.length > maxFailedKeys) {
      _failedKeys.remove(_failedKeys.first);
    }
  }

  bool hasFailed(String sourceId, String contentId) =>
      _failedKeys.contains(coverKey(sourceId, contentId));

  /// Drop the cached resolution for one key (e.g. [Image.file] error).
  void invalidate(String sourceId, String contentId) {
    _cache.remove(coverKey(sourceId, contentId));
  }

  void clearFailure(String sourceId, String contentId) {
    _failedKeys.remove(coverKey(sourceId, contentId));
  }

  /// Resolve the local cover file, or null. Cached result is trusted
  /// until [invalidate]/[deleteCover]; a miss is verified on disk
  /// (async) the first time.
  Future<File?> resolveLocalFile(String sourceId, String contentId) async {
    final key = coverKey(sourceId, contentId);
    if (_cache.containsKey(key)) {
      final cached = _cache[key];
      return cached == null ? null : File(cached);
    }
    // Capture state BEFORE the disk probe: the result may only be
    // cached if the generation is still current and no mutation is
    // active/queued at write time — a stale lookup must never
    // repopulate the cache behind a queued delete (which would make
    // a later re-add skip its download on a phantom cache hit).
    final generation = _generationOf(key);
    void cacheIfCurrent(String? path) {
      if (_generationOf(key) == generation && !_mutationActive(key)) {
        _putCache(key, path);
      }
    }

    try {
      final file = await _fileFor(sourceId, contentId);
      final exists = await file.exists();
      if (!exists || await file.length() <= 0) {
        cacheIfCurrent(null);
        return null;
      }
      cacheIfCurrent(file.path);
      return file;
    } catch (_) {
      // path_provider unavailable (tests) / IO error: behave as miss.
      cacheIfCurrent(null);
      return null;
    }
  }

  /// [resolveLocalFile] plus the file's monotonic version, for
  /// versioned corrupt-file cleanup.
  Future<LocalCoverEntry?> resolveLocalFileEntry(
    String sourceId,
    String contentId,
  ) async {
    final file = await resolveLocalFile(sourceId, contentId);
    if (file == null) return null;
    return LocalCoverEntry(file, _versionOf(coverKey(sourceId, contentId)));
  }

  /// Best-effort download + atomic store. Never throws; returns success.
  /// Dedupes in-flight keys, caps concurrency, suppresses keys that
  /// already failed (until [deleteCover]/[clearFailure]).
  Future<bool> saveCover({
    required String sourceId,
    required String contentId,
    required String coverUrl,
  }) {
    final key = coverKey(sourceId, contentId);
    final existing = _inFlight[key];
    // Join only a save started under the current generation: after a
    // deleteCover bump, a re-add must queue a fresh save behind the
    // delete instead of joining the stale pre-delete future.
    if (existing != null && existing.generation == _generationOf(key)) {
      return existing.future;
    }
    // Capture OUR generation at enqueue: any delete queued behind us
    // bumps it before our op runs, and the op then discards itself
    // (incl. never poisoning failed-key suppression) instead of
    // racing the delete.
    final enqueuedGeneration = _generationOf(key);
    late final Future<bool> future;
    // Block body: `() => _inFlight.remove(key)` would return the
    // in-flight future itself and whenComplete would await itself.
    future =
        _serialized(
          key,
          () => _saveCoverInner(
            sourceId,
            contentId,
            coverUrl,
            key,
            enqueuedGeneration,
          ),
        ).whenComplete(() {
          if (identical(_inFlight[key]?.future, future)) {
            _inFlight.remove(key);
          }
        });
    _inFlight[key] = (generation: enqueuedGeneration, future: future);
    return future;
  }

  Future<bool> _saveCoverInner(
    String sourceId,
    String contentId,
    String coverUrl,
    String key,
    int enqueuedGeneration,
  ) async {
    bool isStale() => _generationOf(key) != enqueuedGeneration;

    final initial = Uri.tryParse(coverUrl.trim());
    if (initial == null || !isSafeCoverDestination(initial)) {
      if (!isStale()) _markFailed(key);
      return false;
    }
    // Deleted while queued: discard before DNS/download and never
    // record a failure that would suppress the queued re-add.
    if (isStale()) return false;
    if (_failedKeys.contains(key)) return false;
    if (await resolveLocalFile(sourceId, contentId) != null) return true;
    final dio = _effectiveDio;
    // One stopwatch budgets the initial lookup + hops + body.
    final stopwatch = Stopwatch()..start();
    final initialAddresses = await _resolveSafeAddresses(initial, stopwatch);
    if (initialAddresses == null) {
      if (!isStale()) _markFailed(key);
      return false;
    }

    await _acquireSlot();
    File? tmpFile;
    try {
      final target = await _fileFor(sourceId, contentId);
      final tmp = File('${target.path}.tmp');
      tmpFile = tmp;
      final downloaded = await _downloadCover(
        dio: dio,
        initial: initial,
        initialAddresses: initialAddresses,
        stopwatch: stopwatch,
        sourceId: sourceId,
        consumeBody: (stream, token) => _streamToTempFile(stream, tmp, token),
      );
      if (!downloaded) {
        if (!isStale()) _markFailed(key);
        return false;
      }
      if (isStale()) return false; // finally removes the .tmp file.
      await tmpFile.rename(target.path);
      tmpFile = null;
      if (isStale()) {
        // Deleted while renaming: do not resurrect the cover.
        try {
          await target.delete();
        } catch (_) {}
        return false;
      }
      _failedKeys.remove(key);
      _bumpVersion(key);
      _putCache(key, target.path);
      return true;
    } catch (e) {
      _logger?.d('FavoriteCoverStore.saveCover failed for $key: $e');
      if (!isStale()) _markFailed(key);
      return false;
    } finally {
      // Slot release is guaranteed here, before any temp cleanup.
      _releaseSlot();
      final tmp = tmpFile;
      if (tmp != null) {
        try {
          await tmp.delete();
        } catch (_) {
          try {
            await Directory(tmp.path).delete(recursive: true);
          } catch (_) {
            // Already gone / never written.
          }
        }
      }
    }
  }

  /// Fetch [coverUrl] bytes through the exact validated transport
  /// (safe-destination check, DNS pinning, per-hop origin-scoped
  /// headers, redirect validation, total deadline, [maxBytes] cap,
  /// image-magic check, concurrency slot) WITHOUT writing to disk
  /// or touching failed-key/cache state. For read-only consumers
  /// (Online favorites tab, which has no local row to persist to).
  /// Returns null on any validation/transport failure.
  Future<Uint8List?> fetchCoverBytes({
    required String sourceId,
    required String coverUrl,
  }) async {
    final initial = Uri.tryParse(coverUrl.trim());
    if (initial == null || !isSafeCoverDestination(initial)) return null;
    final stopwatch = Stopwatch()..start();
    final initialAddresses = await _resolveSafeAddresses(initial, stopwatch);
    if (initialAddresses == null) return null;
    await _acquireSlot();
    try {
      Uint8List? fetched;
      final ok = await _downloadCover(
        dio: _effectiveDio,
        initial: initial,
        initialAddresses: initialAddresses,
        stopwatch: stopwatch,
        sourceId: sourceId,
        consumeBody: (stream, token) async {
          fetched = await _streamToMemoryBytes(stream, token);
          return fetched != null;
        },
      );
      return ok ? fetched : null;
    } catch (e) {
      _logger?.d('FavoriteCoverStore.fetchCoverBytes failed: $e');
      return null;
    } finally {
      _releaseSlot();
    }
  }

  /// Stream [initial] (validating every redirect hop, max
  /// [maxRedirects]) into the [consumeBody] sink, aborting the
  /// moment the body exceeds [maxBytes] so oversized payloads never
  /// fill RAM. Returns true only for a non-empty body with valid
  /// image magic bytes (magic enforcement lives in the consumers).
  Future<bool> _downloadCover({
    required Dio dio,
    required Uri initial,
    required List<InternetAddress> initialAddresses,
    required Stopwatch stopwatch,
    required String sourceId,
    required Future<bool> Function(
      Stream<List<int>> stream,
      CancelToken cancelToken,
    )
    consumeBody,
  }) async {
    final deadlineToken = CancelToken();
    // One total deadline for lookup + every hop + the body: the timer
    // only budgets what is left of it.
    final remaining = downloadDeadline - stopwatch.elapsed;
    if (remaining <= Duration.zero) return false;
    final deadlineTimer = Timer(remaining, () {
      deadlineToken.cancel('cover download deadline exceeded');
    });
    CancelToken? activeHopToken;
    try {
      var current = initial;
      for (var hop = 0; ; hop++) {
        if (deadlineToken.isCancelled) return false;
        // Per-hop token: cancelling it makes Dio close the response
        // and cancel the upstream subscription (discarded redirect
        // bodies included); the deadline token fans out into it.
        final hopToken = CancelToken();
        activeHopToken = hopToken;
        unawaited(() async {
          try {
            await deadlineToken.whenCancel;
          } catch (_) {
            // whenCancel completes with the cancel error; swallow.
          }
          if (!hopToken.isCancelled) hopToken.cancel();
        }());
        // Validate + pin this hop's addresses before connecting
        // (hop 0 reuses the initial lookup; lookups are bounded by
        // the remaining deadline inside _resolveSafeAddresses).
        final addresses = hop == 0
            ? initialAddresses
            : await _resolveSafeAddresses(current, stopwatch);
        if (addresses == null) return false;
        _pinHost(current.host.toLowerCase(), addresses);
        final headers = _headersForHop(sourceId, initial, current);
        final response = await dio.get<ResponseBody>(
          current.toString(),
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            // Every status reaches our branches so 4xx/5xx bodies are
            // discarded through the same cancel/close path as 3xx.
            validateStatus: (_) => true,
            headers: headers,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 30),
            sendTimeout: const Duration(seconds: 15),
          ),
          cancelToken: hopToken,
        );
        final status = response.statusCode ?? 0;
        if (status >= 300 && status < 400) {
          final location = response.headers.value('location');
          // Cancel this hop (Dio then closes the response and
          // cancels the upstream stream) before following the hop.
          hopToken.cancel('redirect discarded');
          await _discardResponse(response.data);
          if (location == null ||
              location.trim().isEmpty ||
              hop >= maxRedirects) {
            return false;
          }
          final next = current.resolve(location.trim());
          if (!isSafeCoverDestination(next)) return false;
          // Address validation happens at the top of the next hop.
          current = next;
          continue;
        }
        if (status < 200 || status >= 300) {
          hopToken.cancel('non-success response discarded');
          await _discardResponse(response.data);
          return false;
        }

        final contentLength = int.tryParse(
          response.headers.value(Headers.contentLengthHeader) ?? '',
        );
        if (contentLength != null && contentLength > maxBytes) {
          hopToken.cancel('cover exceeds size cap');
          await _discardResponse(response.data);
          return false;
        }
        final stream = response.data?.stream;
        if (stream == null) return false;
        return await consumeBody(stream, hopToken);
      }
    } finally {
      // Always cancel the active hop (success, error status, or
      // exception) so its response stream is released.
      final hop = activeHopToken;
      if (hop != null && !hop.isCancelled) hop.cancel('download finished');
      deadlineTimer.cancel();
    }
  }

  /// Source headers for one hop: forwarded verbatim only to the
  /// initial origin; cross-origin hops strip credential headers.
  Map<String, String>? _headersForHop(
    String sourceId,
    Uri initial,
    Uri current,
  ) {
    final headers = _registry
        ?.getSource(sourceId)
        ?.getImageDownloadHeaders(imageUrl: current.toString());
    if (headers == null || _sameOrigin(initial, current)) return headers;
    return <String, String>{
      for (final entry in headers.entries)
        if (!_sensitiveHeaders.contains(entry.key.toLowerCase()))
          entry.key: entry.value,
    };
  }

  /// Cancel our subscription to a discarded response body. (The
  /// per-hop CancelToken cancelled by the caller is what makes Dio
  /// close the adapter response and cancel the upstream stream;
  /// this only releases our side of the forwarded stream.)
  Future<void> _discardResponse(ResponseBody? body) async {
    final stream = body?.stream;
    if (stream == null) return;
    final sub = stream.listen((_) {}, onError: (Object _) {});
    try {
      await sub.cancel();
    } catch (_) {
      // Already done/cancelled: the discard is best-effort here.
    }
  }

  /// Pump [stream] into bounded memory with the same hard byte cap,
  /// magic check, and cancellation semantics as [_streamToTempFile].
  /// Returns the bytes, or null when the body is empty, oversized,
  /// errored, cancelled, or fails the magic check. Never touches
  /// disk.
  Future<Uint8List?> _streamToMemoryBytes(
    Stream<List<int>> stream,
    CancelToken cancelToken,
  ) async {
    final chunks = <Uint8List>[];
    var total = 0;
    var exceeded = false;
    Object? streamError;
    final head = <int>[];
    final done = Completer<void>();
    late final StreamSubscription<List<int>> sub;
    sub = stream.listen(
      (chunk) {
        total += chunk.length;
        if (total > maxBytes) {
          exceeded = true;
          cancelToken.cancel('cover exceeds size cap');
          unawaited(sub.cancel());
          if (!done.isCompleted) done.complete();
          return;
        }
        if (head.length < 12) {
          head.addAll(chunk.take(12 - head.length));
        }
        chunks.add(Uint8List.fromList(chunk));
      },
      onError: (Object e) {
        streamError = e;
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    unawaited(() async {
      try {
        await cancelToken.whenCancel;
      } catch (_) {}
      if (!done.isCompleted) done.complete();
      try {
        await sub.cancel();
      } catch (_) {}
    }());

    await done.future;
    try {
      await sub.cancel();
    } catch (_) {}

    if (exceeded ||
        streamError != null ||
        cancelToken.isCancelled ||
        total == 0 ||
        !hasValidImageMagicBytes(head)) {
      return null;
    }
    final bytes = Uint8List(total);
    var offset = 0;
    for (final chunk in chunks) {
      bytes.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return bytes;
  }

  /// Pump [stream] into [tmpFile] with a hard byte cap. Write/close
  /// failures fail the save (the caller deletes the temp file);
  /// `sink.done` is observed from the start so write errors never
  /// surface as unhandled async errors.
  Future<bool> _streamToTempFile(
    Stream<List<int>> stream,
    File tmpFile,
    CancelToken cancelToken,
  ) async {
    final sink = tmpFile.openWrite();
    Object? sinkError;
    final sinkDone = sink.done.then<void>(
      (_) {},
      onError: (Object e) {
        sinkError ??= e;
      },
    );

    var total = 0;
    var exceeded = false;
    Object? streamError;
    final head = <int>[];
    final done = Completer<void>();
    late final StreamSubscription<List<int>> sub;
    sub = stream.listen(
      (chunk) {
        total += chunk.length;
        if (total > maxBytes) {
          exceeded = true;
          cancelToken.cancel('cover exceeds size cap');
          unawaited(sub.cancel());
          if (!done.isCompleted) done.complete();
          return;
        }
        if (head.length < 12) {
          head.addAll(chunk.take(12 - head.length));
        }
        try {
          sink.add(chunk);
        } catch (e) {
          sinkError ??= e;
          unawaited(sub.cancel());
          if (!done.isCompleted) done.complete();
        }
      },
      onError: (Object e) {
        streamError = e;
        if (!done.isCompleted) done.complete();
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    // Deadline/cancel outside this loop must also unblock the pump.
    unawaited(() async {
      try {
        await cancelToken.whenCancel;
      } catch (_) {
        // whenCancel completes with the cancel error; swallow here,
        // the pump treats cancellation as termination below.
      }
      if (!done.isCompleted) done.complete();
      try {
        await sub.cancel();
      } catch (_) {}
    }());

    await done.future;
    try {
      await sub.cancel();
    } catch (_) {}
    try {
      await sink.flush();
    } catch (e) {
      sinkError ??= e;
    }
    try {
      await sink.close();
    } catch (e) {
      sinkError ??= e; // close failure fails the save; never swallowed
    }
    await sinkDone;

    if (exceeded ||
        streamError != null ||
        sinkError != null ||
        cancelToken.isCancelled ||
        total == 0 ||
        !hasValidImageMagicBytes(head)) {
      return false;
    }
    return true;
  }

  /// Delete the local cover (idempotent) and forget failure/cache state
  /// so a later re-add may retry the download.
  Future<void> deleteCover(String sourceId, String contentId) {
    final key = coverKey(sourceId, contentId);
    // Bump first (synchronously): any in-flight save for this key now
    // holds a stale generation and will discard its temp file instead
    // of resurrecting the cover, and a re-add cannot join that save.
    _bumpGeneration(key);
    _cache.remove(key);
    _failedKeys.remove(key);
    return _serialized<void>(key, () async {
      try {
        final file = await _fileFor(sourceId, contentId);
        await _deleteFileAndTemp(file);
      } catch (_) {
        // Root unavailable (tests): nothing to delete.
      }
    });
  }

  Future<void> _deleteFileAndTemp(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // Idempotent: nothing to delete.
    }
    try {
      await File('${file.path}.tmp').delete();
    } on PathNotFoundException {
      // No in-flight temp file.
    }
  }

  /// Serialized conditional delete: removes the cover only when its
  /// monotonic version still equals [expectedVersion] (a valid newer
  /// replacement committed meanwhile is never deleted). Returns
  /// whether anything was deleted.
  Future<bool> deleteCoverIfVersionMatches(
    String sourceId,
    String contentId,
    int expectedVersion,
  ) {
    final key = coverKey(sourceId, contentId);
    return _serialized<bool>(key, () async {
      try {
        if (_versionOf(key) != expectedVersion) return false;
        final file = await _fileFor(sourceId, contentId);
        _bumpGeneration(key);
        _bumpVersion(key);
        _cache.remove(key);
        _failedKeys.remove(key);
        await _deleteFileAndTemp(file);
        return true;
      } catch (_) {
        return false;
      }
    });
  }

  Future<void> _acquireSlot() async {
    if (_activeDownloads < maxConcurrentDownloads) {
      _activeDownloads++;
      return;
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    await waiter.future;
  }

  void _releaseSlot() {
    if (_waiters.isNotEmpty) {
      // Hand the slot directly to the next waiter (count unchanged).
      _waiters.removeAt(0).complete();
    } else {
      _activeDownloads--;
    }
  }
}

/// [Socket] facade over a [RawSecureSocket] for pinned HTTPS factory
/// connections: pumps decrypted bytes to a data stream and forwards
/// writes (with partial-write draining), so [destroy] really closes
/// the underlying TLS socket.
class _PinnedSecureSocket extends Stream<Uint8List> implements Socket {
  _PinnedSecureSocket(this._raw) {
    // Observe done from creation so a terminal error is never
    // reported as unhandled when nobody awaited it yet.
    _doneCompleter.future.then((_) {}, onError: (Object _, StackTrace _) {});
    _subscription = _raw.listen(
      _onRawEvent,
      onError: _onRawError,
      onDone: () => _terminate(),
    );
  }

  final RawSecureSocket _raw;
  late final StreamController<Uint8List> _controller =
      StreamController<Uint8List>(
        onPause: () {
          if (!_terminated) {
            try {
              _raw.readEventsEnabled = false;
            } catch (_) {}
          }
        },
        onResume: () {
          if (!_terminated) {
            try {
              _raw.readEventsEnabled = true;
            } catch (_) {}
          }
        },
        onCancel: () => destroy(),
      );
  final Completer<void> _doneCompleter = Completer<void>();
  final List<Uint8List> _pendingWrites = <Uint8List>[];
  final List<Completer<void>> _flushWaiters = <Completer<void>>[];
  StreamSubscription<RawSocketEvent>? _subscription;
  bool _terminated = false;
  bool _rawClosed = false;
  (Object, StackTrace?)? _terminalError;
  Future<void>? _closeFuture;
  int _pendingWriteBytes = 0;
  Completer<void>? _addStreamCompleter;
  StreamSubscription<List<int>>? _addStreamSubscription;

  /// addStream pauses its input above this queued-bytes watermark and
  /// resumes once drained to half of it (bounded backpressure).
  static const int _maxPendingWriteBytes = 256 * 1024;
  static const int _lowWatermark = _maxPendingWriteBytes ~/ 2;

  void _onRawEvent(RawSocketEvent event) {
    try {
      if (event == RawSocketEvent.read || event == RawSocketEvent.readClosed) {
        Uint8List? data;
        while ((data = _raw.read()) != null) {
          if (data!.isNotEmpty && !_controller.isClosed) {
            _controller.add(data);
          }
        }
      }
      if (event == RawSocketEvent.write) _drainWrites();
      if (event == RawSocketEvent.readClosed ||
          event == RawSocketEvent.closed) {
        if (_pendingWrites.isNotEmpty && !_terminated) {
          // Peer hung up with bytes still queued: those writes will
          // never drain — fail flush/close waiters instead of
          // silently discarding them as success.
          _terminate(
            error: SocketException(
              'Peer closed with queued writes undelivered',
            ),
            stack: StackTrace.current,
          );
        } else {
          _terminate();
        }
      }
    } catch (e, stack) {
      _onRawError(e, stack);
    }
  }

  void _onRawError(Object error, StackTrace stack) {
    _terminate(error: error, stack: stack);
  }

  /// Single idempotent terminal path (error/close/destroy/cancel):
  /// fail pending flush waiters, surface [error] on the controller
  /// and [done], close the controller, and close the raw socket once.
  void _terminate({Object? error, StackTrace? stack}) {
    if (_terminated) return;
    _terminated = true;
    if (error != null) _terminalError = (error, stack);
    final addStreamCompleter = _addStreamCompleter;
    if (addStreamCompleter != null && !addStreamCompleter.isCompleted) {
      addStreamCompleter.completeError(
        error ?? SocketException('Socket closed'),
        stack,
      );
    }
    final waiters = List<Completer<void>>.of(_flushWaiters);
    _flushWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) {
        waiter.completeError(error ?? SocketException('Socket closed'), stack);
      }
    }
    if (error != null && !_controller.isClosed) {
      _controller.addError(error, stack);
    }
    if (!_doneCompleter.isCompleted) {
      if (error != null) {
        _doneCompleter.completeError(error, stack);
      } else {
        _doneCompleter.complete();
      }
    }
    _pendingWrites.clear();
    _pendingWriteBytes = 0;
    _subscription?.cancel();
    if (!_controller.isClosed) _controller.close();
    _closeRawOnce();
  }

  void _closeRawOnce() {
    if (_rawClosed) return;
    _rawClosed = true;
    try {
      unawaited(
        _raw.close().then((_) {}, onError: (Object _, StackTrace _) {}),
      );
    } catch (_) {
      // close() is specified to never throw; ignore defensively.
    }
  }

  void _completeFlushWaiters() {
    final waiters = List<Completer<void>>.of(_flushWaiters);
    _flushWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  void _drainWrites() {
    while (_pendingWrites.isNotEmpty && !_terminated) {
      final chunk = _pendingWrites.first;
      final int written;
      try {
        written = _raw.write(chunk);
      } catch (e, stack) {
        _terminate(error: e, stack: stack);
        return;
      }
      _pendingWriteBytes -= written;
      if (written >= chunk.length) {
        _pendingWrites.removeAt(0);
        continue;
      }
      if (written > 0) _pendingWrites[0] = chunk.sublist(written);
      try {
        _raw.writeEventsEnabled = true;
      } catch (_) {}
      // Partial drain may already drop us below the low watermark:
      // resume paused input now, not only at an empty queue.
      _maybeResumeAddStream();
      return;
    }
    if (_pendingWrites.isEmpty) _completeFlushWaiters();
    _maybeResumeAddStream();
  }

  void _maybeResumeAddStream() {
    final sub = _addStreamSubscription;
    if (sub != null && sub.isPaused && _pendingWriteBytes <= _lowWatermark) {
      sub.resume();
    }
  }

  // Stream<Uint8List>
  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  // IOSink
  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) {
    if (_terminated) return;
    final bytes = Uint8List.fromList(data);
    _pendingWrites.add(bytes);
    _pendingWriteBytes += bytes.length;
    _drainWrites();
  }

  /// Consume [stream] into the sink. If the socket terminates or
  /// errors while consuming, the input subscription is cancelled and
  /// the returned future completes with the terminal error — it never
  /// keeps consuming or reports success after a terminal failure.
  /// Input is paused above [_maxPendingWriteBytes] queued bytes and
  /// resumed once drained (bounded backpressure).
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    final completer = Completer<void>();
    _addStreamCompleter = completer;
    late final StreamSubscription<List<int>> sub;
    sub = stream.listen(
      (data) {
        if (_terminated) {
          final error = _terminalError;
          if (!completer.isCompleted) {
            completer.completeError(
              error?.$1 ?? SocketException('Socket closed'),
              error?.$2,
            );
          }
          unawaited(sub.cancel());
          return;
        }
        add(data);
        final error = _terminalError;
        if (error != null) {
          if (!completer.isCompleted) {
            completer.completeError(error.$1, error.$2);
          }
          unawaited(sub.cancel());
          return;
        }
        if (_pendingWriteBytes > _maxPendingWriteBytes) sub.pause();
      },
      onError: (Object e, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      },
      onDone: () async {
        // Input EOF is not sink completion: queued writes must drain
        // first, and a deferred write error must fail addStream.
        try {
          await _waitForDrain();
        } catch (e, st) {
          if (!completer.isCompleted) completer.completeError(e, st);
          return;
        }
        final error = _terminalError;
        if (error != null) {
          if (!completer.isCompleted) {
            completer.completeError(error.$1, error.$2);
          }
        } else if (!completer.isCompleted) {
          completer.complete();
        }
      },
      cancelOnError: true,
    );
    _addStreamSubscription = sub;
    try {
      await completer.future;
    } finally {
      if (identical(_addStreamCompleter, completer)) {
        _addStreamCompleter = null;
        _addStreamSubscription = null;
      }
      await sub.cancel();
    }
  }

  @override
  void write(Object? obj) {
    add(encoding.encode(obj?.toString() ?? 'null'));
  }

  @override
  void writeln([Object? obj = '']) {
    write(obj);
    write('\n');
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    var first = true;
    for (final obj in objects) {
      if (!first) write(separator);
      first = false;
      write(obj);
    }
  }

  @override
  void writeCharCode(int charCode) {
    add(encoding.encode(String.fromCharCode(charCode)));
  }

  @override
  Future<void> flush() {
    final error = _terminalError;
    if (error != null) return Future<void>.error(error.$1, error.$2);
    if (_terminated) {
      return Future<void>.error(SocketException('Socket closed'));
    }
    if (_pendingWrites.isEmpty) return Future<void>.value();
    final waiter = Completer<void>();
    _flushWaiters.add(waiter);
    return waiter.future;
  }

  /// Wait until queued writes drain. Delegates to [flush] in all
  /// cases so a stored terminal error is rethrown even when the
  /// queue is already empty (e.g. after _terminate cleared it).
  Future<void> _waitForDrain() => flush();

  @override
  Future<dynamic> get done => _doneCompleter.future;

  @override
  Future<dynamic> close() {
    final existing = _closeFuture;
    if (existing != null) return existing;
    final future = _closeImpl();
    _closeFuture = future;
    return future;
  }

  void _completeDoneAfterClose(Object? error, StackTrace? stack) {
    if (_doneCompleter.isCompleted) return;
    if (error != null) {
      _doneCompleter.completeError(error, stack);
    } else {
      _doneCompleter.complete();
    }
  }

  Future<void> _closeImpl() async {
    // Queued writes must reach the wire before shutdown(send);
    // send-side completion does not wait for peer EOF.
    Object? error;
    StackTrace? stack;
    try {
      await _waitForDrain();
    } catch (e, st) {
      error = e;
      stack = st;
    }
    if (error == null && !_terminated) {
      try {
        _raw.shutdown(SocketDirection.send);
      } catch (e, st) {
        error = e;
        stack = st;
        _terminate(error: e, stack: st);
      }
    }
    _completeDoneAfterClose(error, stack);
    if (error != null) {
      Error.throwWithStackTrace(error, stack ?? StackTrace.current);
    }
  }

  // Socket
  @override
  void destroy() {
    _terminate();
  }

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _raw.setOption(option, enabled);

  @override
  Uint8List getRawOption(RawSocketOption option) => _raw.getRawOption(option);

  @override
  void setRawOption(RawSocketOption option) => _raw.setRawOption(option);

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    throw UnsupportedError('Cannot send errors on sockets');
  }

  @override
  int get port => _raw.port;

  @override
  int get remotePort => _raw.remotePort;

  @override
  InternetAddress get address => _raw.address;

  @override
  InternetAddress get remoteAddress => _raw.remoteAddress;
}
