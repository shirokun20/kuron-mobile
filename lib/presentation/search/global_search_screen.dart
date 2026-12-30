import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_special/kuron_special.dart' show WebViewSessionAdapter;
import 'package:material_ui/material_ui.dart';

import '../../core/config/remote_config_service.dart';
import '../../core/constants/colors_const.dart';
import '../../core/constants/design_tokens.dart';
import '../../core/constants/text_style_const.dart';
import '../../core/routing/app_route.dart';
import '../../core/utils/source_config_display_utils.dart';
import '../../domain/entities/global_search_models.dart';
import '../../domain/value_objects/watch_role.dart';
import '../../l10n/app_localizations.dart';
import '../cubits/combined_home/combined_home_cubit.dart';
import '../cubits/source/source_cubit.dart';
import '../cubits/watch_hub/watch_hub_cubit.dart';
import '../pages/main/widgets/combined_home_list.dart';
import '../widgets/kuron_components.dart';
import '../widgets/kuron_segmented_toggle.dart';
import 'state/global_search/global_search_cubit.dart';
import 'state/global_search/global_search_state.dart';

enum _GlobalSearchScope { local, global }

/// Multi-source global search screen displaying progressive horizontal rails
/// per source with wave loading (`Search N more sources`) and an honest
/// collapsed footer for empty/errored/timed-out/skipped-disabled sources.
class GlobalSearchScreen extends StatefulWidget {
  const GlobalSearchScreen({
    super.key,
    this.initialQuery,
    this.openedFromLocal = false,
    this.remoteConfigService,
    this.sourceRegistry,
    this.isAdultUnlockedOverride,
    this.canAccessSourceOverride,
    this.onContentTap,
    this.onSeeAllTap,
  });

  final String? initialQuery;
  final bool openedFromLocal;
  final RemoteConfigService? remoteConfigService;
  final ContentSourceRegistry? sourceRegistry;
  final bool? isAdultUnlockedOverride;
  final bool Function(String sourceId)? canAccessSourceOverride;
  final void Function(Content content)? onContentTap;
  final void Function(String sourceId, String query)? onSeeAllTap;

  @override
  State<GlobalSearchScreen> createState() => _GlobalSearchScreenState();
}

