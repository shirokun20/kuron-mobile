import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';

import '../../widgets/shimmer_loading_widgets.dart';

import 'package:go_router/go_router.dart';

import '../../../core/di/service_locator.dart';
import '../../../core/routing/app_router.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/services/analytics_service.dart';
import '../../cubits/history/history_cubit.dart';
import '../../cubits/history/history_cubit_factory.dart';
import '../../cubits/history/history_state.dart';
import '../../cubits/watch_hub/watch_hub_cubit.dart';
import '../../cubits/watch_hub/watch_hub_state.dart';
import '../../cubits/watch_history/watch_history_cubit.dart';
import '../../cubits/watch_history/watch_history_state.dart';
import '../../cubits/watch_playback/watch_playback_cubit.dart';
import '../../cubits/settings/settings_cubit.dart';
import '../../widgets/widgets.dart';
import '../../../domain/entities/watch_progress.dart';
import '../history/widgets/history_card_shell.dart';
import '../history/widgets/history_item_widget.dart';
import '../history/widgets/watch_history_item_widget.dart';
import '../history/widgets/history_empty_widget.dart';
import '../history/widgets/history_cleanup_info_widget.dart';
import '../../widgets/kuron_segmented_toggle.dart';

import 'package:nhasixapp/presentation/widgets/app_scaffold_with_offline.dart';

import '../../../domain/entities/history.dart';
import '../../../core/services/tag_blacklist_service.dart';

/// History scope tab. Route `?tab=reading|watching` selects the initial tab;
/// without it the default follows the active single-source video profile.
enum HistoryTab { reading, watching }

