import 'dart:async';
import 'dart:io' show FileStat;
import 'dart:ui';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/services/image_cache_service.dart';
import 'progressive_image_widget.dart';

/// Builds a card body from one cover: a downscaled ambient backdrop
/// and the uncropped foreground layer, fed by a single provider.
typedef AmbientCoverStageBuilder = Widget Function(
  BuildContext context,
  Widget ambientLayer,
  Widget foregroundLayer,
);

ImageProvider _foregroundResize(ImageProvider provider) =>
    ResizeImage(provider, width: AmbientCoverStage.foregroundCacheWidth);

ImageProvider _ambientResize(ImageProvider provider) =>
    ResizeImage(provider, width: AmbientCoverStage.ambientCacheWidth);

/// Persistence-free shared cover stage (Item #232 / #228).
///
/// The caller injects [coverUrl] + [httpHeaders] (or a local file);
/// there is no store, semaphore, or disk write here. Width-only
/// resize preserves natural aspect (exact sizes would distort), and
/// blur exists only behind [blurThumbnails] — callers pass the
/// effective `blurThumbnails || isBlacklisted` flag — applied once
/// to the foreground layer, never to the ambient or per-card scroll.
class AmbientCoverStage extends StatefulWidget {
  const AmbientCoverStage({
    super.key,
    required this.coverUrl,
    this.httpHeaders,
    this.localFile,
    required this.blurThumbnails,
    this.foregroundFit = BoxFit.contain,
    this.placeholder,
    this.errorWidget,
    this.heroTag,
    this.builder,
  });

  final String coverUrl;
  final Map<String, String>? httpHeaders;
  final File? localFile;
  final bool blurThumbnails;
  final BoxFit foregroundFit;
  final Widget? placeholder;
  final Widget? errorWidget;
  final String? heroTag;
  final AmbientCoverStageBuilder? builder;

  static const int foregroundCacheWidth = 400;
  static const int ambientCacheWidth = 48;

  @override
  State<AmbientCoverStage> createState() => _AmbientCoverStageState();
}

class _AmbientCoverStageState extends State<AmbientCoverStage> {
  bool _foregroundReady = false;
  int _identityToken = 0;

  /// path:size:mtime signature of the local cover, so a same-path
  /// replacement (new bytes at the same path) evicts+rekeys instead
  /// of reusing the retained decode/frame.
  String? _localSig;

  /// Generation of the latest stat request: a slower earlier stat
  /// completing after a newer one must not overwrite the signature
  /// (or evict/rekey the newer cover).
  int _statGeneration = 0;

  /// Generation of the latest decryption request: stale completions from
  /// recycled or unmounted cards must never overwrite a newer cover.
  int _decryptGeneration = 0;
  bool _didResolveInitial = false;
  File? _decryptedFile;
  bool _isDecrypting = false;
  bool _decryptFailed = false;

