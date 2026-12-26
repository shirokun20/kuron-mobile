import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nhasixapp/core/config/source_loader.dart';
import 'package:nhasixapp/core/config/remote_config_service.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/utils/source_config_display_utils.dart';
import 'package:nhasixapp/core/utils/source_shelf_badges.dart';
import 'package:nhasixapp/domain/value_objects/watch_role.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/cubits/source/source_cubit.dart';
import 'package:nhasixapp/presentation/cubits/source/source_state.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_cubit.dart';
import 'package:nhasixapp/presentation/cubits/combined_home/combined_home_state.dart';
import 'package:nhasixapp/presentation/cubits/source_installer/source_installer_cubit.dart';

import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_cubit.dart';
import 'package:nhasixapp/presentation/cubits/watch_hub/watch_hub_state.dart';

// A SourceSelector widget styled to match the AppDrawerContent nav items.
// Displays the current source and allows switching between available sources.
///
/// **Purpose**: Allows users to switch between content sources (e.g., NHentai,
/// Crotpedia). When a source is switched, the main screen refreshes with
/// content from the new source, downloads are saved in source-specific folders,
/// and search filters are reset since tags differ between sources.
///
/// Dependencies ([SourceLoader], [WatchHubCubit]) are constructor-injected
/// (resolved once by the host, never via `getIt` in `build`). When no
/// [WatchHubCubit] is provided the picker degrades to unfiltered
/// single-source switching.
class SourceSelector extends StatelessWidget {
  const SourceSelector({
    super.key,
    this.sourceLoader,
    this.watchHubCubit,
    this.remoteConfigService,
  });

  final SourceLoader? sourceLoader;
  final WatchHubCubit? watchHubCubit;
  final RemoteConfigService? remoteConfigService;

  @override
  Widget build(BuildContext context) {
    final hub = watchHubCubit;
    if (hub == null) return _buildBody(context, null);
    return BlocBuilder<WatchHubCubit, WatchHubState>(
      bloc: hub,
      builder: (context, _) => _buildBody(context, hub),
    );
  }

