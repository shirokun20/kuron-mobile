// ignore_for_file: prefer_initializing_formals
import '../../../core/services/source_installer_service.dart';
import '../../../core/utils/source_shelf_badges.dart';
import '../../../core/utils/source_version_utils.dart';
import '../base/base_cubit.dart';
import 'source_installer_state.dart';

class SourceInstallerCubit extends BaseCubit<SourceInstallerState> {
  SourceInstallerCubit({
    required SourceInstallerService installerService,
    required super.logger,
  }) : _installerService = installerService,
       super(initialState: const SourceInstallerState());

  final SourceInstallerService _installerService;

  void openManifestPlan(
    SourceInstallSelectionPlan plan, {
    required bool showNsfwContent,
  }) {
    _installerService.rememberCandidateVersions(
      plan.entries.map((entry) => (id: entry.id, version: entry.version)),
    );
    final versions = _snapshotInstalledVersions(plan.entries.map((e) => e.id));
    final compatibility = <String, bool>{
      for (final entry in plan.entries)
        entry.id: _installerService.isCompatibleWithApp(entry.minAppVersion),
    };
    emit(
      state.copyWith(
        activePlan: plan,
        manifestEntries: plan.entries,
        selectedIds: const <String>{},
        searchQuery: '',
        sortMode: ManifestSortMode.updatesFirst,
        modeFilter: null,
        ratingFilter: null,
        languageFilter: null,
        updatesOnly: false,
        showNsfwContent: showNsfwContent,
        installedVersions: {...state.installedVersions, ...versions},
        entryCompatibility: compatibility,
        itemErrors: const <String, String>{},
      ),
    );
  }

  void updateShowNsfwContent(bool showNsfwContent) {
    if (state.showNsfwContent == showNsfwContent) return;
    emit(
      state.copyWith(
        showNsfwContent: showNsfwContent,
        ratingFilter:
            (!showNsfwContent && state.ratingFilter == SourceSafety.adult)
            ? null
            : state.ratingFilter,
      ),
    );
  }

  void setSearchQuery(String query) {
    if (state.searchQuery == query) return;
    emit(state.copyWith(searchQuery: query));
  }

  void setSortMode(ManifestSortMode mode) {
    if (state.sortMode == mode) return;
    emit(state.copyWith(sortMode: mode));
  }

  void setModeFilter(SourceShelfCategory? mode) {
    if (state.modeFilter == mode) return;
    emit(state.copyWith(modeFilter: mode));
  }

  void setRatingFilter(SourceSafety? rating) {
    if (!state.showNsfwContent && rating == SourceSafety.adult) return;
    if (state.ratingFilter == rating) return;
    emit(state.copyWith(ratingFilter: rating));
  }

  void setLanguageFilter(String? languageCode) {
    if (state.languageFilter == languageCode) return;
    emit(state.copyWith(languageFilter: languageCode));
  }

  void toggleUpdatesOnly() {
    emit(state.copyWith(updatesOnly: !state.updatesOnly));
  }

  void toggleEntrySelection(String entryId) {
    final matching = state.manifestEntries.where((e) => e.id == entryId);
    if (state.disabledSourceIds.contains(entryId) ||
        (matching.isNotEmpty && !matching.first.enabled)) {
      return;
    }
    final next = Set<String>.from(state.selectedIds);
    if (!next.add(entryId)) {
      next.remove(entryId);
    }
    emit(state.copyWith(selectedIds: next));
  }

  void toggleSelectAllFiltered() {
    final visibleIds = state.filteredEntries
        .where((e) => e.enabled && !state.disabledSourceIds.contains(e.id))
        .map((e) => e.id)
        .toSet();
    if (visibleIds.isEmpty) return;
    final allSelected = visibleIds.every(state.selectedIds.contains);
    final next = Set<String>.from(state.selectedIds);
    if (allSelected) {
      next.removeAll(visibleIds);
    } else {
      next.addAll(visibleIds);
    }
    emit(state.copyWith(selectedIds: next));
  }

  void clearSelection() {
    if (state.selectedIds.isEmpty) return;
    emit(state.copyWith(selectedIds: const <String>{}));
  }

