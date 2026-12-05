// Verification-only native Detail route for OpenSpec `native-source-engine`
// task 2.2 (Dart half).
//
// Pure-Dart seam: the app implements [NativeDetailExecutor] on top of the
// `kuron_native/source_engine` channel and injects it (with a
// [NativeDetailRoutePolicy]) into [GenericHttpSource]. kuron_generic never
// touches MethodChannels, so this file stays dependency-free.
//
// Wire agreement (see `openspec/changes/native-source-engine/design.md`):
// * `detail` params `{contentId, language?, scanGroup?}` return
//   `{id, sourceId, title, coverUrl?, description?, status?,
//     classifications?[{kind, label, sourceKey?, target?}], chapters?[...]}`.
//   The engine reports `parseFailure` when title and chapters are both
//   missing, so a well-formed reply always carries displayable identity.
//   Chapter rows are `{id, title, url, date?, language?, scanGroup?,
//   volume?}` in document order.
// * Standalone `chapters` lane pagination is deferred (coordinator scope
//   cut): this file carries no chapters executor or policy.

library;

import 'package:kuron_core/kuron_core.dart';

import '../adapters/generic_adapter.dart';
import '../mappers/generic_content_mapper.dart';

/// Default-off verification routing for the enrolled native Detail
/// operation.
///
/// The master [verificationEnabled] switch is false unless the app
/// explicitly enables it for an internal verification session. Production
/// routing stays on the Dart adapters until the integrated cutover.
/// [enrolledDetailKeys] holds `<sourceId>@<configRevision>:detail` entries.
class NativeDetailRoutePolicy {
  const NativeDetailRoutePolicy({
    this.verificationEnabled = false,
    this.enrolledDetailKeys = const <String>{},
    this.enrolledChaptersKeys = const <String>{},
  });

  final bool verificationEnabled;
  final Set<String> enrolledDetailKeys;
  final Set<String> enrolledChaptersKeys;

  bool isDetailEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledDetailKeys.contains('$sourceId@$configRevision:detail');

  bool isChaptersEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledChaptersKeys.contains('$sourceId@$configRevision:chapters');
}

/// Paginated native Chapters lane result.
class NativeChaptersResult {
  const NativeChaptersResult({
    required this.chapters,
    this.hasNext = false,
    this.nextToken,
    this.currentPage = 1,
    this.totalPages,
    this.totalItems,
  });

  final List<Chapter> chapters;
  final bool hasNext;
  final String? nextToken;
  final int currentPage;
  final int? totalPages;
  final int? totalItems;
}

/// App-implemented native detail fetch (backed by the source-engine
/// channel).
///
/// Returns normalized application data. Throws on engine errors: callers
/// must not fall back to the Dart adapter after dispatch.
abstract class NativeDetailExecutor {
  Future<AdapterDetailResult> fetchDetail({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required String contentId,
    String? language,
    String? scanGroup,
    OnCancelRegister? onCancel,
  });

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
  });
}

/// Strict decoder from engine Detail `data` to application models.
///
/// Expects the Kotlin wire shape documented above. Throws [FormatException]
/// on missing identity, foreign source identity, or malformed taxonomy
/// rows. Chapter rows reuse [GenericContentMapper.toChapter] so
/// date/language/scan-group parsing matches the Dart adapter baseline by
/// construction.
class NativeDetailResultMapper {
  const NativeDetailResultMapper._();

