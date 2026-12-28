part of 'settings_screen.dart';

SourceInstallerService _resolveInstaller(
  BuildContext context, [
  SourceInstallerService? service,
]) {
  if (service != null) return service;
  try {
    return context.read<SourceInstallerService>();
  } catch (_) {
    throw StateError(
      'SourceInstallerService is not available in the widget tree. '
      'Provide it via BlocProvider/RepositoryProvider, or pass it explicitly.',
    );
  }
}

SourceInstallerCubit? _resolveOptionalInstallerCubit(
  BuildContext context, [
  SourceInstallerCubit? cubit,
]) {
  if (cubit != null) return cubit;
  try {
    return context.read<SourceInstallerCubit>();
  } catch (_) {
    return null;
  }
}

bool _resolveShowNsfwContent(BuildContext context) {
  try {
    final settingsState = context.read<SettingsCubit>().state;
    if (settingsState is SettingsLoaded) {
      return settingsState.preferences.showNsfwContent;
    }
  } catch (_) {
    // Minimal test trees without SettingsCubit default to allowing all chips.
  }
  return true;
}

Widget _buildSourceInstallCard(
  ThemeData theme,
  AppLocalizations l10n,
  BuildContext context, {
  SourceInstallerService? service,
  SourceInstallerCubit? installerCubit,
}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      buildSettingsSectionHeader(
        Icons.download_outlined,
        l10n.availableSources,
        theme,
      ),
      const SizedBox(height: DesignTokens.spaceMd),
      buildSettingsCard([
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: DesignTokens.spaceLg,
            vertical: DesignTokens.spaceXs,
          ),
          title: Text(
            l10n.settingsCustomSourceTitle,
            style: TextStyleConst.bodyLarge.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
          subtitle: Text(
            l10n.settingsCustomSourceSubtitle,
            style: TextStyleConst.bodySmall.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            DesignTokens.spaceLg,
            0,
            DesignTokens.spaceLg,
            DesignTokens.spaceMd,
          ),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _installSourceFromLink(
                    context,
                    service: service,
                    installerCubit: installerCubit,
                  ),
                  icon: const Icon(Icons.link),
                  label: Text(l10n.settingsAddViaLink),
                ),
              ),
              const SizedBox(width: DesignTokens.spaceMd),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _installSourceFromZip(
                    context,
                    service: service,
                    installerCubit: installerCubit,
                  ),
                  icon: const Icon(Icons.folder_zip_outlined),
                  label: Text(l10n.settingsImportZip),
                ),
              ),
            ],
          ),
        ),
      ], theme),
    ],
  );
}

/// Memoized filter/sort result for the installed-sources rows. Keyed by
/// identity of the source list + updates map + installed-versions map,
/// the source refresh revision, the last update-check time, and the
/// search query, so health-status ticks and unrelated rebuilds reuse the
/// ranked rows while any ranking-relevant change (new source list,
/// finished update, fresh candidate versions) recomputes them.
class _InstalledRowsMemo {
  Object? sourcesKey;
  Object? updatesKey;
  Object? installedVersionsKey;
  Object? disabledSourceIdsKey;
  int? refreshRevisionKey;
  int? candidateRevisionKey;
  DateTime? lastCheckedKey;
  String? query;
  List<({ContentSource source, SourceVersionStatus status})>? ranked;
}