  Widget _buildBody(BuildContext context, WatchHubCubit? hub) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return BlocBuilder<SourceCubit, SourceState>(
      builder: (context, state) {
        // "Semua" combined mode lives in CombinedHomeCubit (presentation
        // state, never the source registry). Only MainScreenScrollable
        // provides it — the shared drawer is also hosted by other screens
        // (settings, downloads, ...), where the lookup below is null and
        // the selector degrades to plain single-source switching.
        CombinedHomeCubit? combinedCubit;
        try {
          combinedCubit = context.watch<CombinedHomeCubit>();
        } on ProviderNotFoundException {
          combinedCubit = null;
        }
        SourceInstallerCubit? installerCubit;
        try {
          installerCubit = context.watch<SourceInstallerCubit>();
        } on ProviderNotFoundException {
          installerCubit = null;
        }
        final disabledFromManifestCheck =
            installerCubit?.state.disabledSourceIds ?? const <String>{};
        final isCombinedSelected =
            combinedCubit?.state.isCombinedSelected ?? false;
        final activeId = state.activeSource?.id;
        // Injected (nullable in tests) — never a getIt lookup in build().
        final isActiveUnderMaintenance =
            !isCombinedSelected &&
            activeId != null &&
            (sourceLoader?.isUnderMaintenance(activeId) ?? false);
        final isActiveDisabled =
            !isCombinedSelected &&
            activeId != null &&
            (disabledFromManifestCheck.contains(activeId) ||
                (sourceLoader?.isDisabled(activeId) ?? false) ||
                (remoteConfigService != null &&
                    !resolveSourceConfigDisplayInfo(
                      remoteConfigService: remoteConfigService!,
                      sourceId: activeId,
                    ).isEnabled));

        // Hide if only one source available (uncomment for production)
        // if (state.availableSources.length <= 1) {
        //   return const SizedBox.shrink();
        // }

        return Container(
          margin: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _showSourceMenu(
                context,
                state,
                colorScheme,
                combinedCubit: combinedCubit,
                watchHub: hub,
                installerCubit: installerCubit,
                disabledSourceIds: disabledFromManifestCheck,
              ),
              child: AnimatedContainer(
                duration: DesignTokens.durationPageTurn,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Source Icon
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: isCombinedSelected
                          ? Icon(
                              Icons.hub_outlined,
                              size: 20,
                              color: colorScheme.primary,
                            )
                          : _buildSourceIconWidget(
                              iconPath: state.activeSource?.iconPath,
                              color: colorScheme.onSurfaceVariant,
                            ),
                    ),
                    const SizedBox(width: 14),
                    // Text - matches nav item
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isCombinedSelected
                                ? 'Semua'
                                : (state.activeSource?.displayName ??
                                      AppLocalizations.of(context)!
                                          .sourceSelectorSelectSource),
                            style: TextStyleConst.bodyMedium.copyWith(
                              fontWeight: FontWeight.w500,
                              color: colorScheme.onSurface.withValues(
                                alpha: 0.85,
                              ),
                            ),
                          ),
                          if (isActiveUnderMaintenance)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                AppLocalizations.of(context)!
                                    .sourceSelectorUnderMaintenance,
                                style: TextStyleConst.bodySmall.copyWith(
                                  color: colorScheme.error,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            )
                          else if (isActiveDisabled)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                'Disabled',
                                style: TextStyleConst.bodySmall.copyWith(
                                  color: colorScheme.error,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (isActiveUnderMaintenance)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: colorScheme.error,
                        ),
                      )
                    else if (isActiveDisabled)
                      Padding(
                        padding: const EdgeInsets.only(
                          right: DesignTokens.spaceSm,
                        ),
                        child: Icon(
                          Icons.block_rounded,
                          size: 18,
                          color: colorScheme.error,
                        ),
                      ),
                    // Dropdown indicator
                    Icon(
                      Icons.unfold_more_rounded,
                      size: 18,
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // Show source selection in a bottom sheet for better scalability.
  // [watchHub] applies the central RBAC gate: locked adult/mixedAdult
  // sources are hidden and only the active watch role's shelf is listed.
  // Entering a single watch role hides the Combined Home ("Semua") row —
  // the mode itself is released by WatchHubCubit.setActiveRole.
  void _showSourceMenu(
    BuildContext context,
    SourceState state,
    ColorScheme colorScheme, {
    required CombinedHomeCubit? combinedCubit,
    required WatchHubCubit? watchHub,
    SourceInstallerCubit? installerCubit,
    Set<String> disabledSourceIds = const <String>{},
  }) {
    final l10n = AppLocalizations.of(context)!;
    // Event-handler scope (not build): injected loader preferred, getIt
    // fallback keeps standalone/test usage working.
    final loader =
        sourceLoader ??
        (getIt.isRegistered<SourceLoader>() ? getIt<SourceLoader>() : null);
    final remoteConfig = remoteConfigService ?? getIt<RemoteConfigService>();
    String searchQuery = '';
    SourceShelfCategory? modeFilter;
    SourceSafety? safetyFilter;
    final activeRole = watchHub?.state.activeRole;
    final isAdultUnlocked = watchHub?.state.isAdultUnlocked ?? true;

    // Precompute source metadata once per sheet open (never inside itemBuilder).
    final metaBySourceId = <String, _SourceSheetMeta>{};
    for (final source in state.availableSources) {
      final info = resolveSourceConfigDisplayInfo(
        remoteConfigService: remoteConfig,
        sourceId: source.id,
      );
      metaBySourceId[source.id] = _SourceSheetMeta(
        info: info,
        category: shelfCategoryFor(
          sourceId: source.id,
          contentMode: info.contentMode,
          watchRole: info.watchRole,
          videoLayout: info.videoLayout,
          contentType: info.contentType,
        ),
        safety: shelfSafetyFor(
          sourceId: source.id,
          watchRole: info.watchRole,
          exposure: info.exposure,
          videoLayout: info.videoLayout,
          contentType: info.contentType,
        ),
        isUnderMaintenance: loader?.isUnderMaintenance(source.id) ?? false,
        isDisabled:
            !info.isEnabled ||
            disabledSourceIds.contains(source.id) ||
            (loader?.isDisabled(source.id) ?? false),
      );
    }

    showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      backgroundColor: colorScheme.surfaceContainer,
      elevation: 8,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);

        Widget buildSheetBody({
          required bool liveCombinedSelected,
          required WatchRole? liveActiveRole,
          required bool liveAdultUnlocked,
        }) {
          final activeSource = state.activeSource;
          final activeMeta = activeSource == null
              ? null
              : metaBySourceId[activeSource.id];
          final activeSourceInfo = activeMeta?.info;
          final isActiveSourceDisabled = activeMeta?.isDisabled ?? false;

          return StatefulBuilder(
            builder: (statefulContext, setSheetState) {
              final normalizedQuery = searchQuery.trim().toLowerCase();
              final effectiveSafetyFilter =
                  (!liveAdultUnlocked &&
                      (safetyFilter == SourceSafety.adult ||
                          safetyFilter == SourceSafety.mixed))
                  ? null
                  : safetyFilter;
              final filteredSources = state.availableSources.where((source) {
                if (watchHub != null) {
                  // Central gate: adult lock first, then the role shelf.
                  if (!watchHub.canAccessSource(source.id)) return false;
                  if (!watchHub.matchesActiveRole(source.id)) return false;
                }
                final meta = metaBySourceId[source.id];
                if (modeFilter != null && meta?.category != modeFilter) {
                  return false;
                }
                if (effectiveSafetyFilter != null &&
                    meta?.safety != effectiveSafetyFilter) {
                  return false;
                }
                if (normalizedQuery.isEmpty) return true;

                final name = source.displayName.toLowerCase();
                final id = source.id.toLowerCase();
                return name.contains(normalizedQuery) ||
                    id.contains(normalizedQuery);
              }).toList();

              int compareSources(dynamic a, dynamic b) {
                final metaA = metaBySourceId[a.id];
                final metaB = metaBySourceId[b.id];
                final blockedA =
                    (metaA?.isUnderMaintenance ?? false) ||
                    (metaA?.isDisabled ?? false);
                final blockedB =
                    (metaB?.isUnderMaintenance ?? false) ||
                    (metaB?.isDisabled ?? false);
                if (blockedA != blockedB) return blockedA ? 1 : -1;

                final activeA =
                    !liveCombinedSelected && a.id == state.activeSource?.id;
                final activeB =
                    !liveCombinedSelected && b.id == state.activeSource?.id;
                if (activeA != activeB) return activeA ? -1 : 1;

                return (a.displayName as String).toLowerCase().compareTo(
                  (b.displayName as String).toLowerCase(),
                );
              }

              final showGrouped =
                  modeFilter == null &&
                  effectiveSafetyFilter == null &&
                  normalizedQuery.isEmpty;
              final showPinnedSemua =
                  combinedCubit != null &&
                  normalizedQuery.isEmpty &&
                  liveActiveRole == null &&
                  modeFilter == null &&
                  effectiveSafetyFilter == null;

              final entries = <_SourceSheetEntry>[];
              if (showGrouped) {
                const groupOrder = <SourceShelfCategory>[
                  SourceShelfCategory.movie,
                  SourceShelfCategory.hybrid,
                  SourceShelfCategory.komik,
                ];
                for (final group in groupOrder) {
                  final groupItems =
                      filteredSources
                          .where(
                            (source) =>
                                metaBySourceId[source.id]?.category == group,
                          )
                          .toList()
                        ..sort(compareSources);
                  if (groupItems.isEmpty) continue;
                  entries.add(
                    _SourceSheetHeaderEntry(
                      label: _groupHeaderLabel(l10n, group),
                      count: groupItems.length,
                    ),
                  );
                  for (final source in groupItems) {
                    entries.add(
                      _SourceSheetItemEntry(
                        source: source,
                        meta: metaBySourceId[source.id]!,
                      ),
                    );
                  }
                }
              } else {
                filteredSources.sort(compareSources);
                for (final source in filteredSources) {
                  entries.add(
                    _SourceSheetItemEntry(
                      source: source,
                      meta: metaBySourceId[source.id]!,
                    ),
                  );
                }
              }

              final bottomInset = MediaQuery.of(sheetContext).viewInsets.bottom;

              return AnimatedPadding(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                padding: EdgeInsets.only(bottom: bottomInset),
                child: SafeArea(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          (MediaQuery.of(sheetContext).size.height -
                              bottomInset) *
                          0.78,
                    ),
                    child: CustomScrollView(
                      shrinkWrap: true,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverToBoxAdapter(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(height: 10),
                              Container(
                                width: 44,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: colorScheme.outline.withValues(
                                    alpha: 0.4,
                                  ),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  6,
                                  16,
                                  8,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(6),
                                          decoration: BoxDecoration(
                                            color: colorScheme.primary
                                                .withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(
                                              DesignTokens.radiusMd,
                                            ),
                                          ),
                                          child: Icon(
                                            Icons.hub_outlined,
                                            size: 16,
                                            color: colorScheme.primary,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            l10n.sourceSelectorSelectSource,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyleConst.headingSmall
                                                .copyWith(
                                                  color: colorScheme.onSurface,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      l10n.sourceSelectorDescription,
                                      style: TextStyleConst.bodySmall.copyWith(
                                        color: colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.9),
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: colorScheme
                                            .surfaceContainerHighest
                                            .withValues(alpha: 0.45),
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                          color: colorScheme.outline.withValues(
                                            alpha: 0.2,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: colorScheme
                                                  .surfaceContainerHighest,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: liveCombinedSelected
                                                ? Icon(
                                                    Icons.hub_outlined,
                                                    size: 20,
                                                    color: colorScheme.primary,
                                                  )
                                                : _buildSourceIconWidget(
                                                    iconPath:
                                                        activeSource?.iconPath,
                                                    color: colorScheme.primary,
                                                  ),
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  liveCombinedSelected
                                                      ? 'Semua'
                                                      : (activeSource
                                                                ?.displayName ??
                                                            l10n.sourceSelectorNoSourceSelected),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyleConst
                                                      .bodyMedium
                                                      .copyWith(
                                                        color: colorScheme
                                                            .onSurface,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  liveCombinedSelected
                                                      ? 'List kombinasi semua source'
                                                      : (activeSourceInfo ==
                                                                null
                                                            ? l10n.sourceSelectorActiveSource
                                                            : '${activeSourceInfo.idWithVersion} • ${l10n.sourceSelectorActiveSource}${isActiveSourceDisabled ? ' • Disabled' : ''}'),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyleConst
                                                      .bodySmall
                                                      .copyWith(
                                                        color:
                                                            isActiveSourceDisabled
                                                            ? colorScheme.error
                                                            : colorScheme
                                                                  .onSurfaceVariant,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          Icon(
                                            Icons.check_circle_rounded,
                                            size: 20,
                                            color: colorScheme.primary,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    TextField(
                                      onChanged: (value) {
                                        setSheetState(() {
                                          searchQuery = value;
                                        });
                                      },
                                      style: TextStyleConst.bodyMedium.copyWith(
                                        color: colorScheme.onSurface,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: l10n.sourceSelectorSearchHint,
                                        prefixIcon: Icon(
                                          Icons.search_rounded,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                        filled: true,
                                        fillColor: colorScheme.surface,
                                        isDense: true,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 10,
                                            ),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            DesignTokens.radiusLg,
                                          ),
                                          borderSide: BorderSide.none,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(
                                      height: DesignTokens.spaceSm,
                                    ),
                                    _buildFilterChipBar(
                                      theme: theme,
                                      l10n: l10n,
                                      modeFilter: modeFilter,
                                      safetyFilter: effectiveSafetyFilter,
                                      isAdultUnlocked: liveAdultUnlocked,
                                      onModeChanged: (next) {
                                        setSheetState(() {
                                          modeFilter = next;
                                        });
                                      },
                                      onSafetyChanged: (next) {
                                        setSheetState(() {
                                          safetyFilter = safetyFilter == next
                                              ? null
                                              : next;
                                        });
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              const Divider(height: 1),
                            ],
                          ),
                        ),
                        // Combined Home is a reading-mode shelf: hidden while
                        // a single watch role is active (the mode is released
                        // by WatchHubCubit.setActiveRole via onEnterSingleRole).
                        if (showPinnedSemua)
                          SliverPersistentHeader(
                            pinned: true,
                            delegate: _PinnedSemuaHeaderDelegate(
                              height: _pinnedSemuaHeight(sheetContext),
                              backgroundColor: colorScheme.surfaceContainer,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  12,
                                  0,
                                ),
                                child: _buildSemuaItem(
                                  context: sheetContext,
                                  colorScheme: colorScheme,
                                  activeLabel: l10n.sourceSelectorActiveBadge,
                                  isActive: liveCombinedSelected,
                                  onTap: () =>
                                      Navigator.of(sheetContext)
                                          .pop(CombinedHomeCubit.combinedId),
                                ),
                              ),
                            ),
                          ),
                        if (entries.isEmpty)
                          SliverToBoxAdapter(
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  l10n.sourceSelectorNoResults,
                                  textAlign: TextAlign.center,
                                  style: TextStyleConst.bodyMedium.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                            sliver: SliverList.builder(
                              itemCount: entries.length,
                              itemBuilder: (context, index) {
                                final entry = entries[index];
                                if (entry is _SourceSheetHeaderEntry) {
                                  return _buildGroupHeader(
                                    colorScheme: colorScheme,
                                    label: entry.label,
                                    count: entry.count,
                                  );
                                }
                                final item = entry as _SourceSheetItemEntry;
                                final source = item.source;
                                final meta = item.meta;
                                final isActive =
                                    !liveCombinedSelected &&
                                    source.id == state.activeSource?.id;

                                return _buildSourceSheetItem(
                                  context: sheetContext,
                                  theme: theme,
                                  l10n: l10n,
                                  source: source,
                                  meta: meta,
                                  isActive: isActive,
                                  onTap:
                                      (meta.isUnderMaintenance ||
                                          meta.isDisabled)
                                      ? null
                                      : () =>
                                            Navigator.of(sheetContext)
                                                .pop(source.id),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        }

        Widget wrapWithCombined(
          BuildContext ctx,
          WatchRole? liveRole,
          bool liveAdultUnlocked,
        ) {
          if (combinedCubit == null) {
            return buildSheetBody(
              liveCombinedSelected: false,
              liveActiveRole: liveRole,
              liveAdultUnlocked: liveAdultUnlocked,
            );
          }
          return BlocBuilder<CombinedHomeCubit, CombinedHomeState>(
            bloc: combinedCubit,
            buildWhen: (prev, curr) =>
                prev.isCombinedSelected != curr.isCombinedSelected,
            builder: (_, combinedState) => buildSheetBody(
              liveCombinedSelected: combinedState.isCombinedSelected,
              liveActiveRole: liveRole,
              liveAdultUnlocked: liveAdultUnlocked,
            ),
          );
        }

        if (watchHub == null) {
          return wrapWithCombined(sheetContext, activeRole, isAdultUnlocked);
        }
        return BlocBuilder<WatchHubCubit, WatchHubState>(
          bloc: watchHub,
          buildWhen: (prev, curr) =>
              prev.activeRole != curr.activeRole ||
              prev.isAdultUnlocked != curr.isAdultUnlocked,
          builder: (ctx, hubState) => wrapWithCombined(
            ctx,
            hubState.activeRole,
            hubState.isAdultUnlocked,
          ),
        );
      },
    ).then((selectedId) {
      if (selectedId != null && context.mounted) {
        if (selectedId == CombinedHomeCubit.combinedId) {
          // Recheck current role gate before entering combined mode.
          if (watchHub == null || watchHub.state.activeRole == null) {
            combinedCubit?.enterCombined();
          }
        } else {
          // Recheck live access, role, maintenance, and disabled gates.
          if (watchHub != null &&
              (!watchHub.canAccessSource(selectedId) ||
                  !watchHub.matchesActiveRole(selectedId))) {
            return;
          }
          final meta = metaBySourceId[selectedId];
          final liveDisabledIds =
              installerCubit?.state.disabledSourceIds ?? disabledSourceIds;
          final liveInfo = resolveSourceConfigDisplayInfo(
            remoteConfigService: remoteConfig,
            sourceId: selectedId,
          );
          final stillBlocked =
              (meta?.isUnderMaintenance ?? false) ||
              (meta?.isDisabled ?? false) ||
              !liveInfo.isEnabled ||
              liveDisabledIds.contains(selectedId) ||
              (loader?.isUnderMaintenance(selectedId) ?? false) ||
              (loader?.isDisabled(selectedId) ?? false);
          if (stillBlocked) return;

          combinedCubit?.exitCombined();
          final sourceCubit = context.read<SourceCubit>();
          if (selectedId != sourceCubit.state.activeSource?.id) {
            sourceCubit.switchSource(selectedId);
          }
        }
      }
    });
  }

  // "Semua" row: enters the Home combined list (UI-only option, never a
  // virtual source in the registry).
  Widget _buildSemuaItem({
    required BuildContext context,
    required ColorScheme colorScheme,
    required String activeLabel,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isActive
                  ? colorScheme.primary.withValues(alpha: 0.1)
                  : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isActive
                    ? colorScheme.primary.withValues(alpha: 0.45)
                    : colorScheme.outline.withValues(alpha: 0.14),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.hub_outlined,
                    size: 20,
                    color: isActive
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Semua',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyleConst.bodyMedium.copyWith(
                                fontWeight: isActive
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: isActive
                                    ? colorScheme.primary
                                    : colorScheme.onSurface,
                              ),
                            ),
                          ),
                          if (isActive) ...[
                            const SizedBox(width: DesignTokens.spaceXs + 2),
                            Text(
                              activeLabel,
                              style: TextStyleConst.labelSmall.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'List kombinasi semua source',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyleConst.bodySmall.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isActive)
                  Icon(
                    Icons.check_circle_rounded,
                    size: 22,
                    color: colorScheme.primary,
                  )
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 22,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilterChipBar({
    required ThemeData theme,
    required AppLocalizations l10n,
    required SourceShelfCategory? modeFilter,
    required SourceSafety? safetyFilter,
    required bool isAdultUnlocked,
    required ValueChanged<SourceShelfCategory?> onModeChanged,
    required ValueChanged<SourceSafety?> onSafetyChanged,
  }) {
    final cs = theme.colorScheme;

    Widget chip({
      required String label,
      required bool selected,
      required VoidCallback onTap,
      _BadgeColors? selectedColors,
    }) {
      final fallbackColors = _aaBadgeColors(theme, cs.primary);
      final activeColors = selectedColors ?? fallbackColors;
      final bg = selected ? activeColors.background : cs.surface;
      final fg = selected
          ? activeColors.foreground
          : _readableOnSolid(theme, cs.onSurfaceVariant, cs.surface);
      final border = selected
          ? activeColors.border
          : cs.outline.withValues(alpha: 0.25);
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceMd,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
              border: Border.all(color: border),
            ),
            child: Text(
              label,
              style: TextStyleConst.labelSmall.copyWith(
                color: fg,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      );
    }

    Widget safetyChip(SourceSafety safety, String label) {
      final colors = _safetyBadgeColors(theme, safety);
      return chip(
        label: label,
        selected: safetyFilter == safety,
        selectedColors: colors,
        onTap: () => onSafetyChanged(safety),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip(
            label: l10n.all,
            selected: modeFilter == null,
            onTap: () => onModeChanged(null),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          chip(
            label: l10n.sourceSelectorFilterManga,
            selected: modeFilter == SourceShelfCategory.komik,
            onTap: () => onModeChanged(
              modeFilter == SourceShelfCategory.komik
                  ? null
                  : SourceShelfCategory.komik,
            ),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          chip(
            label: l10n.sourceCategoryMovie,
            selected: modeFilter == SourceShelfCategory.movie,
            onTap: () => onModeChanged(
              modeFilter == SourceShelfCategory.movie
                  ? null
                  : SourceShelfCategory.movie,
            ),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          chip(
            label: l10n.sourceCategoryHybrid,
            selected: modeFilter == SourceShelfCategory.hybrid,
            onTap: () => onModeChanged(
              modeFilter == SourceShelfCategory.hybrid
                  ? null
                  : SourceShelfCategory.hybrid,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceSm,
            ),
            child: Container(
              width: 1,
              height: 18,
              color: cs.outline.withValues(alpha: 0.25),
            ),
          ),
          safetyChip(SourceSafety.sfw, l10n.sourceSafetySfw),
          if (isAdultUnlocked) ...[
            const SizedBox(width: DesignTokens.spaceXs + 2),
            safetyChip(SourceSafety.mixed, l10n.sourceSelectorFilterMixed),
            const SizedBox(width: DesignTokens.spaceXs + 2),
            safetyChip(SourceSafety.adult, l10n.sourceSelectorFilterAdult),
          ],
        ],
      ),
    );
  }

  String _groupHeaderLabel(
    AppLocalizations l10n,
    SourceShelfCategory category,
  ) => switch (category) {
    SourceShelfCategory.movie => l10n.sourceSelectorGroupStream,
    SourceShelfCategory.hybrid => l10n.sourceSelectorGroupHybrid,
    SourceShelfCategory.komik => l10n.sourceSelectorGroupManga,
  };

  Widget _buildGroupHeader({
    required ColorScheme colorScheme,
    required String label,
    required int count,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyleConst.labelSmall.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(width: DesignTokens.spaceXs + 2),
          Text(
            '($count)',
            style: TextStyleConst.labelSmall.copyWith(
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pillBadge({
    required String label,
    required Color background,
    required Color foreground,
    Color? borderColor,
    IconData? icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(DesignTokens.radiusSm),
        border: borderColor == null ? null : Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: foreground),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyleConst.labelSmall.copyWith(
              color: foreground,
              fontWeight: FontWeight.w700,
              fontSize: 10,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }

  static double _contrastRatio(Color a, Color b) {
    final l1 = a.computeLuminance();
    final l2 = b.computeLuminance();
    final lighter = l1 > l2 ? l1 : l2;
    final darker = l1 > l2 ? l2 : l1;
    return (lighter + 0.05) / (darker + 0.05);
  }

  static double _pinnedSemuaHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final line1 = scaler.scale(TextStyleConst.bodyMedium.fontSize ?? 14) * 1.45;
    final line2 = scaler.scale(TextStyleConst.bodySmall.fontSize ?? 12) * 1.45;
    // outer top (10) + inner bottom (10) + card vertical pad (20) + gap (4) +
    // border (2) + safety buffer (6).
    return 52 + line1 + line2;
  }

  /// Ensures [fg] meets >= 4.5:1 contrast against solid [bg] on all themes
  /// (including the monochrome light Note theme).
  Color _readableOnSolid(ThemeData theme, Color fg, Color bg) {
    if (_contrastRatio(fg, bg) >= 4.5) return fg;
    final isDark = theme.brightness == Brightness.dark;
    final adjustTarget = isDark ? Colors.white : Colors.black;
    for (var step = 1; step <= 10; step++) {
      final candidate = Color.alphaBlend(
        adjustTarget.withValues(alpha: step * 0.1),
        fg,
      );
      if (_contrastRatio(candidate, bg) >= 4.5) return candidate;
    }
    return adjustTarget;
  }

  /// Derives pill background, AA-contrast foreground (>= 4.5:1 against the
  /// composited tint over [backdrop]), and border colors.
  _BadgeColors _aaBadgeColors(ThemeData theme, Color base, {Color? backdrop}) {
    final isDark = theme.brightness == Brightness.dark;
    final tintAlpha = isDark ? 0.18 : 0.14;
    final bg = base.withValues(alpha: tintAlpha);
    final effectiveBackdrop = backdrop ?? theme.colorScheme.surfaceContainer;
    final effectiveBg = Color.alphaBlend(bg, effectiveBackdrop);
    final adjustTarget = isDark ? Colors.white : Colors.black;
    var fg = base;
    for (var step = 1; step <= 10; step++) {
      if (_contrastRatio(fg, effectiveBg) >= 4.5) break;
      fg = Color.alphaBlend(adjustTarget.withValues(alpha: step * 0.09), base);
    }
    if (_contrastRatio(fg, effectiveBg) < 4.5) {
      fg = isDark ? Colors.white : Colors.black;
    }
    return _BadgeColors(
      background: bg,
      foreground: fg,
      border: base.withValues(alpha: 0.4),
    );
  }

  _BadgeColors _safetyBadgeColors(
    ThemeData theme,
    SourceSafety safety, {
    Color? backdrop,
  }) {
    final base = switch (safety) {
      SourceSafety.sfw => AppColors.success,
      SourceSafety.mixed => AppColors.warning,
      SourceSafety.adult => theme.colorScheme.error,
    };
    return _aaBadgeColors(theme, base, backdrop: backdrop);
  }

  String _categoryPillLabel(
    AppLocalizations l10n,
    SourceShelfCategory category,
  ) => switch (category) {
    SourceShelfCategory.komik => l10n.sourceCategoryKomik.toUpperCase(),
    SourceShelfCategory.hybrid => l10n.sourceCategoryHybrid.toUpperCase(),
    SourceShelfCategory.movie => l10n.sourceCategoryMovie.toUpperCase(),
  };

  String _safetyPillLabel(SourceSafety safety) => switch (safety) {
    SourceSafety.sfw => 'SFW',
    SourceSafety.mixed => 'MIX',
    SourceSafety.adult => '18+',
  };

  Widget _buildSourceSheetItem({
    required BuildContext context,
    required ThemeData theme,
    required AppLocalizations l10n,
    required dynamic source,
    required _SourceSheetMeta meta,
    required bool isActive,
    required VoidCallback? onTap,
  }) {
    final colorScheme = theme.colorScheme;
    final isUnderMaintenance = meta.isUnderMaintenance;
    final isDisabled = meta.isDisabled;
    final sourceInfo = meta.info;
    final isBlocked = isUnderMaintenance || isDisabled;
    final titleColor = isBlocked
        ? colorScheme.error
        : (isActive ? colorScheme.primary : colorScheme.onSurface);
    final rowFill = isActive
        ? colorScheme.primary.withValues(alpha: 0.1)
        : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35);
    final rowBackdrop = Color.alphaBlend(rowFill, colorScheme.surfaceContainer);
    final safetyColors = _safetyBadgeColors(
      theme,
      meta.safety,
      backdrop: rowBackdrop,
    );
    final categoryColors = _aaBadgeColors(
      theme,
      colorScheme.primary,
      backdrop: rowBackdrop,
    );
    final cfColors = _aaBadgeColors(
      theme,
      colorScheme.secondary,
      backdrop: rowBackdrop,
    );
    final errorColors = _aaBadgeColors(
      theme,
      colorScheme.error,
      backdrop: rowBackdrop,
    );
    final neutralPillFg = _readableOnSolid(
      theme,
      colorScheme.onSurfaceVariant,
      colorScheme.surfaceContainerHighest,
    );
    final visibleLanguages = sourceInfo.languages
        .take(2)
        .map((code) => code.toUpperCase())
        .toList();
    final extraLanguageCount = sourceInfo.languages.length - 2;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isActive
                  ? colorScheme.primary.withValues(alpha: 0.1)
                  : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isActive
                    ? colorScheme.primary.withValues(alpha: 0.45)
                    : colorScheme.outline.withValues(alpha: 0.14),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: _buildSourceIconWidget(
                    iconPath: source.iconPath,
                    color: isActive
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              source.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyleConst.bodyMedium.copyWith(
                                fontWeight: isActive
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: titleColor,
                              ),
                            ),
                          ),
                          if (isActive && !isBlocked) ...[
                            const SizedBox(width: DesignTokens.spaceXs + 2),
                            Text(
                              l10n.sourceSelectorActiveBadge,
                              style: TextStyleConst.labelSmall.copyWith(
                                color: colorScheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: DesignTokens.spaceXs),
                      Wrap(
                        spacing: DesignTokens.spaceXs,
                        runSpacing: DesignTokens.spaceXs,
                        children: [
                          _pillBadge(
                            label: _categoryPillLabel(l10n, meta.category),
                            background: categoryColors.background,
                            foreground: categoryColors.foreground,
                          ),
                          _pillBadge(
                            label: _safetyPillLabel(meta.safety),
                            background: safetyColors.background,
                            foreground: safetyColors.foreground,
                            borderColor: safetyColors.border,
                          ),
                          for (final lang in visibleLanguages)
                            _pillBadge(
                              label: lang,
                              background: colorScheme.surfaceContainerHighest,
                              foreground: neutralPillFg,
                            ),
                          if (extraLanguageCount > 0)
                            _pillBadge(
                              label: '+$extraLanguageCount',
                              background: colorScheme.surfaceContainerHighest,
                              foreground: neutralPillFg,
                            ),
                          if (sourceInfo.requiresBypass)
                            _pillBadge(
                              label: 'CF',
                              background: cfColors.background,
                              foreground: cfColors.foreground,
                            ),
                          if (isUnderMaintenance)
                            _pillBadge(
                              label: l10n.sourceSelectorUnderMaintenance,
                              icon: Icons.warning_amber_rounded,
                              background: errorColors.background,
                              foreground: errorColors.foreground,
                              borderColor: errorColors.border,
                            )
                          else if (isDisabled)
                            _pillBadge(
                              label: 'Disabled',
                              icon: Icons.block_rounded,
                              background: errorColors.background,
                              foreground: errorColors.foreground,
                              borderColor: errorColors.border,
                            ),
                        ],
                      ),
                      const SizedBox(height: DesignTokens.spaceXs),
                      Text(
                        sourceInfo.idWithVersion,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyleConst.bodySmall.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: DesignTokens.spaceXs),
                if (isUnderMaintenance)
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 20,
                    color: colorScheme.error,
                  )
                else if (isDisabled)
                  Icon(Icons.block_rounded, size: 20, color: colorScheme.error)
                else if (isActive)
                  Icon(
                    Icons.check_circle_rounded,
                    size: 22,
                    color: colorScheme.primary,
                  )
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 22,
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSourceIconWidget({
    required String? iconPath,
    required Color color,
  }) {
    if (iconPath == null || iconPath.isEmpty) {
      return Icon(Icons.dns_rounded, size: 20, color: color);
    }

    final iconUri = Uri.tryParse(iconPath);
    final isRemote =
        iconUri != null &&
        (iconUri.scheme == 'http' || iconUri.scheme == 'https');
    final isFileUri = iconUri?.scheme == 'file';
    final isAbsoluteLocalPath = iconPath.startsWith('/');

    if (isFileUri || isAbsoluteLocalPath) {
      final resolvedPath = isFileUri ? iconUri!.toFilePath() : iconPath;
      return Image.file(
        File(resolvedPath),
        width: 20,
        height: 20,
        errorBuilder: (context, error, stackTrace) {
          return Icon(Icons.dns_rounded, size: 20, color: color);
        },
      );
    }

    if (isRemote) {
      return Image.network(
        iconPath,
        width: 20,
        height: 20,
        errorBuilder: (context, error, stackTrace) {
          return Icon(Icons.dns_rounded, size: 20, color: color);
        },
      );
    }

    return Image.asset(
      iconPath,
      width: 20,
      height: 20,
      errorBuilder: (context, error, stackTrace) {
        return Icon(Icons.dns_rounded, size: 20, color: color);
      },
    );
  }
}

class _SourceSheetMeta {
  const _SourceSheetMeta({
    required this.info,
    required this.category,
    required this.safety,
    required this.isUnderMaintenance,
    required this.isDisabled,
  });

  final SourceConfigDisplayInfo info;
  final SourceShelfCategory category;
  final SourceSafety safety;
  final bool isUnderMaintenance;
  final bool isDisabled;
}

class _BadgeColors {
  const _BadgeColors({
    required this.background,
    required this.foreground,
    required this.border,
  });

  final Color background;
  final Color foreground;
  final Color border;
}

sealed class _SourceSheetEntry {
  const _SourceSheetEntry();
}

final class _SourceSheetHeaderEntry extends _SourceSheetEntry {
  const _SourceSheetHeaderEntry({required this.label, required this.count});

  final String label;
  final int count;
}

final class _SourceSheetItemEntry extends _SourceSheetEntry {
  const _SourceSheetItemEntry({required this.source, required this.meta});

  final dynamic source;
  final _SourceSheetMeta meta;
}

class _PinnedSemuaHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _PinnedSemuaHeaderDelegate({
    required this.height,
    required this.backgroundColor,
    required this.child,
  });

  final double height;
  final Color backgroundColor;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return ColoredBox(color: backgroundColor, child: child);
  }

  @override
  bool shouldRebuild(covariant _PinnedSemuaHeaderDelegate oldDelegate) {
    return oldDelegate.height != height ||
        oldDelegate.backgroundColor != backgroundColor ||
        oldDelegate.child != child;
  }
}