// Screen for displaying reading/watching history with auto-cleanup features
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    super.key,
    this.initialTab = HistoryTab.reading,
    this.initialSourceId,
  });

  final HistoryTab initialTab;
  final String? initialSourceId;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  late final HistoryCubit _historyCubit;
  late final WatchHistoryCubit _watchHistoryCubit;
  late final WatchPlaybackCubit _watchPlaybackCubit;
  late final ScrollController _scrollController;
  late final AnalyticsService _analyticsService;
  late final TagBlacklistService _tagBlacklistService;
  ContentSourceRegistry? _sourceRegistry;
  WatchHubCubit? _watchHubCubit;
  late HistoryTab _tab;
  String? _sourceFilterId;

  @override
  void initState() {
    super.initState();
    _analyticsService = getIt<AnalyticsService>();
    _tagBlacklistService = getIt<TagBlacklistService>()
      ..addListener(_handleBlacklistChanged);
    _sourceRegistry = getIt.isRegistered<ContentSourceRegistry>()
        ? getIt<ContentSourceRegistry>()
        : null;
    _historyCubit = HistoryCubitFactory.create();
    _watchHistoryCubit = getIt<WatchHistoryCubit>();
    _watchPlaybackCubit = getIt<WatchPlaybackCubit>();
    // Central RBAC gate (initState scope, never getIt in build). Absent in
    // widget tests → lists render unfiltered.
    try {
      _watchHubCubit = getIt.isRegistered<WatchHubCubit>()
          ? getIt<WatchHubCubit>()
          : null;
    } catch (_) {
      _watchHubCubit = null;
    }
    _tab = widget.initialTab;
    _sourceFilterId =
        (widget.initialSourceId != null &&
            widget.initialSourceId!.trim().isNotEmpty)
        ? widget.initialSourceId!.trim()
        : null;
    _scrollController = ScrollController();

    // Setup scroll listener for pagination
    _scrollController.addListener(_onScroll);

    // Track screen view
    _trackScreenView();

    // Keep online blacklist IDs current for history blur checks.
    unawaited(_tagBlacklistService.syncAllAvailableSources());

    // Load initial scope
    if (_tab == HistoryTab.watching) {
      _watchHistoryCubit.load(sourceId: _sourceFilterId);
    } else {
      _historyCubit.loadHistory();
    }
  }

  @override
  void didUpdateWidget(HistoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialTab != oldWidget.initialTab &&
        widget.initialTab != _tab) {
      _switchTab(widget.initialTab);
    }
  }

  void _switchTab(HistoryTab tab) {
    if (_tab == tab) return;
    setState(() {
      _tab = tab;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (tab == HistoryTab.watching) {
      // No-op when the same scope is already loaded.
      _watchHistoryCubit.load(sourceId: _sourceFilterId);
    } else if (_historyCubit.state is HistoryInitial) {
      _historyCubit.loadHistory();
    }
  }

  Future<void> _trackScreenView() async {
    await _analyticsService.trackScreenView(
      'history',
      parameters: {'timestamp': DateTime.now().toIso8601String()},
    );
  }

  @override
  void dispose() {
    _tagBlacklistService.removeListener(_handleBlacklistChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _handleBlacklistChanged() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  void _onScroll() {
    if (!_isBottomReached) return;
    if (_tab == HistoryTab.reading) {
      if (_historyCubit.canLoadMore) {
        _historyCubit.loadMoreHistory();
      }
    } else {
      _watchHistoryCubit.loadMore();
    }
  }

  bool get _isBottomReached {
    if (!_scrollController.hasClients) return false;
    final maxScroll = _scrollController.position.maxScrollExtent;
    final currentScroll = _scrollController.offset;
    return currentScroll >= (maxScroll * 0.9);
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    return MultiBlocProvider(
      providers: [
        BlocProvider<HistoryCubit>.value(value: _historyCubit),
        BlocProvider<WatchHistoryCubit>.value(value: _watchHistoryCubit),
      ],
      child: AppScaffoldWithOffline(
        title: _tab == HistoryTab.watching
            ? loc.watchHistory
            : loc.readingHistory,
        appBar: _buildAppBar(context),
        drawer: AppMainDrawerWidget(context: context),
        body: Column(
          children: [
            _buildTabSwitch(context),
            Expanded(
              child: _tab == HistoryTab.reading
                  ? RefreshIndicator(
                      onRefresh: () => _historyCubit.refreshHistory(),
                      child: _buildReadingBody(context),
                    )
                  : RefreshIndicator(
                      onRefresh: () => _watchHistoryCubit.refresh(),
                      child: _buildWatchingBody(context),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabSwitch(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    return KuronSegmentedToggle<HistoryTab>(
      key: const Key('historyTabToggle'),
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      items: [
        KuronSegmentItem(
          key: const Key('historyReadingTab'),
          value: HistoryTab.reading,
          label: loc.readingTab,
          icon: Icons.menu_book_outlined,
        ),
        KuronSegmentItem(
          key: const Key('historyWatchingTab'),
          value: HistoryTab.watching,
          label: loc.watchingTab,
          icon: Icons.play_circle_outline,
        ),
      ],
      selected: _tab,
      onSelected: _switchTab,
    );
  }

  Map<String, String>? _headersFor(String sourceId, String? coverUrl) {
    if (coverUrl == null || coverUrl.trim().isEmpty) return null;
    return _sourceRegistry
        ?.getSource(sourceId)
        ?.getImageDownloadHeaders(imageUrl: coverUrl);
  }

  String _sourceLabelFor(String sourceId) {
    final name = _sourceRegistry?.getSource(sourceId)?.displayName;
    return (name != null && name.trim().isNotEmpty) ? name.trim() : sourceId;
  }

  PreferredSizeWidget _buildAppBar(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final isWatching = _tab == HistoryTab.watching;
    return AppBar(
      title: Text(isWatching ? loc.watchHistory : loc.readingHistory),
      actions: [
        // Cleanup info button
        IconButton(
          icon: const Icon(Icons.info_outline),
          onPressed: () => _showCleanupInfo(context),
          tooltip: loc.cleanupInfo,
        ),
        // Clear button scoped to the active tab
        PopupMenuButton<String>(
          onSelected: (value) => _handleMenuAction(context, value),
          itemBuilder: (context) => [
            PopupMenuItem(
              value: 'clear_all',
              child: Row(
                children: [
                  const Icon(Icons.clear_all, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    isWatching ? loc.clearWatchingHistory : loc.clearAllHistory,
                  ),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'manual_cleanup',
              child: Row(
                children: [
                  const Icon(Icons.cleaning_services, size: 20),
                  const SizedBox(width: 8),
                  Text(loc.manualCleanup),
                ],
              ),
            ),
            PopupMenuItem(
              value: 'cleanup_settings',
              child: Row(
                children: [
                  const Icon(Icons.settings, size: 20),
                  const SizedBox(width: 8),
                  Text(loc.cleanupSettings),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildReadingBody(BuildContext context) {
    return BlocBuilder<HistoryCubit, HistoryState>(
      builder: (context, state) => _buildReadingState(context, state),
    );
  }

  Widget _buildReadingState(BuildContext context, HistoryState state) {
    // Rebuild list when blur preferences change.
    context.watch<SettingsCubit>().state;

    if (state is HistoryLoading) {
      return const ListShimmer(itemCount: 8);
    }

    if (state is HistoryClearing) {
      return Center(
        child: AppProgressIndicator(
          message:
              AppLocalizations.of(context)?.clearingHistory ??
              AppLocalizations.of(context)!.clearingHistory,
        ),
      );
    }

    if (state is HistoryError) {
      return AppErrorWidget(
        title: AppLocalizations.of(context)!.errorLoadingHistory,
        message: state.message,
        onRetry: state.canRetry ? () => _historyCubit.loadHistory() : null,
        icon: Icons.history,
      );
    }

    if (state is HistoryEmpty) {
      return const Center(child: HistoryEmptyWidget());
    }

    if (state is HistoryLoaded) {
      return _buildHistoryList(context, state);
    }

    return const SizedBox.shrink();
  }

  Widget _buildHistoryList(BuildContext context, HistoryLoaded state) {
    final settingsState = context.read<SettingsCubit>().state;
    final blurThumbnails = settingsState is SettingsLoaded
        ? settingsState.preferences.blurThumbnails
        : false;
    final localBlacklistEntries = settingsState is SettingsLoaded
        ? settingsState.preferences.blacklistedTags
        : const <String>[];

    final groups = groupHistoryByDate<History>(
      context,
      state.history,
      (item) => item.lastViewed,
    );
    final entries = <({String? headerLabel, int headerCount, History? item})>[];
    for (final group in groups) {
      entries.add((
        headerLabel: group.label,
        headerCount: group.items.length,
        item: null,
      ));
      for (final historyItem in group.items) {
        entries.add((headerLabel: null, headerCount: 0, item: historyItem));
      }
    }

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      itemCount: entries.length + (state.isLoadingMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= entries.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: ListShimmer(itemCount: 2),
          );
        }
        final entry = entries[index];
        if (entry.headerLabel != null) {
          return HistoryDateGroupHeader(
            label: entry.headerLabel!,
            count: entry.headerCount,
          );
        }
        final historyItem = entry.item!;
        return HistoryItemWidget(
          history: historyItem,
          sourceLabel: _sourceLabelFor(historyItem.sourceId),
          httpHeaders: _headersFor(historyItem.sourceId, historyItem.coverUrl),
          onTap: () => _resumeReading(context, historyItem),
          onOpenDetail: () => _navigateToContent(context, historyItem),
          onRemove: () => _removeHistoryItem(context, historyItem.contentId),
          blurThumbnails: blurThumbnails,
          isBlurred: _isHistoryItemBlacklisted(
            historyItem,
            localEntries: localBlacklistEntries,
          ),
        );
      },
    );
  }

  Widget _buildWatchingBody(BuildContext context) {
    return BlocBuilder<WatchHistoryCubit, WatchHistoryState>(
      builder: (context, state) => _buildWatchingState(context, state),
    );
  }

  Widget _buildWatchingState(BuildContext context, WatchHistoryState state) {
    // Rebuild list when blur preferences change.
    context.watch<SettingsCubit>().state;
    final hub = _watchHubCubit;
    if (hub == null) return _watchingContent(context, state);
    // Rebuild when the adult session locks/unlocks mid-browse.
    return BlocBuilder<WatchHubCubit, WatchHubState>(
      bloc: hub,
      builder: (context, _) => _watchingContent(context, state),
    );
  }

  /// Locked adult/mixedAdult rows are filtered out before aggregation &
  /// display (central gate: [WatchHubCubit.canAccessSource]).
  Widget _watchingContent(BuildContext context, WatchHistoryState state) {
    // Rebuild list when blur preferences change.
    context.watch<SettingsCubit>().state;
    final loc = AppLocalizations.of(context)!;
    final visibleItems = state.items
        .where((item) => _watchHubCubit?.canAccessSource(item.sourceId) ?? true)
        .toList(growable: false);

    if (state.isLoading && visibleItems.isEmpty && state.items.isEmpty) {
      return const ListShimmer(itemCount: 8);
    }

    if (state.errorMessage != null && visibleItems.isEmpty) {
      return AppErrorWidget(
        title: loc.watchProgressUnavailable,
        message: state.errorMessage!,
        onRetry: () => _watchHistoryCubit.refresh(),
        icon: Icons.history,
      );
    }

    if (visibleItems.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            loc.watchHistoryEmpty,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final settingsState = context.read<SettingsCubit>().state;
    final blurThumbnails = settingsState is SettingsLoaded
        ? settingsState.preferences.blurThumbnails
        : false;
    final localBlacklistEntries = settingsState is SettingsLoaded
        ? settingsState.preferences.blacklistedTags
        : const <String>[];

    return Column(
      children: [
        if (_sourceFilterId != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Row(
              children: [
                InputChip(
                  label: Text(_sourceFilterId!),
                  onDeleted: () {
                    setState(() => _sourceFilterId = null);
                    _watchHistoryCubit.load(sourceId: null, force: true);
                  },
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () {
                    setState(() => _sourceFilterId = null);
                    _watchHistoryCubit.load(sourceId: null, force: true);
                  },
                  child: Text(loc.allSources),
                ),
              ],
            ),
          ),
        Expanded(
          child: Builder(
            builder: (context) {
              final groups = groupHistoryByDate<WatchProgress>(
                context,
                visibleItems,
                (item) => item.lastViewed,
              );
              final entries =
                  <
                    ({
                      String? headerLabel,
                      int headerCount,
                      WatchProgress? item,
                    })
                  >[];
              for (final group in groups) {
                entries.add((
                  headerLabel: group.label,
                  headerCount: group.items.length,
                  item: null,
                ));
                for (final item in group.items) {
                  entries.add((headerLabel: null, headerCount: 0, item: item));
                }
              }
              return ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                itemCount: entries.length + (state.isLoadingMore ? 1 : 0),
                itemBuilder: (context, index) {
                  if (index >= entries.length) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: ListShimmer(itemCount: 2),
                    );
                  }
                  final entry = entries[index];
                  if (entry.headerLabel != null) {
                    return HistoryDateGroupHeader(
                      label: entry.headerLabel!,
                      count: entry.headerCount,
                    );
                  }
                  final item = entry.item!;
                  return WatchHistoryItemWidget(
                    progress: item,
                    sourceLabel: _sourceLabelFor(item.sourceId),
                    httpHeaders: _headersFor(item.sourceId, item.coverUrl),
                    onTap: () => _resumeWatch(item),
                    onOpenDetail: () => _openWatchDetail(context, item),
                    onRemove: () =>
                        _removeWatchHistoryItem(item.sourceId, item.contentId),
                    blurThumbnails: blurThumbnails,
                    isBlurred: _isWatchItemBlacklisted(
                      item,
                      localEntries: localBlacklistEntries,
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  void _openWatchDetail(BuildContext context, WatchProgress item) {
    if (!(_watchHubCubit?.canAccessSource(item.sourceId) ?? true)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.contentLockedMessage),
        ),
      );
      return;
    }
    final encodedContentId = Uri.encodeComponent(item.contentId);
    final query = 'sourceId=${Uri.encodeComponent(item.sourceId)}';
    context.push('/content/$encodedContentId?$query');
  }

  Future<void> _resumeWatch(WatchProgress item) async {
    if (!(_watchHubCubit?.canAccessSource(item.sourceId) ?? true)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.contentLockedMessage),
        ),
      );
      return;
    }
    await _watchPlaybackCubit.play(
      sourceId: item.sourceId,
      contentId: item.contentId,
      chapterId: item.chapterId,
      chapterTitle: item.chapterTitle,
      title: item.title,
      coverUrl: item.coverUrl,
    );
    if (!mounted) return;
    final error = _watchPlaybackCubit.state.errorMessage;
    if (error != null && error.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.watchEpisodeUnavailable),
        ),
      );
    }
  }

  bool _isHistoryItemBlacklisted(
    History historyItem, {
    required List<String> localEntries,
  }) {
    final contentId =
        (historyItem.isChapterMode &&
            historyItem.parentId != null &&
            historyItem.parentId!.isNotEmpty)
        ? historyItem.parentId!
        : historyItem.contentId;

    final minimalContent = Content(
      id: contentId,
      sourceId: historyItem.sourceId,
      title: historyItem.title ?? contentId,
      coverUrl: historyItem.coverUrl ?? '',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: '',
      pageCount: historyItem.totalPages,
      imageUrls: const [],
      uploadDate: historyItem.lastViewed,
    );

    return _tagBlacklistService.isContentBlacklisted(
      minimalContent,
      localEntries: localEntries,
    );
  }

  bool _isWatchItemBlacklisted(
    WatchProgress item, {
    required List<String> localEntries,
  }) {
    final minimalContent = Content(
      id: item.contentId,
      sourceId: item.sourceId,
      title: item.title ?? item.contentId,
      coverUrl: item.coverUrl ?? '',
      tags: const [],
      artists: const [],
      characters: const [],
      parodies: const [],
      groups: const [],
      language: '',
      pageCount: 0,
      imageUrls: const [],
      uploadDate: item.lastViewed,
    );

    return _tagBlacklistService.isContentBlacklisted(
      minimalContent,
      localEntries: localEntries,
    );
  }

  void _handleMenuAction(BuildContext context, String action) {
    switch (action) {
      case 'clear_all':
        _showClearAllDialog(context);
        break;
      case 'manual_cleanup':
        _performManualCleanup(context);
        break;
      case 'cleanup_settings':
        _navigateToCleanupSettings(context);
        break;
    }
  }

  void _showClearAllDialog(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final isWatching = _tab == HistoryTab.watching;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isWatching ? loc.watchHistory : loc.clearAllHistory),
        content: Text(
          isWatching ? loc.clearWatchingHistory : loc.areYouSureClearHistory,
        ),
        actions: [
          TextButton(onPressed: () => context.pop(), child: Text(loc.cancel)),
          FilledButton(
            onPressed: () {
              context.pop();
              if (isWatching) {
                _watchHistoryCubit.clear();
              } else {
                _historyCubit.clearHistory();
              }
            },
            child: Text(loc.clearAll),
          ),
        ],
      ),
    );
  }

  void _performManualCleanup(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.manualCleanup),
        content: Text(AppLocalizations.of(context)!.manualCleanupConfirmation),
        actions: [
          TextButton(
            onPressed: () => context.pop(),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          FilledButton(
            onPressed: () {
              context.pop();
              _historyCubit.performManualCleanup();
            },
            child: Text(AppLocalizations.of(context)!.cleanup),
          ),
        ],
      ),
    );
  }

  void _removeHistoryItem(BuildContext context, String contentId) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.removeFromHistory),
        content: Text(AppLocalizations.of(context)!.removeFromHistoryQuestion),
        actions: [
          TextButton(
            onPressed: () => context.pop(),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          FilledButton(
            onPressed: () {
              context.pop();
              _historyCubit.removeHistoryItem(contentId);
            },
            child: Text(AppLocalizations.of(context)!.remove),
          ),
        ],
      ),
    );
  }

  void _removeWatchHistoryItem(String sourceId, String contentId) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(AppLocalizations.of(context)!.watchHistory),
        content: Text(AppLocalizations.of(context)!.removeWatchHistoryItem),
        actions: [
          TextButton(
            onPressed: () => context.pop(),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
          FilledButton(
            onPressed: () {
              context.pop();
              _watchHistoryCubit.removeItem(
                sourceId: sourceId,
                contentId: contentId,
              );
            },
            child: Text(AppLocalizations.of(context)!.remove),
          ),
        ],
      ),
    );
  }

  void _showCleanupInfo(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) =>
          HistoryCleanupInfoWidget(historyCubit: _historyCubit),
    );
  }

  void _resumeReading(BuildContext context, History historyItem) {
    if (!(_watchHubCubit?.canAccessSource(historyItem.sourceId) ?? true)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.contentLockedMessage),
        ),
      );
      return;
    }
    // Chapter mode requires chapterData resolved from the series detail page,
    // so open the detail screen with chapterId highlighted instead.
    if (historyItem.isChapterMode) {
      _navigateToContent(context, historyItem);
      return;
    }
    final completed =
        historyItem.isCompleted ||
        (historyItem.totalPages > 0 &&
            historyItem.lastPage >= historyItem.totalPages);
    final resumePage = completed
        ? 1
        : (historyItem.lastPage > 0 ? historyItem.lastPage : 1);
    AppRouter.goToReader(
      context,
      historyItem.contentId,
      sourceId: historyItem.sourceId,
      page: resumePage,
      forceStartFromBeginning: completed,
    );
  }

  void _navigateToContent(BuildContext context, History historyItem) {
    // Central gate: locked adult/mixedAdult rows never navigate.
    if (!(_watchHubCubit?.canAccessSource(historyItem.sourceId) ?? true)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context)!.contentLockedMessage),
        ),
      );
      return;
    }
    // Navigate to detail screen for all content types
    // Chapter mode content will show read indicator in chapter list
    getIt<Logger>().d('Navigating to content: ${historyItem.contentId}');

    // Determine the target content ID:
    // - For chapter mode with parentId: use parentId (series ID)
    // - Otherwise: use contentId
    final targetContentId =
        (historyItem.isChapterMode &&
            historyItem.parentId != null &&
            historyItem.parentId!.isNotEmpty)
        ? historyItem.parentId!
        : historyItem.contentId;

    // Build query parameters
    final queryParams = <String, String>{'sourceId': historyItem.sourceId};

    // For chapter mode, pass chapterId to highlight the read chapter
    if (historyItem.isChapterMode &&
        historyItem.chapterId != null &&
        historyItem.chapterId!.isNotEmpty) {
      queryParams['chapterId'] = historyItem.chapterId!;
    }

    // Build query string
    final queryString = queryParams.entries
        .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
        .join('&');

    final encodedContentId = Uri.encodeComponent(targetContentId);

    getIt<Logger>().d(
      '🔗 Navigating to: /content/$encodedContentId?$queryString',
    );

    // Navigate to detail screen
    context.push('/content/$encodedContentId?$queryString');
  }

  void _navigateToCleanupSettings(BuildContext context) {
    // Navigate to cleanup settings
    // This would typically open a settings page or dialog
    context.push('/settings');
  }
}