Widget _buildInstalledSliverList(
  ThemeData theme,
  AppLocalizations l10n,
  BuildContext context,
  Map<String, SourceHealthStatus> healthStatuses,
  VoidCallback runHealthCheck,
  String searchQuery, {
  SourceInstallerService? service,
  SourceInstallerCubit? installerCubit,
  required _InstalledRowsMemo rowsMemo,
  // Stable screen-level context (the manager State's element). Virtualized
  // row contexts are disposed when rows scroll off-screen, so async
  // flows launched from rows must never capture them for post-await work
  // (dialogs are fine at tap time; refresh/messenger must use this).
  required BuildContext screenContext,
}) {
  final installer = _resolveInstaller(context, service);
  final cubit = _resolveOptionalInstallerCubit(context, installerCubit);

  Widget buildWithInstallerState(SourceInstallerState installerState) {
    return BlocBuilder<SourceCubit, SourceState>(
      buildWhen: (previous, current) =>
          !identical(previous.availableSources, current.availableSources) ||
          previous.activeSource?.id != current.activeSource?.id ||
          previous.refreshRevision != current.refreshRevision,
      builder: (context, srcState) {
        List<({ContentSource source, SourceVersionStatus status})>
        rankedRows() {
          if (identical(rowsMemo.sourcesKey, srcState.availableSources) &&
              identical(rowsMemo.updatesKey, installerState.availableUpdates) &&
              identical(
                rowsMemo.installedVersionsKey,
                installerState.installedVersions,
              ) &&
              identical(
                rowsMemo.disabledSourceIdsKey,
                installerState.disabledSourceIds,
              ) &&
              rowsMemo.refreshRevisionKey == srcState.refreshRevision &&
              rowsMemo.candidateRevisionKey ==
                  installer.candidateVersionRevision &&
              rowsMemo.lastCheckedKey == installerState.lastCheckedAt &&
              rowsMemo.query == searchQuery &&
              rowsMemo.ranked != null) {
            return rowsMemo.ranked!;
          }
          final filteredSources = srcState.availableSources
              .where((s) {
                if (searchQuery.isEmpty) return true;
                final q = searchQuery.toLowerCase();
                return s.displayName.toLowerCase().contains(q) ||
                    s.id.toLowerCase().contains(q);
              })
              .toList(growable: false);
          final ranked = installer.sortSourcesUpdateFirst(
            filteredSources,
            (source) => source.id,
          );
          rowsMemo
            ..sourcesKey = srcState.availableSources
            ..updatesKey = installerState.availableUpdates
            ..installedVersionsKey = installerState.installedVersions
            ..disabledSourceIdsKey = installerState.disabledSourceIds
            ..refreshRevisionKey = srcState.refreshRevision
            ..candidateRevisionKey = installer.candidateVersionRevision
            ..lastCheckedKey = installerState.lastCheckedAt
            ..query = searchQuery
            ..ranked = ranked;
          return ranked;
        }

        final ranked = rankedRows();
        final reachableCount = ranked
            .where(
              (r) =>
                  healthStatuses[r.source.id] == SourceHealthStatus.reachable,
            )
            .length;
        final compatibleUpdates = installerState.compatibleUpdates
            .where((c) => installer.resolveDisplayInfo(c.entry.id).isEnabled)
            .toList(growable: false);

        Widget buildHeaderCard() {
          return buildSettingsCard([
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: DesignTokens.spaceLg,
                vertical: DesignTokens.spaceXs,
              ),
              title: Text(
                l10n.sourceSelectorSelectSource,
                style: TextStyleConst.bodyLarge.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurface,
                ),
              ),
              subtitle: Text(
                l10n.nSourcesInstalled(srcState.availableSources.length),
                style: TextStyleConst.bodySmall.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (ranked.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  DesignTokens.spaceLg,
                  0,
                  DesignTokens.spaceLg,
                  DesignTokens.spaceSm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.sourcesReachableCount(
                              reachableCount,
                              ranked.length,
                            ),
                            style: TextStyleConst.bodySmall.copyWith(
                              color: reachableCount == ranked.length
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.error,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: runHealthCheck,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: Text(l10n.checkAll),
                          style: TextButton.styleFrom(
                            foregroundColor: theme.colorScheme.primary,
                            padding: const EdgeInsets.symmetric(
                              horizontal: DesignTokens.spaceSm,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                        if (cubit != null) ...[
                          const SizedBox(width: DesignTokens.spaceXs),
                          TextButton.icon(
                            onPressed: installerState.isCheckingUpdates
                                ? null
                                : () =>
                                      _handleCheckUpdates(screenContext, cubit),
                            icon: installerState.isCheckingUpdates
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.system_update_alt, size: 18),
                            label: Text(
                              installerState.isCheckingUpdates
                                  ? l10n.sourceCheckingUpdates
                                  : l10n.sourceCheckUpdates,
                            ),
                            style: TextButton.styleFrom(
                              foregroundColor: theme.colorScheme.primary,
                              padding: const EdgeInsets.symmetric(
                                horizontal: DesignTokens.spaceSm,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (cubit != null && compatibleUpdates.length >= 2) ...[
                      const SizedBox(height: DesignTokens.spaceSm),
                      _buildUpdateAllBanner(
                        context: screenContext,
                        theme: theme,
                        l10n: l10n,
                        cubit: cubit,
                        installer: installer,
                        updates: compatibleUpdates,
                        isBusy: installerState.isBatchOperating,
                      ),
                    ],
                  ],
                ),
              ),
            if (ranked.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  DesignTokens.spaceLg,
                  DesignTokens.spaceXs,
                  DesignTokens.spaceLg,
                  DesignTokens.spaceLg,
                ),
                child: Column(
                  children: [
                    KuroMascot(
                      mood: searchQuery.isNotEmpty
                          ? KuroMood.cry
                          : KuroMood.waiting,
                      size: 96,
                    ),
                    const SizedBox(height: DesignTokens.spaceSm),
                    Text(
                      searchQuery.isNotEmpty
                          ? l10n.sourceSelectorNoResults
                          : l10n.sourceSelectorNoSourceSelected,
                      textAlign: TextAlign.center,
                      style: TextStyleConst.bodySmall.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ], theme);
        }

        Widget buildSourceRow(int rowIndex) {
          final rankedRow = ranked[rowIndex];
          final source = rankedRow.source;
          final isActive = srcState.activeSource?.id == source.id;
          final canUninstall = source.id != 'nhentai';
          final health =
              healthStatuses[source.id] ?? SourceHealthStatus.unknown;
          final sourceInfo = installer.resolveDisplayInfo(source.id);
          final isDisabled =
              !sourceInfo.isEnabled ||
              installerState.disabledSourceIds.contains(source.id);
          final updateCandidate = installerState.availableUpdates[source.id];
          final installedVersion =
              installerState.installedVersions[source.id] ?? sourceInfo.version;
          final candidateVersion =
              updateCandidate?.entry.version ??
              installer.getCandidateVersion(source.id);
          final status = candidateVersion == null
              ? rankedRow.status
              : resolveSourceVersionStatus(
                  installedVersion: installedVersion,
                  candidateVersion: candidateVersion,
                );
          final hasUpdate = status == SourceVersionStatus.updateAvailable;
          final isCompatible =
              updateCandidate?.isCompatible ??
              installer.isCompatibleWithApp(
                updateCandidate?.entry.minAppVersion,
              );
          final isItemBusy = installerState.activeItemIds.contains(source.id);
          final description = sourceInfo.description;
          final subtitle = (description != null && description.isNotEmpty)
              ? '$description\n${sourceInfo.idWithVersion}'
              : sourceInfo.idWithVersion;
          final category = shelfCategoryFor(
            sourceId: source.id,
            contentMode: sourceInfo.contentMode,
            watchRole: sourceInfo.watchRole,
            videoLayout: sourceInfo.videoLayout,
            contentType: sourceInfo.contentType,
          );
          final safety = shelfSafetyFor(
            sourceId: source.id,
            watchRole: sourceInfo.watchRole,
            exposure: sourceInfo.exposure,
            videoLayout: sourceInfo.videoLayout,
            contentType: sourceInfo.contentType,
          );

          return Padding(
            key: ValueKey('installed-source-${source.id}'),
            padding: const EdgeInsets.only(bottom: DesignTokens.spaceSm),
            child: buildSettingsCard([
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: DesignTokens.spaceLg,
                  vertical: 2,
                ),
                leading: buildHealthDot(source, health, theme, l10n),
                title: Text(
                  source.displayName,
                  style: TextStyleConst.bodyMedium.copyWith(
                    fontWeight: FontWeight.w600,
                    color: isDisabled
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.onSurface,
                  ),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyleConst.bodySmall.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: DesignTokens.spaceXs),
                    _shelfBadgeRow(
                      context,
                      category: category,
                      safety: safety,
                      isDisabled: isDisabled,
                      requiresBypass: sourceInfo.requiresBypass,
                    ),
                    if (!isDisabled &&
                        hasUpdate &&
                        updateCandidate != null &&
                        cubit != null)
                      Padding(
                        padding: const EdgeInsets.only(
                          top: DesignTokens.spaceSm,
                        ),
                        child: _buildInstalledUpdateAction(
                          context: screenContext,
                          theme: theme,
                          l10n: l10n,
                          cubit: cubit,
                          installer: installer,
                          sourceId: source.id,
                          installedVersion:
                              installedVersion ??
                              updateCandidate.installedVersion,
                          candidate: updateCandidate,
                          isCompatible: isCompatible,
                          isBusy: isItemBusy,
                        ),
                      ),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isActive)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: DesignTokens.spaceSm,
                          vertical: DesignTokens.spaceXs,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.12,
                          ),
                          borderRadius: BorderRadius.circular(
                            DesignTokens.radiusMd,
                          ),
                        ),
                        child: Text(
                          l10n.sourceSelectorActiveSource,
                          style: TextStyleConst.bodySmall.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    if (canUninstall) ...[
                      if (isActive) const SizedBox(width: DesignTokens.spaceXs),
                      IconButton(
                        tooltip: l10n.uninstallSource,
                        onPressed: () => _confirmAndUninstallSource(
                          screenContext,
                          source.id,
                          service: installer,
                          installerCubit: cubit,
                        ),
                        icon: Icon(
                          Icons.delete_outline,
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ], theme),
          );
        }

        return SliverList.builder(
          itemCount: ranked.isEmpty ? 2 : ranked.length + 2,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: DesignTokens.spaceMd),
                child: _buildSourceInstallCard(
                  theme,
                  l10n,
                  screenContext,
                  service: service,
                  installerCubit: installerCubit,
                ),
              );
            }
            if (index == 1) {
              return Padding(
                padding: const EdgeInsets.only(bottom: DesignTokens.spaceSm),
                child: buildHeaderCard(),
              );
            }
            return buildSourceRow(index - 2);
          },
        );
      },
    );
  }

  if (cubit != null) {
    return BlocBuilder<SourceInstallerCubit, SourceInstallerState>(
      bloc: cubit,
      buildWhen: (previous, current) =>
          !identical(previous.availableUpdates, current.availableUpdates) ||
          !identical(previous.disabledSourceIds, current.disabledSourceIds) ||
          !identical(previous.installedVersions, current.installedVersions) ||
          !identical(previous.activeItemIds, current.activeItemIds) ||
          previous.isCheckingUpdates != current.isCheckingUpdates ||
          previous.isBatchOperating != current.isBatchOperating,
      builder: (context, installerState) =>
          buildWithInstallerState(installerState),
    );
  }
  return buildWithInstallerState(const SourceInstallerState());
}

Widget _buildUpdateAllBanner({
  required BuildContext context,
  required ThemeData theme,
  required AppLocalizations l10n,
  required SourceInstallerCubit cubit,
  required SourceInstallerService installer,
  required List<SourceUpdateCandidate> updates,
  required bool isBusy,
}) {
  return Container(
    padding: const EdgeInsets.symmetric(
      horizontal: DesignTokens.spaceMd,
      vertical: DesignTokens.spaceSm,
    ),
    decoration: BoxDecoration(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(DesignTokens.radiusLg),
      border: Border.all(
        color: theme.colorScheme.primary.withValues(alpha: 0.35),
      ),
    ),
    child: Row(
      children: [
        Icon(
          Icons.system_update_rounded,
          color: theme.colorScheme.primary,
          size: 20,
        ),
        const SizedBox(width: DesignTokens.spaceSm),
        Expanded(
          child: Text(
            l10n.sourceUpdatesAvailableBanner(updates.length),
            style: TextStyleConst.bodySmall.copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: DesignTokens.spaceSm),
        FilledButton(
          onPressed: isBusy
              ? null
              : () => _handleUpdateAll(
                  context,
                  cubit: cubit,
                  installer: installer,
                  updates: updates,
                ),
          child: isBusy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.sourceUpdateAll),
        ),
      ],
    ),
  );
}

Widget _buildInstalledUpdateAction({
  required BuildContext context,
  required ThemeData theme,
  required AppLocalizations l10n,
  required SourceInstallerCubit cubit,
  required SourceInstallerService installer,
  required String sourceId,
  required String installedVersion,
  required SourceUpdateCandidate candidate,
  required bool isCompatible,
  required bool isBusy,
}) {
  if (isBusy) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(width: DesignTokens.spaceSm),
        Text(
          l10n.sourceCheckingUpdates,
          style: TextStyleConst.bodySmall.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
  if (!isCompatible) {
    return OutlinedButton.icon(
      onPressed: null,
      icon: const Icon(Icons.block_rounded, size: 16),
      label: Text(
        l10n.sourceRequiresAppVersion(candidate.entry.minAppVersion ?? ''),
      ),
    );
  }
  final diffLabel = l10n.sourceImportVersionDiff(
    installedVersion,
    candidate.entry.version,
  );
  return FilledButton.tonalIcon(
    onPressed: () => _handleOneClickUpdate(
      context,
      cubit: cubit,
      installer: installer,
      candidate: candidate,
    ),
    icon: const Icon(Icons.system_update_alt_rounded, size: 16),
    label: Text('${l10n.manifestActionUpdate} ($diffLabel)'),
  );
}

Future<void> _handleCheckUpdates(
  BuildContext context,
  SourceInstallerCubit cubit,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = AppLocalizations.of(context)!;
  await cubit.checkForUpdates();
  if (!context.mounted) return;
  final st = cubit.state;
  if (st.checkedManifestCount == 0) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.sourceNoSavedManifests)),
    );
    return;
  }
  if (st.lastUpdateCheckError != null && st.availableUpdates.isEmpty) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          l10n.sourceImportFailedFromLink(st.lastUpdateCheckError!),
        ),
        backgroundColor: AppColors.error,
      ),
    );
    return;
  }
  if (st.availableUpdates.isEmpty) {
    messenger.hideCurrentSnackBar();
    final disabledCount = st.disabledSourceIds.length;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          disabledCount > 0
              ? '${l10n.sourceUpToDateAll} ($disabledCount disabled)'
              : l10n.sourceUpToDateAll,
        ),
        backgroundColor: disabledCount > 0
            ? AppColors.warning
            : AppColors.success,
      ),
    );
  }
}

