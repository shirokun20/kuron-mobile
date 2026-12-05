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

  final bool verificationEnabled;
  final Set<String> enrolledReaderKeys;

  bool isReaderEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledReaderKeys.contains('$sourceId@$configRevision:reader');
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
    final rawChapterId = data['chapterId'];
    final effectiveChapterId = rawChapterId is String && rawChapterId.isNotEmpty
        ? rawChapterId
        : chapterId;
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
    final prevChapterId = _nonEmptyString(data['prevChapterId']);
    final nextChapterId = _nonEmptyString(data['nextChapterId']);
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

    final chapterData = ChapterData(
      images: readyImages,
      prevChapterId: prevChapterId,
      nextChapterId: nextChapterId,
      prevChapterTitle: prevChapterTitle,
      nextChapterTitle: nextChapterTitle,
    );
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
    );
    return NativeReaderResult(
      chapterData: chapterData,
      resolvedPages: resolvedPages,
    );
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
