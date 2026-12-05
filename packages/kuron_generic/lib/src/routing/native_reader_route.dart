// Verification-only native Reader route for OpenSpec `native-source-engine`
// task 2.3 (Dart half).
//
// Pure-Dart seam: the app implements [NativeReaderExecutor] on top of the
// `kuron_native/source_engine` channel and injects it (with a
// [NativeReaderRoutePolicy]) into [GenericHttpSource]. kuron_generic never
// touches MethodChannels, so this file stays dependency-free.
library;

import 'package:kuron_core/kuron_core.dart';

/// Default-off verification routing for the enrolled native Reader operation.
///
/// [enrolledReaderKeys] holds `<sourceId>@<configRevision>:reader` entries.
class NativeReaderRoutePolicy {
  const NativeReaderRoutePolicy({
    this.verificationEnabled = false,
    this.enrolledReaderKeys = const <String>{},
  });

  static final RegExp _ehentaiPartIdPattern = RegExp(
    r'^__ehpart__:\d+:[A-Za-z0-9_-]+:\d+$',
  );
  static final RegExp _ehentaiChunkIdPattern = RegExp(
    r'^__ehchunk__:\d+:[A-Za-z0-9_-]+:\d+$',
  );

  static bool isEhentaiPartId(String chapterId) =>
      _ehentaiPartIdPattern.hasMatch(chapterId);

  static bool isEhentaiChunkId(String chapterId) =>
      _ehentaiChunkIdPattern.hasMatch(chapterId);

  /// Translates internal whole-gallery `__ehchunk__` IDs to the canonical
  /// `__ehpart__` wire ID understood by the native Kotlin `SourceEngine`.
  static String toNativeEhentaiChapterId(String sourceId, String chapterId) {
    if (sourceId == 'ehentai' && isEhentaiChunkId(chapterId)) {
      return chapterId.replaceFirst('__ehchunk__:', '__ehpart__:');
    }
    return chapterId;
  }

  final bool verificationEnabled;
  final Set<String> enrolledReaderKeys;

  bool isReaderEnrolled(
    String sourceId,
    String configRevision, {
    String? chapterId,
  }) {
    if (!verificationEnabled ||
        !enrolledReaderKeys.contains('$sourceId@$configRevision:reader')) {
      return false;
    }
    if (sourceId == 'ehentai' && chapterId != null) {
      return isEhentaiPartId(chapterId) || isEhentaiChunkId(chapterId);
    }
    return true;
  }
}

/// Decoded native Reader result carrying both legacy [ChapterData] and
/// canonical [ResolvedChapterPages] (preserving order, repeated valid URLs,
/// request context, chapter ID, prev/next links, and incomplete page state).
class NativeReaderResult {
  const NativeReaderResult({
    required this.chapterData,
    required this.resolvedPages,
    this.isUnavailableOrExternal = false,
  });

  final ChapterData chapterData;
  final ResolvedChapterPages resolvedPages;
  final bool isUnavailableOrExternal;
}

/// App-implemented native reader fetch (backed by the source-engine channel).
///
/// Throws on engine errors: callers must not fall back to the Dart adapter
/// after dispatch.
abstract class NativeReaderExecutor {
  Future<NativeReaderResult> fetchReader({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String chapterId,
    Map<String, Object?>? sessionContext,
    Future<void> Function()? onAuthRequired,
    OnCancelRegister? onCancel,
  });
}

/// Strict decoder from engine Reader `data` to [NativeReaderResult].
class NativeReaderResultMapper {
  const NativeReaderResultMapper._();