Future<void> _handleOneClickUpdate(
  BuildContext context, {
  required SourceInstallerCubit cubit,
  required SourceInstallerService installer,
  required SourceUpdateCandidate candidate,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  final sourceCubit = context.read<SourceCubit>();
  final confirmed = await _confirmOriginConflictsIfNeeded(
    context,
    installer: installer,
    targets: [
      (
        sourceId: candidate.entry.id,
        manifestUrl: candidate.manifestUrl ?? candidate.baseLink,
      ),
    ],
  );
  if (!confirmed || !context.mounted) return;

  final result = await cubit.updateInstalledSource(candidate.entry.id);
  if (!context.mounted) return;
  if (result.installed.isNotEmpty) {
    sourceCubit.refreshSources();
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          l10n.sourceImportInstalledFromLink(result.installed.first),
        ),
        backgroundColor: AppColors.success,
      ),
    );
  } else if (result.failed.isNotEmpty) {
    final err = result.failedReasons[result.failed.first] ?? 'unknown error';
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.sourceImportFailedFromLink(err)),
        backgroundColor: AppColors.error,
      ),
    );
  }
}

Future<void> _handleUpdateAll(
  BuildContext context, {
  required SourceInstallerCubit cubit,
  required SourceInstallerService installer,
  required List<SourceUpdateCandidate> updates,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  final sourceCubit = context.read<SourceCubit>();
  final confirmed = await _confirmOriginConflictsIfNeeded(
    context,
    installer: installer,
    targets: updates.map(
      (u) => (sourceId: u.entry.id, manifestUrl: u.manifestUrl ?? u.baseLink),
    ),
  );
  if (!confirmed || !context.mounted) return;

  final result = await cubit.updateAllAvailable();
  if (!context.mounted) return;
  if (result.installed.isNotEmpty) {
    sourceCubit.refreshSources();
  }
  messenger.hideCurrentSnackBar();
  if (result.isAllSuccess) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.installedSourcesFromZip(result.installed.length)),
        backgroundColor: AppColors.success,
      ),
    );
  } else {
    final reasonHint = result.failed.isNotEmpty
        ? ' • ${result.failed.first}: ${result.failedReasons[result.failed.first] ?? 'unknown error'}'
        : '';
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Updated ${result.installed.length}, failed ${result.failed.length}: ${result.failed.join(', ')}$reasonHint',
        ),
        backgroundColor: AppColors.warning,
      ),
    );
  }
}

Future<bool> _confirmOriginConflictsIfNeeded(
  BuildContext context, {
  required SourceInstallerService installer,
  required Iterable<({String sourceId, String? manifestUrl})> targets,
}) async {
  final conflicts = await installer.detectOriginConflicts(targets);
  if (conflicts.isEmpty || !context.mounted) return true;

  final first = conflicts.first;
  final l10n = AppLocalizations.of(context)!;
  final theme = Theme.of(context);
  final extraNote = conflicts.length > 1
      ? '\n\n(+${conflicts.length - 1} more with different manifest origins)'
      : '';
  final confirmed =
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: theme.colorScheme.surface,
          title: Text(
            l10n.sourceOriginConflictTitle,
            style: TextStyleConst.headingSmall.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
          content: Text(
            '${l10n.sourceOriginConflictBody(first.sourceId, first.existingManifestUrl, first.incomingManifestUrl)}$extraNote',
            style: TextStyleConst.bodyMedium.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.sourceOriginConflictConfirm),
            ),
          ],
        ),
      ) ??
      false;
  return confirmed;
}

Widget _buildSourcesShortcut(
  _SettingsScreenState state,
  ThemeData theme,
  AppLocalizations l10n,
) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      buildSettingsSectionHeader(
        Icons.download_outlined,
        l10n.availableSources,
        theme,
      ),
      const SizedBox(height: DesignTokens.spaceMd),
      BlocBuilder<SourceCubit, SourceState>(
        builder: (context, srcState) => buildSettingsCard([
          ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: DesignTokens.spaceLg,
              vertical: DesignTokens.spaceXs,
            ),
            leading: const Icon(Icons.dns_outlined),
            title: Text(
              l10n.settingsCustomSourceTitle,
              style: TextStyleConst.bodyLarge.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
              ),
            ),
            subtitle: Text(
              l10n.nSourcesInstalled(srcState.availableSources.length),
              style: TextStyleConst.bodySmall.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const SourceManagerScreen(),
              ),
            ),
          ),
        ], theme),
      ),
    ],
  );
}

Future<void> _confirmAndUninstallSource(
  BuildContext context,
  String sourceId, {
  SourceInstallerService? service,
  SourceInstallerCubit? installerCubit,
}) async {
  if (sourceId == 'nhentai') {
    return;
  }

  final l10n = AppLocalizations.of(context)!;
  final messenger = ScaffoldMessenger.of(context);
  final sourceCubit = context.read<SourceCubit>();
  final cubit = _resolveOptionalInstallerCubit(context, installerCubit);
  final theme = Theme.of(context);
  // Resolve before any await: fail fast instead of confirming an action
  // that cannot run, and satisfy use_build_context_synchronously.
  final installer = _resolveInstaller(context, service);
  final confirmed =
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: theme.colorScheme.surface,
          title: Text(
            l10n.uninstallSourceTitle,
            style: TextStyleConst.headingSmall.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
          content: Text(
            l10n.removeSourceConfirmation(sourceId),
            style: TextStyleConst.bodyMedium.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(l10n.uninstall),
            ),
          ],
        ),
      ) ??
      false;

  if (!confirmed) return;

  try {
    final result = await installer.uninstallSource(sourceId);

    sourceCubit.refreshSources();
    if (cubit != null) {
      await cubit.loadInstalledMetadata();
    }

    if (result.wasActive && result.nextActiveSourceId != null) {
      sourceCubit.switchSource(result.nextActiveSourceId!);
      sourceCubit.clearSwitching();
    }

    if (!context.mounted) return;

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.sourceUninstalled(sourceId)),
        backgroundColor: AppColors.success,
      ),
    );
  } catch (e, stackTrace) {
    Logger().e('Failed to uninstall source: $e', stackTrace: stackTrace);
    if (!context.mounted) return;

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.failedToUninstall(sourceId, e.toString())),
        backgroundColor: AppColors.error,
      ),
    );
  }
}