class _GlobalSearchScreenState extends State<GlobalSearchScreen> {
  late final TextEditingController _queryController;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    final seed = widget.initialQuery?.trim() ?? '';
    _queryController = TextEditingController(text: seed);
    if (seed.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<GlobalSearchCubit>().submitQuery(seed);
      });
    }
  }

  @override
  void dispose() {
    _queryController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool _resolveAdultUnlocked(BuildContext context) {
    final override = widget.isAdultUnlockedOverride;
    if (override != null) return override;
    try {
      final watchState = context.watch<WatchHubCubit>().state;
      return watchState.showNsfwContent && watchState.watchAdultSessionGranted;
    } catch (_) {
      return false;
    }
  }

  void _handleContentTap(BuildContext context, Content content) {
    final callback = widget.onContentTap;
    if (callback != null) {
      callback(content);
      return;
    }
    final encodedId = Uri.encodeComponent(content.id);
    context.push(
      '${AppRoute.contentDetail.replaceFirst(':id', encodedId)}'
      '?sourceId=${Uri.encodeComponent(content.sourceId)}',
      extra: content,
    );
  }

  bool _canAccessSource(BuildContext context, String sourceId) {
    final override = widget.canAccessSourceOverride;
    if (override != null) return override(sourceId);
    try {
      return context.watch<WatchHubCubit>().canAccessSource(sourceId);
    } catch (_) {
      return true;
    }
  }

  void _handleSeeAllTap(BuildContext context, String sourceId, String query) {
    final callback = widget.onSeeAllTap;
    if (callback != null) {
      callback(sourceId, query);
      return;
    }
    try {
      context.read<CombinedHomeCubit>().exitCombined();
    } catch (_) {
      // Optional provider in standalone tests/routes.
    }
    try {
      context.read<SourceCubit>().switchSource(sourceId);
    } catch (_) {
      // Optional provider in standalone tests/routes.
    }
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      context.push('${AppRoute.search}?from=global');
    } else {
      context.push(
        '${AppRoute.search}?q=${Uri.encodeComponent(trimmed)}&from=global',
      );
    }
  }

  Map<String, SourceConfigDisplayInfo> _resolveSourceInfoMap(
    List<GlobalSourceResult> results,
  ) {
    final rc = widget.remoteConfigService;
    final map = <String, SourceConfigDisplayInfo>{};
    for (final result in results) {
      if (map.containsKey(result.sourceId)) continue;
      if (rc != null) {
        map[result.sourceId] = resolveSourceConfigDisplayInfo(
          remoteConfigService: rc,
          sourceId: result.sourceId,
        );
      } else {
        map[result.sourceId] = SourceConfigDisplayInfo(
          sourceId: result.sourceId,
          contentMode: switch (result.category) {
            GlobalSearchMode.all => null,
            GlobalSearchMode.read => 'read',
            GlobalSearchMode.stream => 'stream',
            GlobalSearchMode.hybrid => 'hybrid',
          },
          exposure: switch (result.safety) {
            GlobalSearchSafety.all => null,
            GlobalSearchSafety.sfw => WatchExposure.sfw,
            GlobalSearchSafety.mixed => WatchExposure.mixedAdult,
            GlobalSearchSafety.adult => WatchExposure.adult,
          },
          languages: result.languages,
          requiresBypass: result.requiresBypass,
        );
      }
    }
    return map;
  }

  Map<String, String>? _getImageHeaders(String sourceId, String imageUrl) {
    final registry = widget.sourceRegistry;
    if (registry == null || imageUrl.isEmpty) return null;
    return registry
        .getSource(sourceId)
        ?.getImageDownloadHeaders(imageUrl: imageUrl);
  }

  String? _resolveActiveSourceLabel(BuildContext context) {
    try {
      final active = context.watch<SourceCubit>().state.activeSource;
      if (active == null) return null;
      return active.displayName.isNotEmpty ? active.displayName : active.id;
    } catch (_) {
      return null;
    }
  }

  Future<void> _handleSwitchToLocal(BuildContext context) async {
    final trimmed = _queryController.text.trim();
    if (widget.openedFromLocal && context.canPop()) {
      // Return edited query to the existing SearchScreen (no stacked forms).
      context.pop<String>(trimmed);
      return;
    }
    final location = trimmed.isEmpty
        ? AppRoute.search
        : '${AppRoute.search}?q=${Uri.encodeComponent(trimmed)}';
    if (!context.canPop()) {
      context.go(location);
      return;
    }
    // Entered from Combined Home: await local SearchScreen's bool result so
    // MainScreenScrollable's original route completer receives `true`.
    final applied = await context.push<bool>(location);
    if (applied == true && context.mounted) {
      try {
        context.read<WatchHubCubit>().exitCombinedHome();
      } catch (_) {
        // Optional provider in standalone tests/routes.
      }
      context.pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final isAdultUnlocked = _resolveAdultUnlocked(context);
    final localSourceLabel = _resolveActiveSourceLabel(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.globalSearchTitle), centerTitle: false),
      body: SafeArea(
        child: BlocBuilder<GlobalSearchCubit, GlobalSearchState>(
          builder: (context, state) {
            final sourceInfoById = _resolveSourceInfoMap(state.loadedResults);
            final effectiveSafety =
                !isAdultUnlocked &&
                    (state.filter.safety == GlobalSearchSafety.mixed ||
                        state.filter.safety == GlobalSearchSafety.adult)
                ? GlobalSearchSafety.all
                : state.filter.safety;

            return Column(
              children: [
                if (localSourceLabel != null)
                  KuronSegmentedToggle<_GlobalSearchScope>(
                    key: const Key('globalSearchScopeToggle'),
                    margin: const EdgeInsets.fromLTRB(
                      DesignTokens.spaceMd,
                      DesignTokens.spaceSm,
                      DesignTokens.spaceMd,
                      DesignTokens.spaceXs,
                    ),
                    items: [
                      KuronSegmentItem(
                        key: const Key('globalSearchScopeLocalTab'),
                        value: _GlobalSearchScope.local,
                        label: localSourceLabel,
                      ),
                      KuronSegmentItem(
                        key: const Key('globalSearchScopeAllTab'),
                        value: _GlobalSearchScope.global,
                        label: l10n.allSources,
                      ),
                    ],
                    selected: _GlobalSearchScope.global,
                    onSelected: (scope) {
                      if (scope == _GlobalSearchScope.local) {
                        _handleSwitchToLocal(context);
                      }
                    },
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DesignTokens.spaceMd,
                    DesignTokens.spaceSm,
                    DesignTokens.spaceMd,
                    DesignTokens.spaceXs,
                  ),
                  child: _buildSearchField(context, l10n, cs),
                ),
                _buildFilterChips(
                  context: context,
                  l10n: l10n,
                  cs: cs,
                  filter: state.filter.copyWith(safety: effectiveSafety),
                  isAdultUnlocked: isAdultUnlocked,
                ),
                if (state.hasSearched && state.totalEligibleCount > 0)
                  _buildProgressBar(l10n, cs, state),
                Expanded(
                  child: _buildBody(
                    context: context,
                    l10n: l10n,
                    cs: cs,
                    state: state,
                    sourceInfoById: sourceInfoById,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildSearchField(
    BuildContext context,
    AppLocalizations l10n,
    ColorScheme cs,
  ) {
    return TextField(
      key: const Key('globalSearchInput'),
      controller: _queryController,
      focusNode: _focusNode,
      textInputAction: TextInputAction.search,
      onChanged: (value) {
        setState(() {});
        context.read<GlobalSearchCubit>().onQueryChanged(value);
      },
      onSubmitted: (value) {
        context.read<GlobalSearchCubit>().submitQuery(value);
      },
      decoration: InputDecoration(
        hintText: l10n.globalSearchHint,
        prefixIcon: Icon(Icons.search_rounded, color: cs.onSurfaceVariant),
        suffixIcon: _queryController.text.isEmpty
            ? null
            : IconButton(
                key: const Key('globalSearchClearButton'),
                tooltip: l10n.clear,
                icon: Icon(Icons.close_rounded, color: cs.onSurfaceVariant),
                onPressed: () {
                  _queryController.clear();
                  setState(() {});
                  context.read<GlobalSearchCubit>().onQueryChanged('');
                },
              ),
        filled: true,
        fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceMd,
          vertical: DesignTokens.spaceSm + 2,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          borderSide: BorderSide(color: cs.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          borderSide: BorderSide(color: cs.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          borderSide: BorderSide(color: cs.primary, width: 1.5),
        ),
      ),
    );
  }

  Widget _buildFilterChips({
    required BuildContext context,
    required AppLocalizations l10n,
    required ColorScheme cs,
    required GlobalSearchFilter filter,
    required bool isAdultUnlocked,
  }) {
    final cubit = context.read<GlobalSearchCubit>();

    final isDark = cs.brightness == Brightness.dark;
    final selectedChipBg = cs.primary.withValues(alpha: isDark ? 0.24 : 0.16);
    final selectedChipFg = isDark ? AppColors.darkText : AppColors.lightText;

    Widget chip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return FilterChip(
        key: key,
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        selectedColor: selectedChipBg,
        labelStyle: TextStyleConst.labelSmall.copyWith(
          color: selected ? selectedChipFg : cs.onSurfaceVariant,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
        side: BorderSide(color: selected ? cs.primary : cs.outlineVariant),
      );
    }

    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceMd,
          vertical: DesignTokens.spaceXs,
        ),
        children: [
          chip(
            key: const Key('globalSearchModeAll'),
            label: l10n.all,
            selected: filter.mode == GlobalSearchMode.all,
            onTap: () => cubit.setMode(GlobalSearchMode.all),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          chip(
            key: const Key('globalSearchModeRead'),
            label: l10n.sourceCategoryKomik,
            selected: filter.mode == GlobalSearchMode.read,
            onTap: () => cubit.setMode(
              filter.mode == GlobalSearchMode.read
                  ? GlobalSearchMode.all
                  : GlobalSearchMode.read,
            ),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          chip(
            key: const Key('globalSearchModeStream'),
            label: l10n.sourceCategoryMovie,
            selected: filter.mode == GlobalSearchMode.stream,
            onTap: () => cubit.setMode(
              filter.mode == GlobalSearchMode.stream
                  ? GlobalSearchMode.all
                  : GlobalSearchMode.stream,
            ),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          chip(
            key: const Key('globalSearchModeHybrid'),
            label: l10n.sourceCategoryHybrid,
            selected: filter.mode == GlobalSearchMode.hybrid,
            onTap: () => cubit.setMode(
              filter.mode == GlobalSearchMode.hybrid
                  ? GlobalSearchMode.all
                  : GlobalSearchMode.hybrid,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceSm,
            ),
            child: Center(
              child: Container(
                width: 1,
                height: 18,
                color: cs.outline.withValues(alpha: 0.25),
              ),
            ),
          ),
          chip(
            key: const Key('globalSearchSafetySfw'),
            label: l10n.sourceSafetySfw,
            selected: filter.safety == GlobalSearchSafety.sfw,
            onTap: () => cubit.setSafety(
              filter.safety == GlobalSearchSafety.sfw
                  ? GlobalSearchSafety.all
                  : GlobalSearchSafety.sfw,
            ),
          ),
          if (isAdultUnlocked) ...[
            const SizedBox(width: DesignTokens.spaceXs + 2),
            chip(
              key: const Key('globalSearchSafetyMixed'),
              label: l10n.sourceSelectorFilterMixed,
              selected: filter.safety == GlobalSearchSafety.mixed,
              onTap: () => cubit.setSafety(
                filter.safety == GlobalSearchSafety.mixed
                    ? GlobalSearchSafety.all
                    : GlobalSearchSafety.mixed,
              ),
            ),
            const SizedBox(width: DesignTokens.spaceXs + 2),
            chip(
              key: const Key('globalSearchSafetyAdult'),
              label: l10n.sourceSelectorFilterAdult,
              selected: filter.safety == GlobalSearchSafety.adult,
              onTap: () => cubit.setSafety(
                filter.safety == GlobalSearchSafety.adult
                    ? GlobalSearchSafety.all
                    : GlobalSearchSafety.adult,
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceSm,
            ),
            child: Center(
              child: Container(
                width: 1,
                height: 18,
                color: cs.outline.withValues(alpha: 0.25),
              ),
            ),
          ),
          chip(
            key: const Key('globalSearchIncludeCf'),
            label: l10n.globalSearchIncludeCf,
            selected: filter.includeBypass,
            onTap: () => cubit.setIncludeBypass(!filter.includeBypass),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressBar(
    AppLocalizations l10n,
    ColorScheme cs,
    GlobalSearchState state,
  ) {
    final ratio = state.totalEligibleCount == 0
        ? 0.0
        : (state.completedCount / state.totalEligibleCount).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DesignTokens.spaceMd,
        DesignTokens.spaceXs,
        DesignTokens.spaceMd,
        DesignTokens.spaceXs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
            child: LinearProgressIndicator(
              key: const Key('globalSearchProgressBar'),
              value: state.isSearching && ratio == 0 ? null : ratio,
              minHeight: 3,
              backgroundColor: cs.surfaceContainerHighest,
            ),
          ),
          const SizedBox(height: DesignTokens.spaceXs),
          Text(
            l10n.globalSearchProgress(
              state.completedCount,
              state.totalEligibleCount,
            ),
            key: const Key('globalSearchProgressText'),
            style: TextStyleConst.caption.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildBody({
    required BuildContext context,
    required AppLocalizations l10n,
    required ColorScheme cs,
    required GlobalSearchState state,
    required Map<String, SourceConfigDisplayInfo> sourceInfoById,
  }) {
    if (!state.hasSearched) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(DesignTokens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.manage_search_rounded,
                size: DesignTokens.space3xl,
                color: cs.onSurfaceVariant.withValues(alpha: 0.6),
              ),
              const SizedBox(height: DesignTokens.spaceMd),
              Text(
                l10n.globalSearchEmptyPrompt,
                textAlign: TextAlign.center,
                style: TextStyleConst.bodyMedium.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final loaded = state.loadedResults
        .where((r) => _canAccessSource(context, r.sourceId))
        .toList(growable: false);
    final hasAnySection = loaded.isNotEmpty;
    final queryMatchesActive = state.query.trim() == state.activeQuery;

    return ListView(
      padding: const EdgeInsets.only(bottom: DesignTokens.spaceXl),
      children: [
        for (final result in loaded)
          _buildSourceRail(
            context: context,
            l10n: l10n,
            cs: cs,
            result: result,
            query: state.activeQuery,
            sourceInfo: sourceInfoById[result.sourceId],
          ),
        if (!hasAnySection && state.isSearching)
          const Padding(
            padding: EdgeInsets.all(DesignTokens.space2xl),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (!hasAnySection && !state.isSearching)
          Padding(
            padding: const EdgeInsets.all(DesignTokens.spaceXl),
            child: Text(
              l10n.globalSearchNoResults,
              key: const Key('globalSearchNoResults'),
              textAlign: TextAlign.center,
              style: TextStyleConst.bodyMedium.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        if (state.remainingSourcesCount > 0 && queryMatchesActive)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              DesignTokens.spaceMd,
              DesignTokens.spaceMd,
              DesignTokens.spaceMd,
              DesignTokens.spaceSm,
            ),
            child: KuronButton(
              key: const Key('globalSearchMoreSourcesButton'),
              primary: false,
              fireFx: false,
              onPressed: state.isSearching
                  ? null
                  : () => context.read<GlobalSearchCubit>().loadNextWave(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.add_circle_outline_rounded, size: 18),
                  const SizedBox(width: DesignTokens.spaceSm),
                  Flexible(
                    child: Text(
                      l10n.globalSearchMoreSources(state.nextWaveCount),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (state.footerIssueCount > 0)
          _buildIssuesFooter(
            context: context,
            l10n: l10n,
            cs: cs,
            state: state,
          ),
      ],
    );
  }

  Widget _buildSourceRail({
    required BuildContext context,
    required AppLocalizations l10n,
    required ColorScheme cs,
    required GlobalSourceResult result,
    required String query,
    required SourceConfigDisplayInfo? sourceInfo,
  }) {
    final safetyColors = _safetyBadgeColors(cs, result.safety);
    final categoryLabel = switch (result.category) {
      GlobalSearchMode.stream => l10n.sourceCategoryMovie,
      GlobalSearchMode.hybrid => l10n.sourceCategoryHybrid,
      GlobalSearchMode.read || GlobalSearchMode.all => l10n.sourceCategoryKomik,
    };
    final safetyLabel = switch (result.safety) {
      GlobalSearchSafety.adult => l10n.sourceSelectorFilterAdult,
      GlobalSearchSafety.mixed => l10n.sourceSelectorFilterMixed,
      GlobalSearchSafety.sfw || GlobalSearchSafety.all => l10n.sourceSafetySfw,
    };

    return Padding(
      key: Key('globalSearchRail_${result.sourceId}'),
      padding: const EdgeInsets.only(top: DesignTokens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceMd,
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
                  ),
                  child: Icon(
                    Icons.dns_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: DesignTokens.spaceSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        result.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyleConst.titleSmall.copyWith(
                          color: cs.onSurface,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Wrap(
                        spacing: DesignTokens.spaceXs,
                        runSpacing: DesignTokens.spaceXs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _miniPill(
                            label: categoryLabel,
                            background: cs.surfaceContainerHighest,
                            foreground: cs.onSurfaceVariant,
                          ),
                          _miniPill(
                            label: safetyLabel,
                            background: safetyColors.background,
                            foreground: safetyColors.foreground,
                          ),
                          Text(
                            '(${result.items.length})',
                            style: TextStyleConst.caption.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: Key('globalSearchSeeAll_${result.sourceId}'),
                  onPressed: () =>
                      _handleSeeAllTap(context, result.sourceId, query),
                  style: TextButton.styleFrom(
                    foregroundColor: cs.brightness == Brightness.dark
                        ? cs.primary
                        : Color.alphaBlend(
                            Colors.black.withValues(alpha: 0.35),
                            cs.primary,
                          ),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: DesignTokens.spaceSm,
                    ),
                  ),
                  child: Text(l10n.globalSearchSeeAll),
                ),
              ],
            ),
          ),
          const SizedBox(height: DesignTokens.spaceSm),
          SizedBox(
            height: 212,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: DesignTokens.spaceMd,
              ),
              itemCount: result.items.length,
              separatorBuilder: (_, _) =>
                  const SizedBox(width: DesignTokens.spaceSm),
              itemBuilder: (context, index) {
                final content = result.items[index];
                final coverUrl = content.coverUrl.isNotEmpty
                    ? content.coverUrl
                    : (content.imageUrls.isNotEmpty
                          ? content.imageUrls.first
                          : '');
                return SizedBox(
                  width: 138,
                  child: CombinedHomeGridCard(
                    content: content,
                    sourceInfo: sourceInfo,
                    contentSourceRegistry: widget.sourceRegistry,
                    headersSeededStream:
                        WebViewSessionAdapter.onImageHeadersSeeded,
                    httpHeaders: _getImageHeaders(content.sourceId, coverUrl),
                    onTap: () => _handleContentTap(context, content),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIssuesFooter({
    required BuildContext context,
    required AppLocalizations l10n,
    required ColorScheme cs,
    required GlobalSearchState state,
  }) {
    final failed = state.failedResults;
    final empty = state.emptyResults;
    final cfRequired = state.cfRequiredResults;
    final skippedDisabled = state.skippedDisabledCount;

    final isDark = cs.brightness == Brightness.dark;
    final errorPillBg = cs.error.withValues(alpha: isDark ? 0.24 : 0.12);
    final errorPillFg = isDark
        ? Colors.red.shade200
        : Color.alphaBlend(Colors.black.withValues(alpha: 0.35), cs.error);
    final cfPillBg = AppColors.warning.withValues(alpha: isDark ? 0.24 : 0.18);
    final cfPillFg = isDark
        ? AppColors.warning
        : Color.alphaBlend(
            Colors.black.withValues(alpha: 0.45),
            AppColors.warning,
          );

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DesignTokens.spaceMd,
        DesignTokens.spaceMd,
        DesignTokens.spaceMd,
        0,
      ),
      child: Material(
        color: cs.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
          side: BorderSide(color: cs.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const Key('globalSearchIssuesFooter'),
            initiallyExpanded: false,
            tilePadding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceMd,
            ),
            childrenPadding: const EdgeInsets.fromLTRB(
              DesignTokens.spaceMd,
              0,
              DesignTokens.spaceMd,
              DesignTokens.spaceMd,
            ),
            title: Wrap(
              spacing: DesignTokens.spaceXs,
              runSpacing: DesignTokens.spaceXs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  l10n.globalSearchEmptyFooter(state.footerIssueCount),
                  style: TextStyleConst.label.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (cfRequired.isNotEmpty)
                  _miniPill(
                    label:
                        '${l10n.globalSearchStatusCfRequired} (${cfRequired.length})',
                    background: cfPillBg,
                    foreground: cfPillFg,
                  ),
              ],
            ),
            children: [
              if (skippedDisabled > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: DesignTokens.spaceXs),
                  child: Row(
                    children: [
                      Icon(
                        Icons.block_rounded,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: DesignTokens.spaceSm),
                      Expanded(
                        child: Text(
                          l10n.globalSearchSkippedDisabled(skippedDisabled),
                          style: TextStyleConst.bodySmall.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              for (final item in cfRequired)
                Padding(
                  padding: const EdgeInsets.only(bottom: DesignTokens.spaceXs),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyleConst.bodySmall.copyWith(
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: DesignTokens.spaceSm),
                      _miniPill(
                        label: l10n.globalSearchStatusCfRequired,
                        background: cfPillBg,
                        foreground: cfPillFg,
                      ),
                    ],
                  ),
                ),
              for (final item in failed)
                Padding(
                  padding: const EdgeInsets.only(bottom: DesignTokens.spaceXs),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyleConst.bodySmall.copyWith(
                                color: cs.onSurface,
                              ),
                            ),
                            if (sanitizeGlobalSearchError(item.errorMessage)
                                case final reason?)
                              Text(
                                reason,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyleConst.caption.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: DesignTokens.spaceSm),
                      _miniPill(
                        label: item.status == GlobalSourceStatus.timeout
                            ? l10n.globalSearchStatusTimeout
                            : l10n.globalSearchStatusError,
                        background: errorPillBg,
                        foreground: errorPillFg,
                      ),
                    ],
                  ),
                ),
              for (final item in empty)
                Padding(
                  padding: const EdgeInsets.only(bottom: DesignTokens.spaceXs),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyleConst.bodySmall.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: DesignTokens.spaceSm),
                      _miniPill(
                        label: l10n.globalSearchStatusEmpty,
                        background: cs.surfaceContainerHighest,
                        foreground: cs.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniPill({
    required String label,
    required Color background,
    required Color foreground,
  }) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyleConst.labelSmall.copyWith(
            color: foreground,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  ({Color background, Color foreground}) _safetyBadgeColors(
    ColorScheme cs,
    GlobalSearchSafety safety,
  ) {
    final isDark = cs.brightness == Brightness.dark;
    return switch (safety) {
      GlobalSearchSafety.adult => (
        background: cs.error.withValues(alpha: isDark ? 0.24 : 0.12),
        foreground: isDark
            ? Colors.red.shade200
            : Color.alphaBlend(Colors.black.withValues(alpha: 0.35), cs.error),
      ),
      GlobalSearchSafety.mixed => (
        background: AppColors.warning.withValues(alpha: isDark ? 0.24 : 0.18),
        foreground: isDark
            ? AppColors.warning
            : Color.alphaBlend(
                Colors.black.withValues(alpha: 0.45),
                AppColors.warning,
              ),
      ),
      GlobalSearchSafety.sfw || GlobalSearchSafety.all => (
        background: AppColors.success.withValues(alpha: isDark ? 0.22 : 0.16),
        foreground: isDark
            ? AppColors.success
            : Color.alphaBlend(
                Colors.black.withValues(alpha: 0.45),
                AppColors.success,
              ),
      ),
    };
  }
}
