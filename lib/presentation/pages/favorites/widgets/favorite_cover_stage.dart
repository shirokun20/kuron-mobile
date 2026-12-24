import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:kuron_core/kuron_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/services/favorite_cover_store.dart';

/// Aspect-safe decode sizes: width-only resize preserves the natural
/// aspect ratio (exact 400x600/48x64 resize would distort artwork).
ImageProvider _foregroundResize(ImageProvider provider) =>
    ResizeImage(provider, width: FavoriteCoverStage.foregroundCacheWidth);

ImageProvider _ambientResize(ImageProvider provider) =>
    ResizeImage(provider, width: FavoriteCoverStage.ambientCacheWidth);

/// Builds the card body from one resolved cover: a downscaled ambient
/// backdrop layer and the uncropped foreground layer.
typedef FavoriteCoverStageBuilder = Widget Function(
  BuildContext context,
  Widget ambientLayer,
  Widget foregroundLayer,
);

/// Owns cover resolution for a favorite card. Offline
/// ([persistLocalCover] true): the [FavoriteCoverStore] local flow is
/// the single validated fetch+persistence path. Online: one
/// read-only validated byte fetch via the store feeds both layers
/// from one `MemoryImage`, persisting nothing. When [builder] is
/// null, returns the foreground directly.
class FavoriteCoverStage extends StatefulWidget {
  const FavoriteCoverStage({
    super.key,
    required this.contentId,
    required this.sourceId,
    required this.coverUrl,
    required this.blurThumbnails,
    this.coverStore,
    this.registry,
    this.persistLocalCover = true,
    this.foregroundFit = BoxFit.contain,
    this.builder,
  });

  final String contentId;
  final String? sourceId;
  final String coverUrl;
  final bool blurThumbnails;

  /// False on the Online account tab: never resolve/backfill local
  /// covers there (no local favorite row owns cleanup).
  final bool persistLocalCover;
  final BoxFit foregroundFit;
  final FavoriteCoverStageBuilder? builder;

  /// Item #229: durable local covers + source headers, injected from
  /// FavoritesScreen initState scope (never `getIt` in build).
  final FavoriteCoverStore? coverStore;
  final ContentSourceRegistry? registry;

  static const int foregroundCacheWidth = 400;
  static const int foregroundCacheHeight = 600;
  static const int ambientCacheWidth = 48;
  static const int ambientCacheHeight = 64;

  @override
  State<FavoriteCoverStage> createState() => _FavoriteCoverStageState();
}

class _FavoriteCoverStageState extends State<FavoriteCoverStage> {
  static final Map<String, String> _resolvedHitomiCoverCache =
      <String, String>{};
  static final Map<String, Future<String?>> _hitomiCoverInFlight =
      <String, Future<String?>>{};

  String? _resolvedCoverUrl;
  String? _localCoverPath;
  int? _localCoverVersion;
  bool _backfillEnqueued = false;

  /// Single-flight network bytes (one cold-cache load shared by the
  /// ambient + foreground layers), keyed by url+headers fingerprint.
  String? _networkBytesKey;
  Uint8List? _networkBytes;
  bool _networkLoadFailed = false;
  Future<void>? _networkLoadInFlight;

  /// Dedupes corrupt-file cleanup so ambient + foreground decode
  /// errors for the same version trigger exactly one delete.
  String? _corruptCleanupDone;

  /// Single-shot guards: corrupt-file recovery and refreshed-Hitomi
  /// recovery each run at most once per card identity, so a
  /// replacement that also fails can never retry-loop. Reset only
  /// when the card identity changes (didUpdateWidget).
  bool _corruptRecoveryAttempted = false;
  bool _hitomiRecoveryAttempted = false;

  /// Bumped whenever the card identity changes; async completions
  /// captured under an older token are dropped so a reused card
  /// never flashes another item's cover.
  int _identityToken = 0;

  @override
  void initState() {
    super.initState();
    _resolvedCoverUrl = widget.coverUrl;
    _refreshHitomiCoverIfNeeded();
    _resolveLocalCover();
  }

