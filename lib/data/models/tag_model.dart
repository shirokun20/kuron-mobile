import 'package:kuron_core/kuron_core.dart';

// Data model for Tag entity with database serialization
class TagModel extends Tag {
  const TagModel({
    required super.id,
    required super.name,
    required super.type,
    required super.count,
    required super.url,
    super.slug,
    super.sourceKey,
    super.targetFilterKind,
    super.targetValue,
  });

  // Create TagModel from Tag entity
  factory TagModel.fromEntity(Tag tag) {
    return TagModel(
      id: tag.id,
      name: tag.name,
      type: tag.type,
      count: tag.count,
      url: tag.url,
      slug: tag.slug,
      sourceKey: tag.sourceKey,
      targetFilterKind: tag.targetFilterKind,
      targetValue: tag.targetValue,
    );
  }

  // Convert to Tag entity
  Tag toEntity() {
    return Tag(
      id: id,
      name: name,
      type: type,
      count: count,
      url: url,
      slug: slug,
      sourceKey: sourceKey,
      targetFilterKind: targetFilterKind,
      targetValue: targetValue,
    );
  }

  // Create from database map
  factory TagModel.fromMap(Map<String, dynamic> map) {
    return TagModel(
      id: map['id'] ?? 0,
      name: map['name'] ?? '',
      type: map['type'] ?? 'tag',
      count: map['count'] ?? 0,
      url: map['url'] ?? '',
      slug: map['slug'],
      sourceKey: map['source_key'] as String?,
      targetFilterKind: map['target_filter_kind'] as String?,
      targetValue: map['target_value'] as String?,
    );
  }

  // Convert to database map
  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'type': type,
      'count': count,
      'url': url,
      'slug': slug,
      if (sourceKey != null) 'source_key': sourceKey,
      if (targetFilterKind != null) 'target_filter_kind': targetFilterKind,
      if (targetValue != null) 'target_value': targetValue,
    };
  }

  // Create copy with new values
  @override
  TagModel copyWith({
    int? id,
    String? name,
    String? type,
    int? count,
    String? url,
    String? slug,
    String? sourceKey,
    String? targetFilterKind,
    String? targetValue,
  }) {
    return TagModel(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      count: count ?? this.count,
      url: url ?? this.url,
      slug: slug ?? this.slug,
      sourceKey: sourceKey ?? this.sourceKey,
      targetFilterKind: targetFilterKind ?? this.targetFilterKind,
      targetValue: targetValue ?? this.targetValue,
    );
  }
}