  static NativeReaderResult fromEngineData({
    required Map<String, Object?> data,
    required String sourceId,
    required String chapterId,
  }) {
    final isEhentaiChunkMode =
        sourceId == 'ehentai' &&
        NativeReaderRoutePolicy.isEhentaiChunkId(chapterId);
    final rawChapterId = data['chapterId'];
    final effectiveChapterId = isEhentaiChunkMode
        ? chapterId
        : (rawChapterId is String && rawChapterId.isNotEmpty
              ? rawChapterId
              : chapterId);
    final referer = _nonEmptyString(data['referer']);
    final globalHeaders = _parseStringMap(data['globalHeaders']);
    final isExternalOrEmpty =
        data['isExternal'] == true || data['emptyPayload'] == true;

    final rawPages = data['pages'];
    if (isExternalOrEmpty && (rawPages is! List || rawPages.isEmpty)) {
      return NativeReaderResult(
        chapterData: const ChapterData(images: <String>[]),
        resolvedPages: ResolvedChapterPages(
          sourceId: sourceId,
          contentId: effectiveChapterId,
          chapterId: effectiveChapterId,
          globalHeaders: globalHeaders,
          referer: referer,
          pages: const <ResolvedPageRequest>[],
        ),
        isUnavailableOrExternal: true,
      );
    }
    if (rawPages is! List || rawPages.isEmpty) {
      throw const FormatException('native reader reply has no pages');
    }
    final prevChapterId = _normalizeChunkNavId(
      _nonEmptyString(data['prevChapterId']),
      preserveChunkMode: isEhentaiChunkMode,
    );
    final nextChapterId = _normalizeChunkNavId(
      _nonEmptyString(data['nextChapterId']),
      preserveChunkMode: isEhentaiChunkMode,
    );
    final prevChapterTitle = _nonEmptyString(data['prevChapterTitle']);
    final nextChapterTitle = _nonEmptyString(data['nextChapterTitle']);

    final resolvedRequests = <ResolvedPageRequest>[];
    final readyImages = <String>[];

    for (var i = 0; i < rawPages.length; i++) {
      final raw = rawPages[i];
      if (raw is! Map) {
        throw FormatException('native reader page[$i] is not a map');
      }
      final pageNumberRaw = raw['pageNumber'];
      final pageNumber = pageNumberRaw is int ? pageNumberRaw : i + 1;
      final url = _nonEmptyString(raw['url']);
      final rawKind = _nonEmptyString(raw['kind']);
      final perPageHeaders = _parseStringMap(raw['perPageHeaders']);
      final pageReferer = _nonEmptyString(raw['referer']);
      final isReady = url != null && rawKind != 'unresolved';

      if (isReady) {
        readyImages.add(url);
      }
      resolvedRequests.add(
        ResolvedPageRequest(
          pageNumber: pageNumber,
          kind: PageRequestKind.directImage,
          finalImageUrl: isReady ? url : null,
          perPageHeaders: perPageHeaders,
          referer: pageReferer,
        ),
      );
    }

    // Explicit engine download gate. Absent or non-bool values preserve the
    // legacy derived behavior; `false` blocks download even when every
    // emitted page carries a direct URL, while `true` can never override
    // unresolved pages (enforced by ResolvedChapterPages.isDownloadReady).
    final wireDownloadReady = data['downloadReady'];
    final resolvedPages = ResolvedChapterPages(
      sourceId: sourceId,
      contentId: effectiveChapterId,
      chapterId: effectiveChapterId,
      globalHeaders: globalHeaders,
      referer: referer,
      pages: resolvedRequests,
      prevChapterId: prevChapterId,
      nextChapterId: nextChapterId,
      prevChapterTitle: prevChapterTitle,
      nextChapterTitle: nextChapterTitle,
      downloadReadyOverride: wireDownloadReady is bool
          ? wireDownloadReady
          : null,
    );
    return NativeReaderResult(
      chapterData: ChapterData(
        images: readyImages,
        resolvedPages: resolvedPages,
        prevChapterId: prevChapterId,
        nextChapterId: nextChapterId,
        prevChapterTitle: prevChapterTitle,
        nextChapterTitle: nextChapterTitle,
      ),
      resolvedPages: resolvedPages,
    );
  }

  static String? _normalizeChunkNavId(
    String? value, {
    required bool preserveChunkMode,
  }) {
    if (value == null) return null;
    if (preserveChunkMode && value.startsWith('__ehpart__:')) {
      return value.replaceFirst('__ehpart__:', '__ehchunk__:');
    }
    return value;
  }

  static String? _nonEmptyString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Map<String, String> _parseStringMap(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim() ?? '';
      final val = entry.value?.toString();
      if (key.isNotEmpty && val != null) {
        out[key] = val;
      }
    }
    return out;
  }
}