  @override
  void didUpdateWidget(covariant FavoriteCoverStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.contentId != widget.contentId ||
        oldWidget.coverUrl != widget.coverUrl ||
        oldWidget.sourceId != widget.sourceId) {
      _identityToken++;
      _resolvedCoverUrl =
          _resolvedHitomiCoverCache[widget.contentId] ?? widget.coverUrl;
      _setLocalCover(null, null);
      _backfillEnqueued = false;
      _corruptRecoveryAttempted = false;
      _hitomiRecoveryAttempted = false;
      _networkBytes = null;
      _networkBytesKey = null;
      _networkLoadFailed = false;
      _networkLoadInFlight = null;
      _refreshHitomiCoverIfNeeded();
      _resolveLocalCover();
    }
  }

  /// Item #229: local durable cover first; when this visible card has
  /// none, enqueue one bounded backfill (store caps concurrency at 2
  /// and suppresses failed keys, so scrolling never stampedes).
  Future<void> _resolveLocalCover() async {
    if (!widget.persistLocalCover) return;
    final store = widget.coverStore;
    final sourceId = widget.sourceId;
    if (store == null || sourceId == null || sourceId.isEmpty) return;
    final contentId = widget.contentId;
    final token = _identityToken;
    bool isCurrent() =>
        mounted &&
        _identityToken == token &&
        widget.sourceId == sourceId &&
        widget.contentId == contentId;
    LocalCoverEntry? entry;
    try {
      entry = await store.resolveLocalFileEntry(sourceId, contentId);
    } catch (_) {
      return;
    }
    final file = entry?.file;
    final fileVersion = entry?.version;
    if (!isCurrent()) return;
    if (file != null) {
      setState(() => _setLocalCover(file.path, fileVersion));
      return;
    }
    if (_backfillEnqueued || store.hasFailed(sourceId, contentId)) return;
    _backfillEnqueued = true;
    final url = (_resolvedCoverUrl?.isNotEmpty ?? false)
        ? _resolvedCoverUrl!
        : widget.coverUrl;
    if (url.isEmpty) return;
    // Async closure: sync/async store failures stay contained.
    unawaited(() async {
      try {
        final saved = await store.saveCover(
          sourceId: sourceId,
          contentId: contentId,
          coverUrl: url,
        );
        if (!saved || !isCurrent()) return;
        final refreshed = await store.resolveLocalFileEntry(
          sourceId,
          contentId,
        );
        if (isCurrent() && refreshed != null) {
          setState(
            () => _setLocalCover(refreshed.file.path, refreshed.version),
          );
        }
      } catch (_) {}
    }());
  }

  /// Assign the displayed local cover, evicting BOTH the foreground
  /// (width 400) and ambient (width 48) `ResizeImage` cache entries when
  /// path OR version changed at the same path (providers compare by
  /// path, so a retained decode error from the old version must never
  /// be reused for the replacement bytes in either layer). Eviction
  /// providers are built with the exact same width-only construction
  /// as the displayed layers, so obtainKey matches.
  void _setLocalCover(String? path, int? version) {
    final previousPath = _localCoverPath;
    if (previousPath != null &&
        (previousPath != path || _localCoverVersion != version)) {
      unawaited(
        _foregroundResize(FileImage(File(previousPath)))
            .evict(configuration: ImageConfiguration.empty),
      );
      unawaited(
        _ambientResize(FileImage(File(previousPath)))
            .evict(configuration: ImageConfiguration.empty),
      );
    }
    _localCoverPath = path;
    _localCoverVersion = version;
  }

  /// Corrupt local cover cleanup shared by ambient + foreground decode
  /// errors. The identity/version guard runs BEFORE any delete: a
  /// stale callback (card reused for another item, or a newer version
  /// already displayed) must never delete the current cover. Deduped
  /// per source|content|version|path so both layers firing for the
  /// same corrupt version delete exactly once.
  void _handleCorruptLocalCover({
    required int token,
    required String? sourceId,
    required String contentId,
    required int? coverVersion,
    required String path,
  }) {
    if (coverVersion == null) return;
    final cleanupKey = '$sourceId|$contentId|$coverVersion|$path';
    if (_corruptCleanupDone == cleanupKey) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_corruptCleanupDone == cleanupKey) return;
      if (!mounted ||
          _identityToken != token ||
          _localCoverVersion != coverVersion ||
          _localCoverPath != path ||
          widget.sourceId != sourceId ||
          widget.contentId != contentId) {
        return;
      }
      _corruptCleanupDone = cleanupKey;
      setState(() => _setLocalCover(null, null));
      // Claim the single-shot recovery synchronously (before any
      // await): ambient+foreground dedupe already prevents a
      // second cleanup for this version, and a replacement that
      // also fails must never trigger a second re-fetch. Cleanup
      // itself is NOT single-shot — every distinct corrupt version
      // still gets its own awaited version-matched delete inside
      // _recoverAfterCorruptCover.
      final attemptRecovery = !_corruptRecoveryAttempted;
      _corruptRecoveryAttempted = true;
      _recoverAfterCorruptCover(
        token: token,
        sourceId: sourceId,
        contentId: contentId,
        corruptVersion: coverVersion,
        corruptPath: path,
        attemptRecovery: attemptRecovery,
      );
    });
  }

  /// Bounded single-shot store-only recovery after corrupt-file
  /// cleanup. ORDERING IS LOAD-BEARING with the real store: the
  /// version-matched delete is AWAITED FIRST (it bumps the store
  /// generation and clears the failure marker), and only then —
  /// after rechecking [mounted] + identity token — may `saveCover`
  /// run. Calling `saveCover` before the delete completes lets the
  /// delete's generation bump discard the recovery save as stale
  /// (real store returns `false`). The delete runs for every
  /// corrupt version (deduped per version by the caller); only the
  /// `saveCover` -> `resolveLocalFileEntry` round-trip is
  /// single-shot ([attemptRecovery], claimed by the caller before
  /// any await), so it can NEVER retry-loop: if the replacement
  /// also fails, the card stays on the placeholder. A resolved
  /// entry identical to the corrupt version/path is dropped (same
  /// bytes just deleted).
  void _recoverAfterCorruptCover({
    required int token,
    required String? sourceId,
    required String contentId,
    required int corruptVersion,
    required String corruptPath,
    required bool attemptRecovery,
  }) {
    final store = widget.coverStore;
    if (!widget.persistLocalCover || store == null || sourceId == null) {
      return;
    }
    bool isCurrent() =>
        mounted &&
        _identityToken == token &&
        widget.sourceId == sourceId &&
        widget.contentId == contentId;
    unawaited(() async {
      try {
        // Delete ONLY this exact version first (best effort) so a
        // valid replacement written at the same path meanwhile is
        // never removed, and await the generation bump before any
        // save is queued behind it.
        await store.deleteCoverIfVersionMatches(
          sourceId,
          contentId,
          corruptVersion,
        );
        if (!isCurrent() || !attemptRecovery) return;
        final url = (_resolvedCoverUrl?.isNotEmpty ?? false)
            ? _resolvedCoverUrl!
            : widget.coverUrl;
        if (url.isEmpty) return;
        final saved = await store.saveCover(
          sourceId: sourceId,
          contentId: contentId,
          coverUrl: url,
        );
        if (!saved || !isCurrent()) return;
        final refreshed = await store.resolveLocalFileEntry(
          sourceId,
          contentId,
        );
        if (!isCurrent() || refreshed == null) return;
        if (refreshed.version == corruptVersion &&
            refreshed.file.path == corruptPath) {
          return;
        }
        setState(() => _setLocalCover(refreshed.file.path, refreshed.version));
      } catch (_) {}
    }());
  }

  /// Bounded single-shot recovery for a refreshed Hitomi URL:
  /// Server-side artwork URL changed after this card already
  /// resolved/backfilled with the stale URL, so the validated
  /// store path runs once with the new URL. Any displayed local
  /// file is deleted first (version-matched only), because
  /// `saveCover` would otherwise early-return on the stale file.
  /// Guarded by [mounted], the identity token, and
  /// [_hitomiRecoveryAttempted] so it can never loop.
  void _recoverHitomiRefreshedCover({
    required int token,
    required String contentId,
    required String url,
  }) {
    if (_hitomiRecoveryAttempted) return;
    _hitomiRecoveryAttempted = true;
    final store = widget.coverStore;
    final sourceId = widget.sourceId;
    if (!widget.persistLocalCover ||
        store == null ||
        sourceId == null ||
        sourceId.isEmpty ||
        url.isEmpty) {
      return;
    }
    bool isCurrent() =>
        mounted &&
        _identityToken == token &&
        widget.sourceId == sourceId &&
        widget.contentId == contentId;
    unawaited(() async {
      try {
        final stalePath = _localCoverPath;
        final staleVersion = _localCoverVersion;
        if (stalePath != null && staleVersion != null) {
          // Displayed stale file: version-matched delete (awaited)
          // bumps the generation + clears failure state, and stops
          // saveCover early-returning on the stale file.
          await store.deleteCoverIfVersionMatches(
            sourceId,
            contentId,
            staleVersion,
          );
          if (!isCurrent()) return;
          if (_localCoverPath == stalePath &&
              _localCoverVersion == staleVersion) {
            setState(() => _setLocalCover(null, null));
          }
        } else {
          // No local file: coordination with any prior save is
          // load-bearing. An unconditional deleteCover (awaited)
          // synchronously bumps the generation — an old-URL save
          // still in flight becomes stale and discards itself
          // instead of being JOINED by our saveCover (which would
          // fetch the stale URL), and a prior failed save's
          // failure marker is cleared so the refreshed-URL save
          // is not rejected outright.
          await store.deleteCover(sourceId, contentId);
          if (!isCurrent()) return;
        }
        final saved = await store.saveCover(
          sourceId: sourceId,
          contentId: contentId,
          coverUrl: url,
        );
        if (!saved || !isCurrent()) return;
        final refreshed = await store.resolveLocalFileEntry(
          sourceId,
          contentId,
        );
        if (!isCurrent() || refreshed == null) return;
        if (refreshed.version == staleVersion &&
            refreshed.file.path == stalePath &&
            stalePath != null) {
          return;
        }
        setState(() => _setLocalCover(refreshed.file.path, refreshed.version));
      } catch (_) {}
    }());
  }

  /// Starts the single-flight network byte load for [key] if not
  /// already resolved/in-flight/failed. Completion is dropped when
  /// the card identity or key changed meanwhile (stale guard).
  void _kickNetworkBytesLoad(String key, String url) {
    if (_networkBytesKey == key &&
        (_networkBytes != null ||
            _networkLoadInFlight != null ||
            _networkLoadFailed)) {
      return;
    }
    _networkBytesKey = key;
    _networkBytes = null;
    _networkLoadFailed = false;
    final store = widget.coverStore;
    if (store == null) {
      _networkLoadFailed = true;
      return;
    }
    final token = _identityToken;
    _networkLoadInFlight = () async {
      try {
        final bytes = await store.fetchCoverBytes(
          sourceId: widget.sourceId ?? '',
          coverUrl: url,
        );
        if (!mounted || _identityToken != token || _networkBytesKey != key) {
          return;
        }
        setState(() {
          _networkBytes = bytes;
          _networkLoadFailed = bytes == null;
          _networkLoadInFlight = null;
        });
      } catch (_) {
        if (!mounted || _identityToken != token || _networkBytesKey != key) {
          return;
        }
        setState(() {
          _networkLoadFailed = true;
          _networkLoadInFlight = null;
        });
      }
    }();
  }

  Future<void> _refreshHitomiCoverIfNeeded() async {
    if (widget.sourceId != 'hitomi') return;
    final token = _identityToken;
    final contentId = widget.contentId;

    final cachedUrl = _resolvedHitomiCoverCache[widget.contentId];
    if (cachedUrl != null && cachedUrl.isNotEmpty) {
      if (mounted) {
        setState(() {
          _resolvedCoverUrl = cachedUrl;
        });
      }
      return;
    }

    final inFlight = _hitomiCoverInFlight.putIfAbsent(
      widget.contentId,
      () => _resolveLatestHitomiCover(),
    );
    final latestCoverUrl = await inFlight;
    final removedFuture = _hitomiCoverInFlight.remove(widget.contentId);
    if (removedFuture != null && !identical(removedFuture, inFlight)) {
      _hitomiCoverInFlight[widget.contentId] = removedFuture;
    }

    if (latestCoverUrl == null ||
        latestCoverUrl.isEmpty ||
        !mounted ||
        _identityToken != token ||
        widget.contentId != contentId) {
      return;
    }

    final previousCoverUrl = (_resolvedCoverUrl?.isNotEmpty ?? false)
        ? _resolvedCoverUrl!
        : widget.coverUrl;
    setState(() {
      _resolvedCoverUrl = latestCoverUrl;
    });
    // Refreshed URL differs from what this card resolved/backfilled
    // with: one bounded store-only recovery with the new URL
    // (single-shot per identity, see _recoverHitomiRefreshedCover).
    if (latestCoverUrl != previousCoverUrl) {
      _recoverHitomiRefreshedCover(
        token: token,
        contentId: contentId,
        url: latestCoverUrl,
      );
    }
  }

  Future<String?> _resolveLatestHitomiCover() async {
    final source = widget.registry?.getSource('hitomi');
    if (source == null) return null;

    try {
      final latest = await source.getDetail(widget.contentId);
      final latestCoverUrl = latest.coverUrl.trim();
      if (latestCoverUrl.isEmpty) return null;
      _resolvedHitomiCoverCache[widget.contentId] = latestCoverUrl;
      return latestCoverUrl;
    } catch (_) {
      // Keep the persisted URL as fallback when refresh fails.
      return null;
    }
  }

  Widget _maybeBlur(Widget child) {
    if (!widget.blurThumbnails) return child;
    return ImageFiltered(
      imageFilter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayUrl = (_resolvedCoverUrl?.isNotEmpty ?? false)
        ? _resolvedCoverUrl!
        : widget.coverUrl;

    // Placeholder shown while bytes load / after failure (and for an
    // empty coverUrl): a lone icon can never overflow the smallest
    // stage (Online leading 64x84) and never kicks a second load.
    final Widget networkPlaceholder = Center(
      child: Icon(
        Icons.broken_image_outlined,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );

    // Item #229 render order: durable local file -> network cover.
    // One FileImage (local) or one byte load (network) feeds both
    // ResizeImage sizes (zero double-download).
    final localPath = _localCoverPath;
    final coverVersion = _localCoverVersion;
    final identityToken = _identityToken;
    final coverIdentity =
        '${FavoriteCoverStore.coverKey(widget.sourceId ?? '', widget.contentId)}:$coverVersion';
    final Widget ambientLayer;
    final Widget foregroundLayer;
    if (localPath != null) {
      final fileProvider = FileImage(File(localPath));
      ambientLayer = Image(
        // Versioned ambient identity: never reuse a stale ambient
        // frame across version/identity changes.
        key: ValueKey<String>('ambient:$coverIdentity'),
        image: _ambientResize(fileProvider),
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        // No gapless reuse: a replacement must not keep showing the
        // previous version's frame.
        gaplessPlayback: false,
        errorBuilder: (_, _, _) {
          _handleCorruptLocalCover(
            token: identityToken,
            sourceId: widget.sourceId,
            contentId: widget.contentId,
            coverVersion: coverVersion,
            path: localPath,
          );
          return const SizedBox.shrink();
        },
      );
      foregroundLayer = Image(
        // Versioned identity: a same-path replacement (new version)
        // must never reuse this Image's provider/error state.
        key: ValueKey<String>(coverIdentity),
        image: _foregroundResize(fileProvider),
        fit: widget.foregroundFit,
        gaplessPlayback: false,
        errorBuilder: (context, error, stackTrace) {
          _handleCorruptLocalCover(
            token: identityToken,
            sourceId: widget.sourceId,
            contentId: widget.contentId,
            coverVersion: coverVersion,
            path: localPath,
          );
          return networkPlaceholder;
        },
      );
    } else if (displayUrl.isEmpty || widget.persistLocalCover) {
      // Offline favorites: the local store flow above is the single
      // fetch/persistence path (resolve -> saveCover -> resolve).
      // Until the validated local file lands (or if the save failed)
      // show the placeholder — never a second ad-hoc network fetch.
      ambientLayer = const SizedBox.shrink();
      foregroundLayer = networkPlaceholder;
    } else {
      // Online tab: one read-only validated fetch via the store,
      // shared by both layers as MemoryImage. Nothing is persisted.
      final networkKey = '${widget.sourceId ?? ''}|$displayUrl';
      _kickNetworkBytesLoad(networkKey, displayUrl);
      final bytes = (_networkBytesKey == networkKey) ? _networkBytes : null;
      if (bytes != null) {
        final memoryProvider = MemoryImage(bytes);
        ambientLayer = Image(
          key: ValueKey<String>('ambient:$networkKey'),
          image: _ambientResize(memoryProvider),
          fit: BoxFit.cover,
          filterQuality: FilterQuality.low,
          gaplessPlayback: false,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        );
        foregroundLayer = Image(
          key: ValueKey<String>('network:$networkKey'),
          image: _foregroundResize(memoryProvider),
          fit: widget.foregroundFit,
          gaplessPlayback: false,
          errorBuilder: (_, _, _) => networkPlaceholder,
        );
      } else {
        // Pending or failed: placeholder only, no second load.
        ambientLayer = const SizedBox.shrink();
        foregroundLayer = networkPlaceholder;
      }
    }

    final ambient = _maybeBlur(ambientLayer);
    final foreground = _maybeBlur(foregroundLayer);
    return widget.builder?.call(context, ambient, foreground) ?? foreground;
  }
}