  static AdapterDetailResult detailFromEngineData({
    required Map<String, Object?> data,
    required String sourceId,
    required String contentId,
  }) {
    final replySourceId = data['sourceId'];
    if (replySourceId != null &&
        (replySourceId is! String || replySourceId != sourceId)) {
      throw FormatException(
        'native detail carries foreign source identity: $data',
      );
    }
    final rawId = data['id'];
    final id = rawId is String && rawId.isNotEmpty ? rawId : contentId;
    final title = data['title'];
    if (title is! String || title.isEmpty) {
      throw FormatException('native detail misses title: $data');
    }
    final classifications = _parseClassifications(data['classifications']);
    final chaptersRaw = data['chapters'];
    final chapters = chaptersRaw == null
        ? null
        : _parseChapters(chaptersRaw, sourceId);
    final rawPageCount = data['pageCount'];
    final resolvedPageCount = rawPageCount is int && rawPageCount > 0
        ? rawPageCount
        : (chapters?.length ?? 0);
    final rawUploadDate = _nullableString(data['uploadDate']);
    final resolvedUploadDate =
        (rawUploadDate != null ? DateTime.tryParse(rawUploadDate) : null) ??
        DateTime.fromMillisecondsSinceEpoch(0);
    final base = Content(
      id: id,
      sourceId: sourceId,
      title: title,
      coverUrl: data['coverUrl'] is String ? data['coverUrl'] as String : '',
      tags: classifications,
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: '',
      pageCount: resolvedPageCount,
      imageUrls: const [],
      uploadDate: resolvedUploadDate,
      totalChapters: chapters?.length,
      subTitle: _nullableString(data['description']),
      status: _statusFromString(data['status']),
      chapters: chapters,
      preserveAbsentMetadata: true,
    );
    return AdapterDetailResult(
      content: _applyTaxonomy(base, classifications),
      imageUrls: const [],
    );
  }

  static NativeChaptersResult chaptersFromEngineData({
    required Map<String, Object?> data,
    required String sourceId,
  }) {
    final chapters = _parseChapters(data['chapters'], sourceId);
    final rawPagination = data['pagination'];
    if (rawPagination is! Map) {
      return NativeChaptersResult(chapters: chapters);
    }
    final pagination = _stringKeyed(rawPagination, 'chapters.pagination');
    final hasNext = pagination['hasNext'] == true;
    final nextToken = _nullableString(pagination['nextToken']);
    final currentPage = pagination['currentPage'] is int
        ? pagination['currentPage']! as int
        : 1;
    final totalPages = pagination['totalPages'] is int
        ? pagination['totalPages']! as int
        : null;
    final totalItems = pagination['totalItems'] is int
        ? pagination['totalItems']! as int
        : null;
    return NativeChaptersResult(
      chapters: chapters,
      hasNext: hasNext,
      nextToken: nextToken,
      currentPage: currentPage,
      totalPages: totalPages,
      totalItems: totalItems,
    );
  }

  static List<Chapter> _parseChapters(Object? raw, String sourceId) {
    if (raw is! List) {
      throw FormatException('native chapters is not a list: $raw');
    }
    final out = <Chapter>[];
    for (final entryRaw in raw) {
      if (entryRaw is! Map) {
        throw FormatException('native chapter row is not a map: $entryRaw');
      }
      final entry = _stringKeyed(entryRaw, 'chapter');
      final id = entry['id'];
      final title = entry['title'];
      if (id is! String || id.isEmpty) {
        throw FormatException('native chapter row misses id: $entry');
      }
      if (title is! String || title.isEmpty) {
        throw FormatException('native chapter row misses title: $entry');
      }
      final fields = <String, dynamic>{
        'id': id,
        'title': title,
        'url': entry['url'] is String && (entry['url'] as String).isNotEmpty
            ? entry['url']
            : id,
        if (entry['date'] != null) 'date': entry['date'],
        if (entry['language'] != null) 'language': entry['language'],
        if (entry['scanGroup'] != null) 'scanGroup': entry['scanGroup'],
        if (entry['chapterNum'] != null) 'chapterNum': entry['chapterNum'],
        if (entry['volume'] != null) 'volume': entry['volume'],
        if (entry['externalUrl'] != null) 'externalUrl': entry['externalUrl'],
        if (entry['pages'] != null) 'pages': entry['pages'],
        if (entry['isUnavailable'] != null)
          'isUnavailable': entry['isUnavailable'],
      };
      final chapter = GenericContentMapper.toChapter(fields);
      if (chapter.id.isEmpty) {
        throw FormatException('native chapter row maps to empty id: $entry');
      }
      out.add(chapter);
    }
    // No dedup, no reorder: the engine emits document order and duplicate
    // URLs at distinct positions are distinct chapters (spec: Structured
    // chapters and collection segments).
    return out;
  }

