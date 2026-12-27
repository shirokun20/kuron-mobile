import 'package:flutter/foundation.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/presentation/detail/state/detail_cubit.dart';
import 'package:nhasixapp/presentation/utils/chapter_language_presenter.dart';

class DetailMangaFireCoordinator extends ChangeNotifier {
  DetailMangaFireCoordinator({required this._detailCubit});

  final DetailCubit _detailCubit;

  static const int maxPrefetchLanguages = 6;
  static const int _maxQueuedLaneDrains = 8;
  static const int _maxTotalDrains = 24;

  String _selectedType = 'Chapter';
  bool _isLoadingLane = false;
  bool _disposed = false;
  int _selectionGeneration = 0;
  int _drainsInSelection = 0;
  String? _activeLaneKey;
  final List<({Content content, String languageKey, String scanGroup})>
  _pendingQueue = [];

  String get selectedType => _selectedType;
  bool get isLoadingLane => _isLoadingLane;

  @override
  void dispose() {
    _disposed = true;
    _pendingQueue.clear();
    _activeLaneKey = null;
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Content _latestContent(Content fallback) {
    final state = _detailCubit.state;
    if (state is DetailLoaded && state.content.id == fallback.id) {
      return state.content;
    }
    return fallback;
  }

  List<String> extractAvailableLanguageKeys(Content content) {
    final metadataKeys = content.tags
        .where((tag) => tag.type == '__mangafire_chapter_language')
        .map((tag) => ChapterLanguagePresenter.normalize(tag.name))
        .where((key) => key.isNotEmpty)
        .toSet()
        .toList();
    if (metadataKeys.isNotEmpty) {
      metadataKeys.sort();
      return metadataKeys;
    }

    final chapterKeys = (content.chapters ?? const <Chapter>[])
        .map((chapter) => ChapterLanguagePresenter.normalize(chapter.language))
        .toSet()
        .toList();
    chapterKeys.sort();
    return chapterKeys;
  }

  bool hasGroup(Content content, String group) {
    return content.tags.any(
          (tag) => tag.type == '__mangafire_chapter_group' && tag.name == group,
        ) ||
        (content.chapters?.any((chapter) => chapter.scanGroup == group) ??
            false);
  }

  String? resolveSelectedLanguage(Content content) {
    final availableKeys = extractAvailableLanguageKeys(content);
    if (availableKeys.isEmpty) {
      return null;
    }

    if (availableKeys.contains('en')) {
      return 'en';
    }

    final contentLanguage = ChapterLanguagePresenter.normalize(
      content.language,
    );
    if (availableKeys.contains(contentLanguage)) {
      return contentLanguage;
    }
    return availableKeys.first;
  }

  bool hasLoadedLane({
    required Content content,
    required String languageKey,
    required String scanGroup,
  }) {
    return content.chapters?.any(
          (chapter) =>
              chapter.scanGroup == scanGroup &&
              ChapterLanguagePresenter.normalize(chapter.language) ==
                  languageKey,
        ) ??
        false;
  }

  void _enqueuePending({
    required Content content,
    required String languageKey,
    required String scanGroup,
  }) {
    final requestKey = '$scanGroup:$languageKey';
    if (_activeLaneKey == requestKey) return;
    _pendingQueue.removeWhere(
      (item) => '${item.scanGroup}:${item.languageKey}' == requestKey,
    );
    if (_pendingQueue.length >= _maxQueuedLaneDrains) {
      _pendingQueue.removeAt(0);
    }
    _pendingQueue.add((
      content: content,
      languageKey: languageKey,
      scanGroup: scanGroup,
    ));
  }

  Future<void> loadLaneIfNeeded({
    required Content content,
    required String languageKey,
    required String scanGroup,
  }) async {
    if (_disposed) return;

    if (hasLoadedLane(
      content: content,
      languageKey: languageKey,
      scanGroup: scanGroup,
    )) {
      return;
    }

    if (_isLoadingLane) {
      // Queue distinct lane requests instead of dropping them silently
      // when the user switches Chapters <-> Volumes mid-fetch.
      _enqueuePending(
        content: content,
        languageKey: languageKey,
        scanGroup: scanGroup,
      );
      return;
    }

    _isLoadingLane = true;
    var nextRequest = (
      content: content,
      languageKey: languageKey,
      scanGroup: scanGroup,
    );
    var totalDrains = 0;
    _drainsInSelection = 0;
    try {
      while (!_disposed &&
          _drainsInSelection < _maxQueuedLaneDrains &&
          totalDrains < _maxTotalDrains) {
        _drainsInSelection++;
        totalDrains++;
        final current = nextRequest;
        final currentContent = totalDrains == 1
            ? current.content
            : _latestContent(current.content);
        if (hasLoadedLane(
          content: currentContent,
          languageKey: current.languageKey,
          scanGroup: current.scanGroup,
        )) {
          if (_pendingQueue.isEmpty) break;
          nextRequest = _pendingQueue.removeAt(0);
          continue;
        }

        _activeLaneKey = '${current.scanGroup}:${current.languageKey}';
        _safeNotify();
        await _detailCubit.loadChapterLane(
          language: current.languageKey,
          scanGroup: current.scanGroup,
        );

        if (_pendingQueue.isEmpty) break;
        nextRequest = _pendingQueue.removeAt(0);
      }
    } finally {
      _activeLaneKey = null;
      _pendingQueue.clear();
      _isLoadingLane = false;
      _safeNotify();
    }
  }

  Future<void> onTypeSelected(Content content, String scanGroup) async {
    _selectedType = scanGroup;
    final selectionGeneration = ++_selectionGeneration;
    _drainsInSelection = 0;
    // Discard stale queued lanes from the previous tab selection.
    _pendingQueue.clear();
    _safeNotify();

    final availableKeys = extractAvailableLanguageKeys(content)
        .where((key) => key.isNotEmpty && key != unknownChapterLanguageKey)
        .toList();
    if (availableKeys.isEmpty) {
      final fallback = resolveSelectedLanguage(content);
      if (fallback != null) {
        await loadLaneIfNeeded(
          content: content,
          languageKey: fallback,
          scanGroup: scanGroup,
        );
      }
      return;
    }

    final primary = resolveSelectedLanguage(content);
    final orderedKeys = <String>[
      if (primary != null &&
          primary.isNotEmpty &&
          primary != unknownChapterLanguageKey)
        primary,
      for (final key in availableKeys)
        if (key != primary) key,
    ].take(maxPrefetchLanguages).toList(growable: false);

    if (_isLoadingLane) {
      // Preserve the full bounded ordered selection behind the in-flight fetch.
      for (final languageKey in orderedKeys) {
        if (hasLoadedLane(
          content: content,
          languageKey: languageKey,
          scanGroup: scanGroup,
        )) {
          continue;
        }
        _enqueuePending(
          content: content,
          languageKey: languageKey,
          scanGroup: scanGroup,
        );
      }
      return;
    }

    for (final languageKey in orderedKeys) {
      if (_disposed || selectionGeneration != _selectionGeneration) return;
      final latest = _latestContent(content);
      await loadLaneIfNeeded(
        content: latest,
        languageKey: languageKey,
        scanGroup: scanGroup,
      );
    }
  }

  Content resolveChapterDisplayContent(Content content) {
    if (content.sourceId != 'mangafire' || content.chapters == null) {
      return content;
    }

    if (!hasGroup(content, 'Chapter') || !hasGroup(content, 'Volume')) {
      return content;
    }

    return content.copyWith(
      chapters: content.chapters!
          .where((c) => c.scanGroup == _selectedType)
          .toList(),
    );
  }
}