  @override
  void initState() {
    super.initState();
    _refreshLocalSig();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didResolveInitial) {
      _didResolveInitial = true;
      unawaited(_startDecryptionIfNeeded());
    }
  }

  ImageCacheService? _resolveImageCacheService() {
    try {
      return context.read<ImageCacheService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  void _evictBothWidths(ImageProvider provider) {
    unawaited(
      _foregroundResize(provider)
          .evict(configuration: ImageConfiguration.empty),
    );
    unawaited(
      _ambientResize(provider).evict(configuration: ImageConfiguration.empty),
    );
  }

  Future<void> _startDecryptionIfNeeded() async {
    final generation = ++_decryptGeneration;
    _decryptedFile = null;
    _isDecrypting = false;
    _decryptFailed = false;

    if (widget.localFile != null) return;
    final url = widget.coverUrl;
    if (url.trim().isEmpty) return;

    final service = _resolveImageCacheService();
    if (service == null || !service.requiresDecryption(url)) return;

    final headers = widget.httpHeaders;
    _isDecrypting = true;
    File? file;
    try {
      file = await service.getOrProcessStaticImage(url, headers: headers);
    } catch (_) {
      file = null;
    }

    if (!mounted || generation != _decryptGeneration) return;
    if (widget.localFile != null ||
        widget.coverUrl != url ||
        !mapEquals(widget.httpHeaders, headers)) {
      return;
    }

    setState(() {
      _isDecrypting = false;
      _decryptedFile = file;
      _decryptFailed = file == null;
      _identityToken++;
      _foregroundReady = false;
    });
  }

  Future<void> _refreshLocalSig() async {
    final file = widget.localFile;
    if (file == null) return;
    final generation = ++_statGeneration;
    FileStat stat;
    try {
      stat = await file.stat();
    } catch (_) {
      return;
    }
    if (!mounted || generation != _statGeneration) return;
    if (widget.localFile?.path != file.path) return;
    final sig =
        '${file.path}:${stat.size}:${stat.modified.microsecondsSinceEpoch}';
    final previous = _localSig;
    _localSig = sig;
    if (previous == null || previous == sig) return;
    _evictBothWidths(FileImage(file));
    setState(() {
      _identityToken++;
      _foregroundReady = false;
    });
  }

  String get _identity => widget.localFile?.path ?? widget.coverUrl;

  ImageProvider _providerFor(String identity, File? localFile, String url) {
    if (localFile != null) return FileImage(localFile);
    return ExtendedNetworkImageProvider(
      url,
      headers: widget.httpHeaders,
      cache: true,
      // Suppress the provider's URL-bearing print() on load failure;
      // the Image errorBuilder surfaces the sanitized fallback.
      printError: false,
      cacheKey: ProgressiveImageWidget.buildSafeDiskCacheKey(
        url,
        headers: widget.httpHeaders,
      ),
      cacheMaxAge: const Duration(days: 14),
    );
  }

  @override
  void didUpdateWidget(covariant AmbientCoverStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldIdentity = oldWidget.localFile?.path ?? oldWidget.coverUrl;
    if (widget.localFile != null) _refreshLocalSig();
    if (oldIdentity != _identity ||
        !mapEquals(oldWidget.httpHeaders, widget.httpHeaders)) {
      final previousDecrypted = _decryptedFile;
      final oldWasEncrypted =
          _isDecrypting || _decryptFailed || previousDecrypted != null;
      _identityToken++;
      _foregroundReady = false;
      _localSig = null;
      // Evict both widths of the previous identity so a recycled
      // card never flashes the prior cover or reuses its error.
      if (oldWidget.localFile != null) {
        _evictBothWidths(FileImage(oldWidget.localFile!));
      } else if (previousDecrypted != null) {
        _evictBothWidths(FileImage(previousDecrypted));
      } else if (oldWidget.coverUrl.isNotEmpty && !oldWasEncrypted) {
        _evictBothWidths(
          ExtendedNetworkImageProvider(
            oldWidget.coverUrl,
            headers: oldWidget.httpHeaders,
            cache: true,
            cacheKey: ProgressiveImageWidget.buildSafeDiskCacheKey(
              oldWidget.coverUrl,
              headers: oldWidget.httpHeaders,
            ),
            cacheMaxAge: const Duration(days: 14),
          ),
        );
      }
      unawaited(_startDecryptionIfNeeded());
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
    final cs = Theme.of(context).colorScheme;
    final identity = _identity;
    final hasSource =
        widget.localFile != null || widget.coverUrl.trim().isNotEmpty;

    final Widget fallback =
        widget.errorWidget ??
        widget.placeholder ??
        Center(
          child: Icon(Icons.broken_image_outlined, color: cs.onSurfaceVariant),
        );

    if (!hasSource) {
      final foreground = _maybeBlur(widget.placeholder ?? fallback);
      return widget.builder?.call(
            context,
            const SizedBox.shrink(),
            foreground,
          ) ??
          foreground;
    }

    if (_isDecrypting) {
      final foreground = _maybeBlur(
        widget.placeholder ?? const SizedBox.shrink(),
      );
      return widget.builder?.call(
            context,
            const SizedBox.shrink(),
            foreground,
          ) ??
          foreground;
    }

    if (_decryptFailed) {
      final foreground = _maybeBlur(fallback);
      return widget.builder?.call(
            context,
            const SizedBox.shrink(),
            foreground,
          ) ??
          foreground;
    }

    final effectiveLocalFile = widget.localFile ?? _decryptedFile;
    final provider = _providerFor(
      identity,
      effectiveLocalFile,
      widget.coverUrl,
    );
    final token = _identityToken;

    final ambientLayer = Image(
      key: ValueKey<String>('ambient:$identity:$token'),
      image: _ambientResize(provider),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      gaplessPlayback: false,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );

    Widget foregroundLayer = Image(
      key: ValueKey<String>('$identity:$token'),
      image: _foregroundResize(provider),
      fit: widget.foregroundFit,
      gaplessPlayback: false,
      frameBuilder: (context, child, frame, _) {
        if (frame != null && !_foregroundReady) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _identityToken == token) {
              setState(() => _foregroundReady = true);
            }
          });
        }
        return child;
      },
      errorBuilder: (_, _, _) => fallback,
    );

    if (widget.heroTag != null && _foregroundReady) {
      foregroundLayer = Hero(tag: widget.heroTag!, child: foregroundLayer);
    }

    final foreground = _maybeBlur(foregroundLayer);
    return widget.builder?.call(context, ambientLayer, foreground) ??
        foreground;
  }
}