  /// Mirrors `NativeHomeResultMapper` taxonomy semantics: kind/label are
  /// required, `sourceKey` is preserved verbatim when present (UUIDs keep
  /// case and punctuation), and `target` carries the native filter kind and
  /// opaque value for tap navigation. Same-label rows under different
  /// kinds stay distinct; order and duplicates are preserved.
  static List<Tag> _parseClassifications(Object? raw) {
    if (raw == null) return const <Tag>[];
    if (raw is! List) {
      throw FormatException('native detail classifications is not a list');
    }
    final out = <Tag>[];
    for (final entryRaw in raw) {
      if (entryRaw is! Map) {
        throw FormatException('native detail classification is not a map');
      }
      final entry = _stringKeyed(entryRaw, 'classification');
      final kind = entry['kind'];
      final label = entry['label'];
      if (kind is! String ||
          kind.isEmpty ||
          label is! String ||
          label.isEmpty) {
        throw FormatException('native detail classification misses kind/label');
      }
      final rawSourceKey = entry['sourceKey'];
      final sourceKey = rawSourceKey is String && rawSourceKey.isNotEmpty
          ? rawSourceKey
          : null;
      String? targetFilterKind;
      String? targetValue;
      final rawTarget = entry['target'];
      if (rawTarget != null) {
        if (rawTarget is! Map) {
          throw FormatException(
            'native detail classification target is not a map',
          );
        }
        final target = _stringKeyed(rawTarget, 'classification.target');
        final fk = target['filterKind'];
        final val = target['value'];
        if (fk is String && fk.isNotEmpty && val is String && val.isNotEmpty) {
          targetFilterKind = fk;
          targetValue = val;
        }
      }
      out.add(
        Tag(
          id: int.tryParse(sourceKey ?? '') ?? 0,
          name: label,
          type: kind,
          count: 0,
          slug: sourceKey,
          sourceKey: sourceKey,
          targetFilterKind: targetFilterKind,
          targetValue: targetValue,
        ),
      );
    }
    return out;
  }

  /// Same derivation as the Home taxonomy mapping: creator/language rows
  /// populate the typed display lists while [tags] keeps every row with its
  /// canonical kind. Absent rows stay absent (`preserveAbsentMetadata`).
  static Content _applyTaxonomy(Content base, List<Tag> tags) {
    final artists = <String>[];
    final characters = <String>[];
    final parodies = <String>[];
    final groups = <String>[];
    var language = '';
    for (final t in tags) {
      switch (t.type) {
        case TagType.artist:
          artists.add(t.name);
        case TagType.character:
          characters.add(t.name);
        case TagType.parody:
          parodies.add(t.name);
        case TagType.group:
          groups.add(t.name);
        case TagType.language:
          if (language.isEmpty) language = t.name;
      }
    }
    return base.copyWith(
      tags: tags,
      artists: artists,
      characters: characters,
      parodies: parodies,
      groups: groups,
      language: language,
      preserveAbsentMetadata: true,
    );
  }

  /// Mirrors `GenericContentMapper` status vocabulary so migrated Detail
  /// badges match the Dart baseline. Unknown or absent values stay unknown;
  /// nothing is invented.
  static ContentStatus _statusFromString(Object? raw) {
    final normalized = raw is String ? raw.toLowerCase().trim() : '';
    switch (normalized) {
      case 'ongoing':
        return ContentStatus.ongoing;
      case 'completed':
        return ContentStatus.completed;
      case 'licensed':
        return ContentStatus.licensed;
      case 'publishing_finished':
      case 'publishingfinished':
      case 'publishing-finished':
        return ContentStatus.publishingFinished;
      case 'cancelled':
      case 'canceled':
        return ContentStatus.cancelled;
      case 'hiatus':
      case 'on_hiatus':
      case 'on-hiatus':
        return ContentStatus.onHiatus;
      default:
        return ContentStatus.unknown;
    }
  }

  static String? _nullableString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Map<String, Object?> _stringKeyed(Map raw, String name) {
    final out = <String, Object?>{};
    for (final entry in raw.entries) {
      if (entry.key is! String) {
        throw FormatException('native detail $name has non-string key');
      }
      out[entry.key as String] = entry.value;
    }
    return out;
  }
}