Future<void> _installSourceFromLink(
  BuildContext context, {
  SourceInstallerService? service,
  SourceInstallerCubit? installerCubit,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = AppLocalizations.of(context)!;
  final link = await showDialog<String>(
    context: context,
    builder: (_) => const _SourceLinkInputDialog(),
  );

  if (link == null || link.isEmpty || !context.mounted) return;

  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(l10n.sourceImportInstallingFromLink),
      duration: const Duration(seconds: 10),
    ),
  );

  try {
    final installer = _resolveInstaller(context, service);
    final sourceCubit = context.read<SourceCubit>();
    final cubit = _resolveOptionalInstallerCubit(context, installerCubit);
    final plan = await installer.inspectLink(link);
    List<SourceInstallCandidate> candidates;

    if (plan is SourceInstallSelectionPlan) {
      if (!context.mounted) return;
      final selectedEntries = await _selectGlobalManifestEntries(
        context: context,
        plan: plan,
        service: installer,
        installerCubit: cubit,
      );
      if (selectedEntries.isEmpty) {
        messenger.hideCurrentSnackBar();
        return;
      }
      if (!context.mounted) return;
      final conflictOk = await _confirmOriginConflictsIfNeeded(
        context,
        installer: installer,
        targets: selectedEntries.map(
          (e) =>
              (sourceId: e.id, manifestUrl: plan.manifestUrl ?? plan.baseLink),
        ),
      );
      if (!conflictOk) {
        messenger.hideCurrentSnackBar();
        return;
      }
      candidates = await installer.resolveSelection(plan, selectedEntries);
    } else if (plan is SourceInstallDirectPlan) {
      candidates = plan.candidates;
    } else {
      messenger.hideCurrentSnackBar();
      return;
    }

    if (candidates.isEmpty) {
      messenger.hideCurrentSnackBar();
      return;
    }
    installer.rememberCandidateVersions(
      candidates.map((c) => (id: c.sourceId, version: c.version)),
    );

    if (!context.mounted) return;
    final shouldInstall = candidates.length == 1
        ? await _showInstallPreviewDialog(
            context,
            candidates.first,
            service: installer,
          )
        : await _showBatchInstallPreviewDialog(
            context,
            candidates,
            service: installer,
          );
    if (!shouldInstall) {
      // The preview already recorded candidate versions (which may
      // re-rank the installed list): trigger an observable rebuild now
      // instead of waiting for an unrelated state change.
      sourceCubit.refreshSources();
      messenger.hideCurrentSnackBar();
      return;
    }

    final result = await installer.installCandidates(
      candidates,
      sourceLabel: 'link',
    );

    if (!context.mounted) return;
    sourceCubit.refreshSources();
    if (cubit != null) {
      await cubit.loadInstalledMetadata();
    }

    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    if (result.isAllSuccess) {
      final message = result.installed.length == 1
          ? l10n.sourceImportInstalledFromLink(result.installed.first)
          : l10n.installedSourcesFromZip(result.installed.length);
      messenger.showSnackBar(
        SnackBar(content: Text(message), backgroundColor: AppColors.success),
      );
    } else {
      final reasonHint = result.failed.isNotEmpty
          ? ' • ${result.failed.first}: ${result.failedReasons[result.failed.first] ?? 'unknown error'}'
          : '';
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Installed ${result.installed.length}, failed ${result.failed.length}: ${result.failed.join(', ')}$reasonHint',
          ),
          backgroundColor: AppColors.warning,
        ),
      );
    }
  } catch (e, stackTrace) {
    Logger().e(
      'Failed to install source from link: $e',
      stackTrace: stackTrace,
    );
    if (!context.mounted) return;

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.sourceImportFailedFromLink(e.toString())),
        backgroundColor: AppColors.error,
      ),
    );
  }
}

Future<void> _installSourceFromZip(
  BuildContext context, {
  SourceInstallerService? service,
  SourceInstallerCubit? installerCubit,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = AppLocalizations.of(context)!;

  try {
    final bytes = await KuronNative.instance.pickBinaryFile(
      mimeType: 'application/zip',
    );
    if (bytes == null || bytes.isEmpty || !context.mounted) {
      return;
    }

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.sourceImportInstallingFromZip),
        duration: const Duration(seconds: 10),
      ),
    );

    final installer = _resolveInstaller(context, service);
    final sourceCubit = context.read<SourceCubit>();
    final cubit = _resolveOptionalInstallerCubit(context, installerCubit);
    final plan = await installer.inspectZip(bytes);
    if (!context.mounted) return;
    List<SourceInstallCandidate> candidates;

    if (plan is SourceInstallSelectionPlan) {
      if (!context.mounted) return;
      final selectedEntries = await _selectGlobalManifestEntries(
        context: context,
        plan: plan,
        service: installer,
        installerCubit: cubit,
      );
      if (selectedEntries.isEmpty) {
        if (!context.mounted) return;
        messenger.hideCurrentSnackBar();
        return;
      }
      if (!context.mounted) return;
      final conflictOk = await _confirmOriginConflictsIfNeeded(
        context,
        installer: installer,
        targets: selectedEntries.map(
          (e) => (sourceId: e.id, manifestUrl: plan.manifestUrl),
        ),
      );
      if (!context.mounted) return;
      if (!conflictOk) {
        messenger.hideCurrentSnackBar();
        return;
      }
      candidates = await installer.resolveSelection(plan, selectedEntries);
      if (!context.mounted) return;
    } else if (plan is SourceInstallDirectPlan) {
      candidates = plan.candidates;
    } else {
      messenger.hideCurrentSnackBar();
      return;
    }

    if (candidates.isEmpty) {
      messenger.hideCurrentSnackBar();
      return;
    }
    installer.rememberCandidateVersions(
      candidates.map((c) => (id: c.sourceId, version: c.version)),
    );

    if (!context.mounted) return;
    final shouldInstall = candidates.length == 1
        ? await _showInstallPreviewDialog(
            context,
            candidates.first,
            service: installer,
          )
        : await _showBatchInstallPreviewDialog(
            context,
            candidates,
            service: installer,
          );
    if (!shouldInstall) {
      // The preview already recorded candidate versions (which may
      // re-rank the installed list): trigger an observable rebuild now
      // instead of waiting for an unrelated state change.
      sourceCubit.refreshSources();
      if (!context.mounted) return;
      messenger.hideCurrentSnackBar();
      return;
    }

    final result = await installer.installCandidates(
      candidates,
      sourceLabel: 'ZIP',
    );

    if (!context.mounted) return;
    sourceCubit.refreshSources();
    if (cubit != null) {
      await cubit.loadInstalledMetadata();
    }

    if (!context.mounted) return;
    messenger.hideCurrentSnackBar();
    if (result.isAllSuccess) {
      final message = result.installed.length == 1
          ? l10n.sourceImportInstalledFromZip(result.installed.first)
          : l10n.installedSourcesFromZip(result.installed.length);
      messenger.showSnackBar(
        SnackBar(content: Text(message), backgroundColor: AppColors.success),
      );
    } else {
      final reasonHint = result.failed.isNotEmpty
          ? ' • ${result.failed.first}: ${result.failedReasons[result.failed.first] ?? 'unknown error'}'
          : '';
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Installed ${result.installed.length}, failed ${result.failed.length}: ${result.failed.join(', ')}$reasonHint',
          ),
          backgroundColor: AppColors.warning,
        ),
      );
    }
  } catch (e, stackTrace) {
    Logger().e('Failed to install source from ZIP: $e', stackTrace: stackTrace);
    if (!context.mounted) return;

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.sourceImportFailedFromZip(e.toString())),
        backgroundColor: AppColors.error,
      ),
    );
  }
}

