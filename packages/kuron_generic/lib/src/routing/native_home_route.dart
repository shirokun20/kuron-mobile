// Verification-only native Home route for OpenSpec `native-source-engine`
// task 1.4 (Dart half).
//
// Pure-Dart seam: the app implements [NativeHomeExecutor] on top of the
// `kuron_native/source_engine` channel and injects it (with a
// [NativeHomeRoutePolicy]) into [GenericHttpSource]. kuron_generic never
// touches MethodChannels, so this file stays dependency-free.
library;

import 'package:kuron_core/kuron_core.dart';

import '../adapters/generic_adapter.dart';
import '../mappers/generic_content_mapper.dart';

/// Default-off verification routing for enrolled native Home operations.
///
/// The master [verificationEnabled] switch is false unless the app
/// explicitly enables it for an internal verification session. Production
/// routing stays on the Dart adapters until the integrated cutover.
/// [enrolledHomeKeys] holds `<sourceId>@<configRevision>:home` entries.
class NativeHomeRoutePolicy {
  const NativeHomeRoutePolicy({
    this.verificationEnabled = false,
    this.enrolledHomeKeys = const <String>{},
    this.enrolledSearchKeys = const <String>{},
    this.enrolledTagFeedKeys = const <String>{},
    this.enrolledSearchFormKeys = const <String>{},
  });

  final bool verificationEnabled;
  final Set<String> enrolledHomeKeys;
  final Set<String> enrolledSearchKeys;
  final Set<String> enrolledTagFeedKeys;
  final Set<String> enrolledSearchFormKeys;

  bool isHomeEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledHomeKeys.contains('$sourceId@$configRevision:home');

  bool isSearchEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledSearchKeys.contains('$sourceId@$configRevision:search');

  bool isTagFeedEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledTagFeedKeys.contains('$sourceId@$configRevision:tagFeed');

  bool isSearchFormEnrolled(String sourceId, String configRevision) =>
      verificationEnabled &&
      enrolledSearchFormKeys.contains('$sourceId@$configRevision:searchForm');
}

/// App-implemented native search / tagFeed / searchForm executor.
abstract class NativeSearchExecutor {
  Future<AdapterSearchResult> fetchSearch({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required SearchFilter filter,
    OnCancelRegister? onCancel,
  });

  Future<AdapterSearchResult> fetchTagFeed({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Tag tag,
    required int page,
    OnCancelRegister? onCancel,
  });

  Future<Map<String, Object?>> fetchSearchForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    OnCancelRegister? onCancel,
  });

  Future<Map<String, Object?>> submitForm({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required Map<String, Object?> values,
    int page = 1,
    OnCancelRegister? onCancel,
  });
}

/// App-implemented native Home fetch (backed by the source-engine channel).
///
/// Returns the normalized list result for a numeric [page]. Throws on
/// engine errors: callers must not fall back to the Dart adapter after
/// dispatch.
abstract class NativeHomeExecutor {
  Future<AdapterSearchResult> fetchHome({
    required String sourceId,
    required String configRevision,
    required Map<String, dynamic> config,
    required int page,
    OnCancelRegister? onCancel,
  });
}

/// Strict decoder from engine Home `data` to [AdapterSearchResult].
///
/// Expects `items` of `{id, title, coverUrl?, sourceId?}` plus
/// `pagination: {hasNext, nextToken?, currentPage?, totalPages?,
/// totalItems?}`. Throws [FormatException] on missing identity, foreign
/// source identity, or missing paging state. `nextToken` is tolerated and
/// ignored: this layer pages numerically.
class NativeHomeResultMapper {
  const NativeHomeResultMapper._();

  static AdapterSearchResult fromEngineData({
    required Map<String, Object?> data,
    required String sourceId,
    required int page,
  }) {
    final itemsRaw = data['items'];
    if (itemsRaw is! List) {
      throw FormatException('native home data misses items list: $data');
    }
    final paginationRaw = data['pagination'];
    if (paginationRaw is! Map) {
      throw const FormatException('native home data misses pagination');
    }
    final pagination = _stringKeyed(paginationRaw, 'pagination');
    final hasNext = pagination['hasNext'];
    if (hasNext is! bool) {
      throw FormatException(
        'native home pagination misses hasNext bool: $pagination',
      );
    }
    final items = <Content>[];
    for (final itemRaw in itemsRaw) {
      if (itemRaw is! Map) {
        throw FormatException('native home item is not a map: $itemRaw');
      }
      final item = _stringKeyed(itemRaw, 'item');
      final id = item['id'];
      if (id is! String || id.isEmpty) {
        throw FormatException('native home item misses id: $item');
      }
      final title = item['title'];
      if (title is! String || title.isEmpty) {
        throw FormatException('native home item misses title: $item');
      }
      final itemSourceId = item['sourceId'];
      if (itemSourceId != null &&
          (itemSourceId is! String || itemSourceId != sourceId)) {
        throw FormatException(
          'native home item carries foreign source identity: $item',
        );
      }
      final classifications = _parseClassifications(item['classifications']);
      final base = GenericContentMapper.toListItem(<String, dynamic>{
        'id': id,
        'title': title,
        if (item['coverUrl'] is String) 'coverUrl': item['coverUrl'],
      }, sourceId: sourceId);
      items.add(_applyClassifications(base, classifications));
    }
    return AdapterSearchResult(
      items: items,
      hasNextPage: hasNext,
      totalPages: _asInt(pagination['totalPages']),
      totalItems: _asInt(pagination['totalItems']),
    );
  }

  static List<Tag> _parseClassifications(Object? raw) {
    if (raw == null) return const <Tag>[];
    if (raw is! List) {
      throw FormatException('native home item classifications is not a list');
    }
    final out = <Tag>[];
    for (final entryRaw in raw) {
      if (entryRaw is! Map) {
        throw FormatException('native home classification is not a map');
      }
      final entry = _stringKeyed(entryRaw, 'classification');
      final kind = entry['kind'];
      final label = entry['label'];
      if (kind is! String || kind.isEmpty || label is! String || label.isEmpty) {
        throw FormatException('native home classification misses kind/label');
      }
      final rawSourceKey = entry['sourceKey'];
      final sourceKey =
          rawSourceKey is String && rawSourceKey.isNotEmpty ? rawSourceKey : null;
      String? targetFilterKind;
      String? targetValue;
      final rawTarget = entry['target'];
      if (rawTarget != null) {
        if (rawTarget is! Map) {
          throw FormatException('native home classification target is not a map');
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

  static Content _applyClassifications(Content base, List<Tag> tags) {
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

  static Map<String, Object?> _stringKeyed(Map raw, String name) {
    final out = <String, Object?>{};
    for (final entry in raw.entries) {
      if (entry.key is! String) {
        throw FormatException('native home $name has non-string key');
      }
      out[entry.key as String] = entry.value;
    }
    return out;
  }

  static int? _asInt(Object? value) =>
      value is int ? value : (value is num ? value.toInt() : null);
}