  Future<void> loadInstalledMetadata([Iterable<String>? sourceIds]) async {
    try {
      final metadata = await _installerService.loadInstallMetadataMap();
      final versions = <String, String>{};
      final ids = <String>{...?sourceIds, ...metadata.keys};
      for (final id in ids) {
        final v = _installerService.getInstalledVersion(id);
        if (v != null && v.isNotEmpty) {
          versions[id] = v;
        }
      }
      if (!isClosed) {
        emit(
          state.copyWith(
            installMetadata: metadata,
            installedVersions: {...state.installedVersions, ...versions},
          ),
        );
      }
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'load installed metadata');
    }
  }

  Future<List<SourceOriginConflict>> detectOriginConflicts(
    Iterable<({String sourceId, String? manifestUrl})> targets,
  ) => _installerService.detectOriginConflicts(targets);

  /// Installs or updates a single [entry] in-place (for the Manifest Browser
  /// Sheet), keeping the sheet open and updating per-row state.
  Future<SourceInstallResult> installEntryInPlace(
    GlobalManifestEntry entry,
  ) async {
    final plan = state.activePlan;
    if (plan == null) {
      return SourceInstallResult(
        installed: const <String>[],
        failed: <String>[entry.id],
        failedReasons: <String, String>{entry.id: 'No active manifest plan'},
      );
    }

    final nextActive = Set<String>.from(state.activeItemIds)..add(entry.id);
    final nextErrors = Map<String, String>.from(state.itemErrors)
      ..remove(entry.id);
    emit(state.copyWith(activeItemIds: nextActive, itemErrors: nextErrors));

    try {
      final candidates = await _installerService.resolveSelection(plan, [
        entry,
      ]);
      if (candidates.isEmpty) {
        throw StateError('Config for ${entry.id} could not be resolved');
      }
      final result = await _installerService.installCandidates(
        candidates,
        sourceLabel: plan.baseLink != null ? 'link' : 'ZIP',
      );
      await _reconcileAfterInstall(result);
      return result;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'install ${entry.id} in place');
      final doneActive = Set<String>.from(state.activeItemIds)
        ..remove(entry.id);
      final doneErrors = Map<String, String>.from(state.itemErrors)
        ..[entry.id] = e.toString();
      if (!isClosed) {
        emit(state.copyWith(activeItemIds: doneActive, itemErrors: doneErrors));
      }
      return SourceInstallResult(
        installed: const <String>[],
        failed: <String>[entry.id],
        failedReasons: <String, String>{entry.id: e.toString()},
      );
    }
  }

  /// Checks all saved manifest URLs for updates with bounded concurrency.
  Future<void> checkForUpdates() async {
    if (state.isCheckingUpdates) return;
    emit(state.copyWith(isCheckingUpdates: true, lastUpdateCheckError: null));
    try {
      final outcome = await _installerService.checkUpdatesFromSavedManifests();
      final metadata = await _installerService.loadInstallMetadataMap();
      final versions = _snapshotInstalledVersions({
        ...metadata.keys,
        ...outcome.updates.keys,
        ...state.manifestEntries.map((e) => e.id),
      });
      if (!isClosed) {
        emit(
          state.copyWith(
            isCheckingUpdates: false,
            availableUpdates: outcome.updates,
            disabledSourceIds: outcome.disabledIds,
            installMetadata: metadata,
            installedVersions: {...state.installedVersions, ...versions},
            checkedManifestCount: outcome.checkedManifestCount,
            lastCheckedAt: DateTime.now(),
            lastUpdateCheckError: outcome.errors.isEmpty
                ? null
                : outcome.errors.join('\n'),
          ),
        );
      }
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'check for updates');
      if (!isClosed) {
        emit(
          state.copyWith(
            isCheckingUpdates: false,
            lastUpdateCheckError: e.toString(),
          ),
        );
      }
    }
  }

  /// Directly updates a single installed source from [availableUpdates] without
  /// re-entering any manifest link. Strictly gated to `updateAvailable` and
  /// compatible `minAppVersion`.
  Future<SourceInstallResult> updateInstalledSource(String sourceId) async {
    final candidate = state.availableUpdates[sourceId];
    if (candidate == null) {
      return SourceInstallResult(
        installed: const <String>[],
        failed: <String>[sourceId],
        failedReasons: <String, String>{
          sourceId: 'No update metadata available',
        },
      );
    }
    final currentInstalled =
        _installerService.getInstalledVersion(sourceId) ??
        candidate.installedVersion;
    final status = resolveSourceVersionStatus(
      installedVersion: currentInstalled,
      candidateVersion: candidate.entry.version,
    );
    if (status != SourceVersionStatus.updateAvailable ||
        !candidate.isCompatible) {
      return SourceInstallResult(
        installed: const <String>[],
        failed: <String>[sourceId],
        failedReasons: <String, String>{
          sourceId: 'Update is not eligible or requires a newer app version',
        },
      );
    }

    final nextActive = Set<String>.from(state.activeItemIds)..add(sourceId);
    final nextErrors = Map<String, String>.from(state.itemErrors)
      ..remove(sourceId);
    emit(state.copyWith(activeItemIds: nextActive, itemErrors: nextErrors));

    try {
      final result = await _installerService.updateBatch([candidate]);
      await _reconcileAfterInstall(result);
      return result;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'update $sourceId');
      final doneActive = Set<String>.from(state.activeItemIds)
        ..remove(sourceId);
      final doneErrors = Map<String, String>.from(state.itemErrors)
        ..[sourceId] = e.toString();
      if (!isClosed) {
        emit(state.copyWith(activeItemIds: doneActive, itemErrors: doneErrors));
      }
      return SourceInstallResult(
        installed: const <String>[],
        failed: <String>[sourceId],
        failedReasons: <String, String>{sourceId: e.toString()},
      );
    }
  }

  /// Updates all compatible available updates using bounded concurrency.
  Future<SourceInstallResult> updateAllAvailable() async {
    final targets = state.compatibleUpdates;
    if (targets.isEmpty) {
      return const SourceInstallResult(
        installed: <String>[],
        failed: <String>[],
        failedReasons: <String, String>{},
      );
    }

    final targetIds = targets.map((t) => t.entry.id).toSet();
    final nextActive = Set<String>.from(state.activeItemIds)..addAll(targetIds);
    final nextErrors = Map<String, String>.from(state.itemErrors)
      ..removeWhere((k, _) => targetIds.contains(k));
    emit(
      state.copyWith(
        isBatchOperating: true,
        activeItemIds: nextActive,
        itemErrors: nextErrors,
      ),
    );

    try {
      final result = await _installerService.updateBatch(targets);
      await _reconcileAfterInstall(result, clearBatchFlag: true);
      return result;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'update all available sources');
      final doneActive = Set<String>.from(state.activeItemIds)
        ..removeAll(targetIds);
      if (!isClosed) {
        emit(
          state.copyWith(
            isBatchOperating: false,
            activeItemIds: doneActive,
            lastUpdateCheckError: e.toString(),
          ),
        );
      }
      return SourceInstallResult(
        installed: const <String>[],
        failed: targetIds.toList(growable: false),
        failedReasons: {for (final id in targetIds) id: e.toString()},
      );
    }
  }

  Future<void> _reconcileAfterInstall(
    SourceInstallResult result, {
    bool clearBatchFlag = false,
  }) async {
    final metadata = await _installerService.loadInstallMetadataMap();
    final nextVersions = Map<String, String>.from(state.installedVersions);
    final nextUpdates = Map<String, SourceUpdateCandidate>.from(
      state.availableUpdates,
    );
    final nextSelected = Set<String>.from(state.selectedIds);
    final nextActive = Set<String>.from(state.activeItemIds);
    final nextErrors = Map<String, String>.from(state.itemErrors);

    for (final id in result.installed) {
      final installed = _installerService.getInstalledVersion(id);
      if (installed != null) {
        nextVersions[id] = installed;
      }
      nextUpdates.remove(id);
      nextSelected.remove(id);
      nextActive.remove(id);
      nextErrors.remove(id);
    }
    for (final id in result.failed) {
      nextActive.remove(id);
      final reason = result.failedReasons[id];
      if (reason != null) {
        nextErrors[id] = reason;
      }
    }

    if (!isClosed) {
      emit(
        state.copyWith(
          isBatchOperating: clearBatchFlag ? false : state.isBatchOperating,
          installedVersions: nextVersions,
          availableUpdates: nextUpdates,
          installMetadata: metadata,
          selectedIds: nextSelected,
          activeItemIds: nextActive,
          itemErrors: nextErrors,
        ),
      );
    }
  }

  Map<String, String> _snapshotInstalledVersions(Iterable<String> sourceIds) {
    final versions = <String, String>{};
    for (final id in sourceIds) {
      final version = _installerService.getInstalledVersion(id);
      if (version != null && version.isNotEmpty) {
        versions[id] = version;
      }
    }
    return versions;
  }
}