String _sourceVersionStatusLabel(
  AppLocalizations l10n,
  SourceVersionStatus status,
) {
  switch (status) {
    case SourceVersionStatus.updateAvailable:
      return l10n.sourceImportStatusUpdate;
    case SourceVersionStatus.upToDate:
      return l10n.upToDate;
    case SourceVersionStatus.downgrade:
      return l10n.sourceImportStatusDowngrade;
    case SourceVersionStatus.notInstalled:
    case SourceVersionStatus.unknown:
      return '';
  }
}

String _manifestSortLabel(AppLocalizations l10n, ManifestSortMode mode) {
  switch (mode) {
    case ManifestSortMode.updatesFirst:
      return l10n.sourceImportSortUpdatesFirst;
    case ManifestSortMode.nameAsc:
      return l10n.sourceImportSortNameAsc;
    case ManifestSortMode.versionDesc:
      return l10n.sourceImportSortVersionDesc;
  }
}

String _manifestEntryMetaLine(
  AppLocalizations l10n,
  GlobalManifestEntry entry,
  String? installed,
  SourceVersionStatus status,
) {
  final versionDiff = installed == null
      ? 'v${entry.version}'
      : l10n.sourceImportVersionDiff(installed, entry.version);
  final statusLabel = _sourceVersionStatusLabel(l10n, status);
  return statusLabel.isEmpty
      ? '${entry.id} • $versionDiff'
      : '${entry.id} • $versionDiff • $statusLabel';
}

IconData _shelfCategoryIcon(SourceShelfCategory category) => switch (category) {
  SourceShelfCategory.komik => Icons.menu_book_rounded,
  SourceShelfCategory.hybrid => Icons.collections_bookmark_rounded,
  SourceShelfCategory.movie => Icons.movie_rounded,
};

String _shelfCategoryLabel(
  AppLocalizations l10n,
  SourceShelfCategory category,
) => switch (category) {
  SourceShelfCategory.komik => l10n.sourceCategoryKomik,
  SourceShelfCategory.hybrid => l10n.sourceCategoryHybrid,
  SourceShelfCategory.movie => l10n.sourceCategoryMovie,
};

String _shelfSafetyLabel(AppLocalizations l10n, SourceSafety safety) =>
    switch (safety) {
      SourceSafety.sfw => l10n.sourceSafetySfw,
      SourceSafety.mixed => l10n.sourceSafetyMixed,
      SourceSafety.adult => l10n.sourceSafetyAdult,
    };

Color _shelfSafetyColor(ThemeData theme, SourceSafety safety) =>
    switch (safety) {
      SourceSafety.sfw => AppColors.success,
      SourceSafety.mixed => AppColors.warning,
      SourceSafety.adult => theme.colorScheme.error,
    };

