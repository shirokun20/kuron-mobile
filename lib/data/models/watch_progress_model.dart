import 'package:json_annotation/json_annotation.dart';

import '../../domain/entities/watch_progress.dart';

part 'watch_progress_model.g.dart';

/// Data model for [WatchProgress] with JSON and SQLite mapping.
@JsonSerializable()
class WatchProgressModel {
  const WatchProgressModel({
    required this.sourceId,
    required this.contentId,
    required this.chapterId,
    this.chapterTitle,
    this.title,
    this.coverUrl,
    this.positionMs = 0,
    this.durationMs,
    required this.lastViewedEpochMs,
    this.isCompleted = false,
  });

  final String sourceId;
  final String contentId;
  final String chapterId;
  final String? chapterTitle;
  final String? title;
  final String? coverUrl;
  final int positionMs;
  final int? durationMs;
  final int lastViewedEpochMs;
  final bool isCompleted;

  factory WatchProgressModel.fromJson(Map<String, dynamic> json) =>
      _$WatchProgressModelFromJson(json);

  Map<String, dynamic> toJson() => _$WatchProgressModelToJson(this);

  factory WatchProgressModel.fromEntity(WatchProgress entity) {
    final normalizedDuration =
        entity.durationMs != null && entity.durationMs! > 0
            ? entity.durationMs
            : null;
    var normalizedPosition = entity.positionMs < 0 ? 0 : entity.positionMs;
    if (normalizedDuration != null && normalizedPosition > normalizedDuration) {
      normalizedPosition = normalizedDuration;
    }
    return WatchProgressModel(
      sourceId: entity.sourceId,
      contentId: entity.contentId,
      chapterId: entity.chapterId,
      chapterTitle: entity.chapterTitle,
      title: entity.title,
      coverUrl: entity.coverUrl,
      positionMs: normalizedPosition,
      durationMs: normalizedDuration,
      lastViewedEpochMs: entity.lastViewed.millisecondsSinceEpoch,
      isCompleted: entity.isCompleted,
    );
  }

  WatchProgress toEntity() {
    return WatchProgress(
      sourceId: sourceId,
      contentId: contentId,
      chapterId: chapterId,
      chapterTitle: chapterTitle,
      title: title,
      coverUrl: coverUrl,
      positionMs: positionMs,
      durationMs: durationMs,
      lastViewed: DateTime.fromMillisecondsSinceEpoch(lastViewedEpochMs),
      isCompleted: isCompleted,
    );
  }

  factory WatchProgressModel.fromMap(Map<String, dynamic> map) {
    final rawPosition = (map['position_ms'] as num?)?.toInt() ?? 0;
    final rawDuration = (map['duration_ms'] as num?)?.toInt();
    final rawLastViewed = (map['last_viewed'] as num?)?.toInt() ?? 0;
    return WatchProgressModel(
      sourceId: map['source_id'] as String,
      contentId: map['content_id'] as String,
      chapterId: map['chapter_id'] as String,
      chapterTitle: map['chapter_title'] as String?,
      title: map['title'] as String?,
      coverUrl: map['cover_url'] as String?,
      positionMs: rawPosition < 0 ? 0 : rawPosition,
      durationMs: rawDuration != null && rawDuration > 0 ? rawDuration : null,
      lastViewedEpochMs: rawLastViewed,
      isCompleted: ((map['is_completed'] as num?)?.toInt() ?? 0) == 1,
    );
  }

  Map<String, dynamic> toMap() {
    final normalizedDuration =
        durationMs != null && durationMs! > 0 ? durationMs : null;
    final normalizedPosition = positionMs < 0 ? 0 : positionMs;
    return <String, dynamic>{
      'source_id': sourceId,
      'content_id': contentId,
      'chapter_id': chapterId,
      'chapter_title': chapterTitle,
      'title': title,
      'cover_url': coverUrl,
      'position_ms': normalizedPosition,
      'duration_ms': normalizedDuration,
      'last_viewed': lastViewedEpochMs,
      'is_completed': isCompleted ? 1 : 0,
    };
  }
}