/// Category + explicit safety badge row rendered on EVERY source row.
///
/// When [requiresBypass] is true (config `network.requiresBypass` /
/// manifest `meta.requiresBypass`), a muted-warning CF-bypass pill is
/// appended (#85) so the posture is visible in the list without opening
/// the source. The pill is display-only text+icon, so it is exposed to
/// assistive tech as plain text; no tap target is added.
Widget _shelfBadgeRow(
  BuildContext context, {
  required SourceShelfCategory category,
  required SourceSafety safety,
  bool isDisabled = false,
  bool requiresBypass = false,
}) {
  final theme = Theme.of(context);
  final l10n = AppLocalizations.of(context)!;
  final safetyColor = _shelfSafetyColor(theme, safety);
  return Wrap(
    spacing: 6,
    runSpacing: DesignTokens.spaceXs,
    children: [
      if (isDisabled)
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: DesignTokens.spaceSm,
            vertical: DesignTokens.spaceXs,
          ),
          decoration: BoxDecoration(
            color: theme.colorScheme.error.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
            border: Border.all(
              color: theme.colorScheme.error.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.block_rounded,
                size: 12,
                color: theme.colorScheme.error,
              ),
              const SizedBox(width: DesignTokens.spaceXs),
              Text(
                'Disabled',
                style: TextStyleConst.labelSmall.copyWith(
                  color: theme.colorScheme.error,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      Container(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceSm,
          vertical: 3,
        ),
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _shelfCategoryIcon(category),
              size: 12,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: DesignTokens.spaceXs),
            Text(
              _shelfCategoryLabel(l10n, category),
              style: TextStyleConst.labelSmall.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
      Container(
        padding: const EdgeInsets.symmetric(
          horizontal: DesignTokens.spaceSm,
          vertical: 3,
        ),
        decoration: BoxDecoration(
          color: safetyColor.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              safety == SourceSafety.sfw
                  ? Icons.verified_outlined
                  : Icons.warning_amber_rounded,
              size: 12,
              color: safetyColor,
            ),
            const SizedBox(width: DesignTokens.spaceXs),
            Text(
              _shelfSafetyLabel(l10n, safety),
              style: TextStyleConst.labelSmall.copyWith(
                color: safetyColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
      if (requiresBypass)
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: DesignTokens.spaceSm,
            vertical: 3,
          ),
          decoration: BoxDecoration(
            color: AppColors.warning.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(DesignTokens.radiusFull),
            border: Border.all(
              color: AppColors.warning.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.shield_outlined,
                size: 12,
                color: AppColors.warning,
              ),
              const SizedBox(width: DesignTokens.spaceXs),
              Flexible(
                child: Text(
                  l10n.sourceCfBypass,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  // AppColors.warning (#D4A060) on the 14% tint is only
                  // ~1.8:1 — well under WCAG AA for small text — so the
                  // label uses onSurface; warning stays on icon/border.
                  style: TextStyleConst.labelSmall.copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

/// Rounded config icon thumbnail with a category-icon fallback.
Widget _manifestIconThumbnail(
  BuildContext context,
  String? resolvedIconUrl,
  SourceShelfCategory category,
) {
  final theme = Theme.of(context);
  final iconUrl = resolvedIconUrl?.trim() ?? '';
  final fallback = Icon(
    _shelfCategoryIcon(category),
    size: 20,
    color: theme.colorScheme.onSurfaceVariant,
  );
  return Container(
    width: 40,
    height: 40,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
      border: Border.all(
        color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
      ),
    ),
    child: iconUrl.isEmpty
        ? Center(child: fallback)
        : Image.network(
            iconUrl,
            width: 40,
            height: 40,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Center(child: fallback),
          ),
  );
}

Widget _manifestFilterChip({
  required ThemeData theme,
  IconData? icon,
  required String label,
  required bool selected,
  required VoidCallback onSelected,
}) {
  final style = _manifestChipStyle(theme: theme, selected: selected);
  return ChoiceChip(
    avatar: icon == null
        ? null
        : Icon(icon, size: 16, color: style.foregroundColor),
    label: Text(label),
    selected: selected,
    showCheckmark: false,
    elevation: DesignTokens.elevationNone,
    pressElevation: DesignTokens.elevationNone,
    selectedColor: style.selectedColor,
    backgroundColor: style.backgroundColor,
    side: style.side,
    shape: style.shape,
    labelStyle: style.labelStyle,
    onSelected: (_) => onSelected(),
    visualDensity: VisualDensity.compact,
  );
}

({
  Color selectedColor,
  Color backgroundColor,
  Color foregroundColor,
  BorderSide side,
  OutlinedBorder shape,
  TextStyle labelStyle,
})
_manifestChipStyle({required ThemeData theme, required bool selected}) {
  final cs = theme.colorScheme;
  final primaryIsLight =
      ThemeData.estimateBrightnessForColor(cs.primary) == Brightness.light;
  final onPrimaryIsDark =
      ThemeData.estimateBrightnessForColor(cs.onPrimary) == Brightness.dark;
  final selectedTextColor = primaryIsLight
      ? (onPrimaryIsDark ? cs.onPrimary : AppColors.brandDark)
      : cs.onPrimary;
  final foregroundColor = selected ? selectedTextColor : cs.onSurfaceVariant;
  final baseLabel = theme.textTheme.labelLarge ?? TextStyleConst.labelLarge;

  return (
    selectedColor: cs.primary,
    backgroundColor: cs.surfaceContainerHighest,
    foregroundColor: foregroundColor,
    side: BorderSide(
      color: selected ? cs.primary : cs.outline.withValues(alpha: 0.7),
      width: 1,
    ),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(DesignTokens.radiusMd),
    ),
    labelStyle: baseLabel.copyWith(
      color: foregroundColor,
      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
    ),
  );
}

Future<List<GlobalManifestEntry>> _selectGlobalManifestEntries({
  required BuildContext context,
  required SourceInstallSelectionPlan plan,
  required SourceInstallerService service,
  SourceInstallerCubit? installerCubit,
}) async {
  service.rememberCandidateVersions(
    plan.entries.map((entry) => (id: entry.id, version: entry.version)),
  );
  final sorted = service.sortEntriesUpdateFirst(plan.entries);
  if (sorted.length == 1) {
    return sorted;
  }

  final existingCubit = _resolveOptionalInstallerCubit(context, installerCubit);
  final ownsLocalCubit = existingCubit == null;
  final cubit =
      existingCubit ??
      SourceInstallerCubit(installerService: service, logger: Logger());
  final showNsfwContent = _resolveShowNsfwContent(context);
  cubit.openManifestPlan(plan, showNsfwContent: showNsfwContent);

  final sourceCubit = context.read<SourceCubit>();
  final messenger = ScaffoldMessenger.of(context);

  try {
    final result = await showModalBottomSheet<List<GlobalManifestEntry>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => BlocProvider<SourceInstallerCubit>.value(
        value: cubit,
        child: _ManifestBrowserSheetContent(
          plan: plan,
          service: service,
          sourceCubit: sourceCubit,
          messenger: messenger,
        ),
      ),
    );
    return result ?? const [];
  } finally {
    if (ownsLocalCubit) {
      await cubit.close();
    }
  }
}

class _ManifestBrowserSheetContent extends StatelessWidget {
  const _ManifestBrowserSheetContent({
    required this.plan,
    required this.service,
    required this.sourceCubit,
    required this.messenger,
  });

  final SourceInstallSelectionPlan plan;
  final SourceInstallerService service;
  final SourceCubit sourceCubit;
  final ScaffoldMessengerState messenger;

  Future<void> _handleInlineAction(
    BuildContext context,
    SourceInstallerCubit cubit,
    GlobalManifestEntry entry,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final conflictOk = await _confirmOriginConflictsIfNeeded(
      context,
      installer: service,
      targets: [
        (sourceId: entry.id, manifestUrl: plan.manifestUrl ?? plan.baseLink),
      ],
    );
    if (!conflictOk || !context.mounted) return;

    final result = await cubit.installEntryInPlace(entry);
    if (!context.mounted) return;
    if (result.installed.isNotEmpty) {
      sourceCubit.refreshSources();
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            l10n.sourceImportInstalledFromLink(result.installed.first),
          ),
          backgroundColor: AppColors.success,
        ),
      );
    } else if (result.failed.isNotEmpty) {
      final err = result.failedReasons[result.failed.first] ?? 'unknown error';
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(l10n.sourceImportFailedFromLink(err)),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final cubit = context.read<SourceInstallerCubit>();

    return BlocBuilder<SourceInstallerCubit, SourceInstallerState>(
      // Rebuild only when a field this sheet actually renders changes.
      // Update-check bookkeeping (checkedManifestCount / lastCheckedAt /
      // lastUpdateCheckError) must not re-derive filters/languages/sort.
      buildWhen: (previous, current) =>
          previous.activePlan != current.activePlan ||
          !identical(previous.manifestEntries, current.manifestEntries) ||
          !identical(previous.selectedIds, current.selectedIds) ||
          previous.searchQuery != current.searchQuery ||
          previous.sortMode != current.sortMode ||
          previous.modeFilter != current.modeFilter ||
          previous.ratingFilter != current.ratingFilter ||
          previous.languageFilter != current.languageFilter ||
          previous.updatesOnly != current.updatesOnly ||
          previous.showNsfwContent != current.showNsfwContent ||
          !identical(previous.installedVersions, current.installedVersions) ||
          !identical(previous.entryCompatibility, current.entryCompatibility) ||
          !identical(previous.activeItemIds, current.activeItemIds) ||
          !identical(previous.itemErrors, current.itemErrors) ||
          previous.isBatchOperating != current.isBatchOperating ||
          previous.isCheckingUpdates != current.isCheckingUpdates ||
          !identical(previous.availableUpdates, current.availableUpdates) ||
          !identical(previous.disabledSourceIds, current.disabledSourceIds) ||
          !identical(previous.installMetadata, current.installMetadata),
      builder: (ctx, state) {
        final filtered = state.filteredEntries;
        final selectable = filtered
            .where((e) => e.enabled && !state.disabledSourceIds.contains(e.id))
            .toList();
        final visibleAllSelected =
            selectable.isNotEmpty &&
            selectable.every((e) => state.selectedIds.contains(e.id));
        final languages = state.availableLanguages;

        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.82,
            child: Column(
              children: [
                ListTile(
                  title: Text(l10n.selectSourceFromManifest),
                  subtitle: Text(l10n.chooseMultipleSources),
                  trailing: TextButton(
                    onPressed: selectable.isEmpty
                        ? null
                        : cubit.toggleSelectAllFiltered,
                    child: Text(
                      visibleAllSelected ? l10n.clearSelection : l10n.selectAll,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DesignTokens.spaceLg,
                    0,
                    DesignTokens.spaceLg,
                    DesignTokens.spaceSm,
                  ),
                  child: TextField(
                    onChanged: cubit.setSearchQuery,
                    style: TextStyleConst.bodyMedium.copyWith(
                      color: theme.colorScheme.onSurface,
                    ),
                    decoration: InputDecoration(
                      hintText: l10n.sourceSelectorSearchHint,
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      filled: true,
                      fillColor: theme.colorScheme.surface,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: DesignTokens.spaceMd,
                        vertical: DesignTokens.spaceMd,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          DesignTokens.radiusLg,
                        ),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                // Chip Row 1: Mode (All, Read, Stream, Hybrid)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DesignTokens.spaceLg,
                    0,
                    DesignTokens.spaceLg,
                    DesignTokens.spaceXs,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.apps_rounded,
                            label: l10n.manifestFilterAll,
                            selected: state.modeFilter == null,
                            onSelected: () => cubit.setModeFilter(null),
                          ),
                          const SizedBox(width: DesignTokens.spaceSm),
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.menu_book_rounded,
                            label: l10n.manifestFilterKomik,
                            selected:
                                state.modeFilter == SourceShelfCategory.komik,
                            onSelected: () =>
                                cubit.setModeFilter(SourceShelfCategory.komik),
                          ),
                          const SizedBox(width: DesignTokens.spaceSm),
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.movie_rounded,
                            label: l10n.manifestFilterMovie,
                            selected:
                                state.modeFilter == SourceShelfCategory.movie,
                            onSelected: () =>
                                cubit.setModeFilter(SourceShelfCategory.movie),
                          ),
                          const SizedBox(width: DesignTokens.spaceSm),
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.collections_bookmark_rounded,
                            label: l10n.manifestFilterHybrid,
                            selected:
                                state.modeFilter == SourceShelfCategory.hybrid,
                            onSelected: () =>
                                cubit.setModeFilter(SourceShelfCategory.hybrid),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Chip Row 2: Rating (All, Safe, Mix, 18+ respecting showNsfwContent)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DesignTokens.spaceLg,
                    0,
                    DesignTokens.spaceLg,
                    DesignTokens.spaceXs,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.shield_outlined,
                            label: l10n.manifestFilterAll,
                            selected: state.ratingFilter == null,
                            onSelected: () => cubit.setRatingFilter(null),
                          ),
                          const SizedBox(width: DesignTokens.spaceSm),
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.verified_outlined,
                            label: l10n.manifestRatingSafe,
                            selected: state.ratingFilter == SourceSafety.sfw,
                            onSelected: () =>
                                cubit.setRatingFilter(SourceSafety.sfw),
                          ),
                          const SizedBox(width: DesignTokens.spaceSm),
                          _manifestFilterChip(
                            theme: theme,
                            icon: Icons.tune_rounded,
                            label: l10n.manifestRatingMix,
                            selected: state.ratingFilter == SourceSafety.mixed,
                            onSelected: () =>
                                cubit.setRatingFilter(SourceSafety.mixed),
                          ),
                          if (state.showNsfwContent) ...[
                            const SizedBox(width: DesignTokens.spaceSm),
                            _manifestFilterChip(
                              theme: theme,
                              icon: Icons.warning_amber_rounded,
                              label: l10n.manifestRatingAdult,
                              selected:
                                  state.ratingFilter == SourceSafety.adult,
                              onSelected: () =>
                                  cubit.setRatingFilter(SourceSafety.adult),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                // Chip Row 3: Language (All + dynamic languages from manifest)
                if (languages.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      DesignTokens.spaceLg,
                      0,
                      DesignTokens.spaceLg,
                      DesignTokens.spaceSm,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _manifestFilterChip(
                              theme: theme,
                              icon: Icons.translate_rounded,
                              label: l10n.manifestFilterAll,
                              selected: state.languageFilter == null,
                              onSelected: () => cubit.setLanguageFilter(null),
                            ),
                            for (final code in languages) ...[
                              const SizedBox(width: DesignTokens.spaceSm),
                              _manifestFilterChip(
                                theme: theme,
                                label: formatSourceLanguageChipLabel(code),
                                selected: state.languageFilter == code,
                                onSelected: () => cubit.setLanguageFilter(code),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                // Sort + Updates Only row
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    DesignTokens.spaceLg,
                    0,
                    DesignTokens.spaceLg,
                    DesignTokens.spaceSm,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.sort_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: DesignTokens.spaceSm),
                      Expanded(
                        child: DropdownButton<ManifestSortMode>(
                          value: state.sortMode,
                          isExpanded: true,
                          isDense: true,
                          underline: const SizedBox.shrink(),
                          style: TextStyleConst.bodyMedium.copyWith(
                            color: theme.colorScheme.onSurface,
                          ),
                          onChanged: (value) {
                            if (value != null) cubit.setSortMode(value);
                          },
                          items: [
                            for (final mode in ManifestSortMode.values)
                              DropdownMenuItem(
                                value: mode,
                                child: Text(_manifestSortLabel(l10n, mode)),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: DesignTokens.spaceSm),
                      Builder(
                        builder: (context) {
                          final updatesStyle = _manifestChipStyle(
                            theme: theme,
                            selected: state.updatesOnly,
                          );
                          return FilterChip(
                            label: Text(l10n.manifestUpdatesOnly),
                            selected: state.updatesOnly,
                            showCheckmark: false,
                            elevation: DesignTokens.elevationNone,
                            pressElevation: DesignTokens.elevationNone,
                            selectedColor: updatesStyle.selectedColor,
                            backgroundColor: updatesStyle.backgroundColor,
                            side: updatesStyle.side,
                            shape: updatesStyle.shape,
                            labelStyle: updatesStyle.labelStyle,
                            onSelected: (_) => cubit.toggleUpdatesOnly(),
                            visualDensity: VisualDensity.compact,
                          );
                        },
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(DesignTokens.spaceXl),
                            child: Text(
                              state.searchQuery.trim().isEmpty
                                  ? l10n.sourceSelectorNoResults
                                  : 'No sources matching "${state.searchQuery}"',
                              textAlign: TextAlign.center,
                              style: TextStyleConst.bodyMedium.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final entry = filtered[index];
                            final isDisabled =
                                !entry.enabled ||
                                state.disabledSourceIds.contains(entry.id);
                            final isSelected =
                                !isDisabled &&
                                state.selectedIds.contains(entry.id);
                            final installed = state.installedVersions[entry.id];
                            final status = state.versionStatusFor(entry);
                            final category = state.categoryFor(entry);
                            final safety = state.safetyFor(entry);
                            final isCompatible = state.isEntryCompatible(entry);
                            final isBusy = state.activeItemIds.contains(
                              entry.id,
                            );
                            final itemError = state.itemErrors[entry.id];
                            final description = entry.description?.trim();
                            final resolvedIcon = entry.resolvedIconUrl(
                              plan.effectiveBaseUrl,
                            );

                            return InkWell(
                              onTap: isDisabled
                                  ? null
                                  : () => cubit.toggleEntrySelection(entry.id),
                              splashColor: theme.colorScheme.primary.withValues(
                                alpha: 0.1,
                              ),
                              highlightColor:
                                  theme.colorScheme.surfaceContainerHighest,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  DesignTokens.spaceLg,
                                  DesignTokens.spaceMd,
                                  DesignTokens.spaceSm,
                                  DesignTokens.spaceMd,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        top: DesignTokens.spaceXs,
                                      ),
                                      child: _manifestIconThumbnail(
                                        ctx,
                                        resolvedIcon,
                                        category,
                                      ),
                                    ),
                                    const SizedBox(width: DesignTokens.spaceMd),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            children: [
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Text(
                                                      entry.displayName ??
                                                          entry.id,
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyleConst.styleSemiBold()
                                                          .copyWith(
                                                            color: isDisabled
                                                                ? theme
                                                                      .colorScheme
                                                                      .onSurfaceVariant
                                                                : theme
                                                                      .colorScheme
                                                                      .onSurface,
                                                          ),
                                                    ),
                                                    Text(
                                                      _manifestEntryMetaLine(
                                                        l10n,
                                                        entry,
                                                        installed,
                                                        status,
                                                      ),
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyleConst
                                                          .bodySmall
                                                          .copyWith(
                                                            color: theme
                                                                .colorScheme
                                                                .onSurfaceVariant,
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(
                                                width: DesignTokens.spaceSm,
                                              ),
                                              IgnorePointer(
                                                ignoring: isDisabled,
                                                child: Opacity(
                                                  opacity: isDisabled
                                                      ? 0.45
                                                      : 1.0,
                                                  child: KuronCheckbox(
                                                    value: isSelected,
                                                    onChanged: (_) => cubit
                                                        .toggleEntrySelection(
                                                          entry.id,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (description != null &&
                                              description.isNotEmpty) ...[
                                            const SizedBox(
                                              height: DesignTokens.spaceXs,
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: DesignTokens.spaceSm,
                                              ),
                                              child: Text(
                                                description,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyleConst.bodySmall
                                                    .copyWith(
                                                      color: theme
                                                          .colorScheme
                                                          .onSurfaceVariant,
                                                    ),
                                              ),
                                            ),
                                          ],
                                          const SizedBox(
                                            height: DesignTokens.spaceSm,
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              right: DesignTokens.spaceSm,
                                            ),
                                            child: SizedBox(
                                              width: double.infinity,
                                              child: Wrap(
                                                alignment:
                                                    WrapAlignment.spaceBetween,
                                                crossAxisAlignment:
                                                    WrapCrossAlignment.center,
                                                spacing: DesignTokens.spaceSm,
                                                runSpacing:
                                                    DesignTokens.spaceSm,
                                                children: [
                                                  _shelfBadgeRow(
                                                    ctx,
                                                    category: category,
                                                    safety: safety,
                                                    isDisabled: isDisabled,
                                                    requiresBypass:
                                                        entry.requiresBypass,
                                                  ),
                                                  _buildInlineRowAction(
                                                    context: ctx,
                                                    theme: theme,
                                                    l10n: l10n,
                                                    entry: entry,
                                                    status: status,
                                                    isCompatible: isCompatible,
                                                    isBusy: isBusy,
                                                    isDisabled: isDisabled,
                                                    onAction: () =>
                                                        _handleInlineAction(
                                                          ctx,
                                                          cubit,
                                                          entry,
                                                        ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          if (itemError != null) ...[
                                            const SizedBox(
                                              height: DesignTokens.spaceXs,
                                            ),
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                right: DesignTokens.spaceSm,
                                              ),
                                              child: Text(
                                                itemError,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyleConst.bodySmall
                                                    .copyWith(
                                                      color: theme
                                                          .colorScheme
                                                          .error,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.all(DesignTokens.spaceLg),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () =>
                              Navigator.of(ctx).pop(<GlobalManifestEntry>[]),
                          child: Text(l10n.cancel),
                        ),
                      ),
                      const SizedBox(width: DesignTokens.spaceMd),
                      Expanded(
                        child: FilledButton(
                          onPressed: state.selectedIds.isEmpty
                              ? null
                              : () =>
                                    Navigator.of(ctx)
                                        .pop(state.selectedEntries),
                          child: Text(
                            state.selectedIds.isEmpty
                                ? l10n.installSelected
                                : '${l10n.installSelected} (${state.selectedIds.length})',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildInlineRowAction({
    required BuildContext context,
    required ThemeData theme,
    required AppLocalizations l10n,
    required GlobalManifestEntry entry,
    required SourceVersionStatus status,
    required bool isCompatible,
    required bool isBusy,
    bool isDisabled = false,
    required VoidCallback onAction,
  }) {
    const compactButtonPadding = EdgeInsets.symmetric(
      horizontal: DesignTokens.spaceMd,
      vertical: DesignTokens.spaceSm,
    );
    if (isBusy) {
      return const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    if (!entry.enabled || isDisabled) {
      return OutlinedButton(
        onPressed: null,
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: compactButtonPadding,
        ),
        child: const Text('Disabled'),
      );
    }
    if (!isCompatible) {
      return OutlinedButton(
        onPressed: null,
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: compactButtonPadding,
        ),
        child: Text(l10n.sourceRequiresAppVersion(entry.minAppVersion ?? '')),
      );
    }
    if (status == SourceVersionStatus.updateAvailable) {
      return FilledButton.tonalIcon(
        onPressed: onAction,
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: compactButtonPadding,
        ),
        icon: const Icon(Icons.system_update_alt_rounded, size: 16),
        label: Text(l10n.manifestActionUpdate),
      );
    }
    if (status == SourceVersionStatus.notInstalled ||
        status == SourceVersionStatus.unknown) {
      return OutlinedButton.icon(
        onPressed: onAction,
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: compactButtonPadding,
        ),
        icon: const Icon(Icons.download_rounded, size: 16),
        label: Text(l10n.manifestActionInstall),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: DesignTokens.spaceXs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle_outline, size: 16, color: AppColors.success),
          const SizedBox(width: DesignTokens.spaceXs),
          Text(
            l10n.manifestStatusInstalled,
            style: TextStyleConst.labelMedium.copyWith(
              color: AppColors.success,
            ),
          ),
        ],
      ),
    );
  }
}

Future<bool> _showInstallPreviewDialog(
  BuildContext context,
  SourceInstallCandidate candidate, {
  required SourceInstallerService service,
}) async {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final l10n = AppLocalizations.of(context)!;
  final installed = service.getInstalledVersion(candidate.sourceId);
  final status = resolveSourceVersionStatus(
    installedVersion: installed,
    candidateVersion: candidate.version,
  );
  final versionLine = installed == null
      ? 'v${candidate.version}'
      : l10n.sourceImportVersionDiff(installed, candidate.version);
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: cs.surface,
      title: Text(
        l10n.sourceImportPreviewTitle,
        style: TextStyleConst.headingSmall.copyWith(color: cs.onSurface),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${l10n.sourceImportPreviewSourceId}: ${candidate.sourceId}',
            style: TextStyleConst.bodyMedium.copyWith(color: cs.onSurface),
          ),
          const SizedBox(height: DesignTokens.spaceSm),
          Text(
            '${l10n.sourceImportPreviewVersion}: $versionLine',
            style: TextStyleConst.bodyMedium.copyWith(color: cs.onSurface),
          ),
          if (_sourceVersionStatusLabel(l10n, status).isNotEmpty) ...[
            const SizedBox(height: DesignTokens.spaceSm),
            Text(
              _sourceVersionStatusLabel(l10n, status),
              style: TextStyleConst.bodyMedium.copyWith(
                color: cs.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (candidate.displayName != null &&
              candidate.displayName!.isNotEmpty) ...[
            const SizedBox(height: DesignTokens.spaceSm),
            Text(
              '${l10n.sourceImportPreviewDisplayName}: ${candidate.displayName}',
              style: TextStyleConst.bodyMedium.copyWith(color: cs.onSurface),
            ),
          ],
          if (candidate.description != null &&
              candidate.description!.isNotEmpty) ...[
            const SizedBox(height: DesignTokens.spaceSm),
            Text(
              candidate.description!,
              style: TextStyleConst.bodySmall.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: DesignTokens.spaceSm),
          Text(
            '${l10n.sourceImportPreviewVerified}: ${candidate.isVerified ? l10n.sourceImportPreviewVerifiedYes : l10n.sourceImportPreviewVerifiedNo}',
            style: TextStyleConst.bodyMedium.copyWith(color: cs.onSurface),
          ),
          if (status == SourceVersionStatus.downgrade && installed != null) ...[
            const SizedBox(height: DesignTokens.spaceSm),
            Text(
              l10n.sourceImportDowngradeWarning(installed, candidate.version),
              style: TextStyleConst.bodySmall.copyWith(color: cs.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(
            status == SourceVersionStatus.updateAvailable
                ? l10n.sourceImportConfirmUpdate
                : l10n.sourceImportConfirmInstall,
          ),
        ),
      ],
    ),
  );

  return result ?? false;
}

Future<bool> _showBatchInstallPreviewDialog(
  BuildContext context,
  List<SourceInstallCandidate> candidates, {
  required SourceInstallerService service,
}) async {
  final cs = Theme.of(context).colorScheme;
  final l10n = AppLocalizations.of(context)!;
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: cs.surface,
      title: Text(
        l10n.sourceImportPreviewTitle,
        style: TextStyleConst.headingSmall.copyWith(color: cs.onSurface),
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.selectedSourcesCount(candidates.length),
              style: TextStyleConst.bodyMedium.copyWith(color: cs.onSurface),
            ),
            const SizedBox(height: DesignTokens.spaceSm),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: candidates.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: DesignTokens.spaceXs),
                itemBuilder: (_, index) {
                  final candidate = candidates[index];
                  final installed = service.getInstalledVersion(
                    candidate.sourceId,
                  );
                  final status = resolveSourceVersionStatus(
                    installedVersion: installed,
                    candidateVersion: candidate.version,
                  );
                  final versionText = installed == null
                      ? 'v${candidate.version}'
                      : l10n.sourceImportVersionDiff(
                          installed,
                          candidate.version,
                        );
                  final label = _sourceVersionStatusLabel(l10n, status);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '- ${candidate.displayName ?? candidate.sourceId} ($versionText${label.isEmpty ? '' : ' • $label'})',
                        style: TextStyleConst.bodyMedium.copyWith(
                          color: cs.onSurface,
                        ),
                      ),
                      if (status == SourceVersionStatus.downgrade &&
                          installed != null)
                        Text(
                          l10n.sourceImportDowngradeWarning(
                            installed,
                            candidate.version,
                          ),
                          style: TextStyleConst.bodySmall.copyWith(
                            color: cs.error,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.installSelected),
        ),
      ],
    ),
  );

  return result ?? false;
}

class _SourceLinkInputDialog extends StatefulWidget {
  const _SourceLinkInputDialog();

  @override
  State<_SourceLinkInputDialog> createState() => _SourceLinkInputDialogState();
}

class _SourceLinkInputDialogState extends State<_SourceLinkInputDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return AlertDialog(
      backgroundColor: theme.colorScheme.surface,
      title: Text(
        l10n.sourceImportLinkDialogTitle,
        style: TextStyleConst.headingSmall.copyWith(
          color: theme.colorScheme.onSurface,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: l10n.sourceImportConfigUrlHint,
          labelText: l10n.sourceImportConfigUrlLabel,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: Text(l10n.sourceImportConfirmInstall),
        ),
      ],
    );
  }
}
