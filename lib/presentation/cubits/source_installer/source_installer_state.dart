import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../core/config/source_install_metadata.dart';
import '../../../core/services/source_installer_service.dart';
import '../../../core/utils/source_shelf_badges.dart';
import '../../../core/utils/source_version_utils.dart';
import '../base/base_cubit.dart';

part 'source_installer_state.freezed.dart';

@freezed
abstract class SourceInstallerState
    with _$SourceInstallerState
    implements BaseCubitState {
  const SourceInstallerState._();

  const factory SourceInstallerState({
    SourceInstallSelectionPlan? activePlan,
    @Default(<GlobalManifestEntry>[]) List<GlobalManifestEntry> manifestEntries,
    @Default(<String>{}) Set<String> selectedIds,
    @Default('') String searchQuery,
    @Default(ManifestSortMode.updatesFirst) ManifestSortMode sortMode,
    SourceShelfCategory? modeFilter,
    SourceSafety? ratingFilter,
    String? languageFilter,
    @Default(false) bool updatesOnly,
    @Default(true) bool showNsfwContent,
    @Default(<String, String>{}) Map<String, String> installedVersions,
    @Default(<String, bool>{}) Map<String, bool> entryCompatibility,
    @Default(<String>{}) Set<String> activeItemIds,
    @Default(<String, String>{}) Map<String, String> itemErrors,
    @Default(false) bool isBatchOperating,
    @Default(false) bool isCheckingUpdates,
    @Default(<String, SourceUpdateCandidate>{})
    Map<String, SourceUpdateCandidate> availableUpdates,
    @Default(<String>{}) Set<String> disabledSourceIds,
    @Default(<String, SourceInstallMetadata>{})
    Map<String, SourceInstallMetadata> installMetadata,
    @Default(0) int checkedManifestCount,
    String? lastUpdateCheckError,
    DateTime? lastCheckedAt,
  }) = _SourceInstallerState;

  @override
  List<Object?> get props => [
    activePlan,
    manifestEntries,
    selectedIds,
    searchQuery,
    sortMode,
    modeFilter,
    ratingFilter,
    languageFilter,
    updatesOnly,
    showNsfwContent,
    installedVersions,
    entryCompatibility,
    activeItemIds,
    itemErrors,
    isBatchOperating,
    isCheckingUpdates,
    availableUpdates,
    disabledSourceIds,
    installMetadata,
    checkedManifestCount,
    lastUpdateCheckError,
    lastCheckedAt,
  ];

  @override
  bool? get stringify => true;

  SourceShelfCategory categoryFor(GlobalManifestEntry entry) =>
      shelfCategoryFor(
        sourceId: entry.id,
        contentMode: entry.contentMode,
        watchRole: entry.watchRole,
        videoLayout: entry.videoLayout,
        contentType: entry.contentType,
      );

  SourceSafety safetyFor(GlobalManifestEntry entry) => shelfSafetyFor(
    sourceId: entry.id,
    watchRole: entry.watchRole,
    exposure: entry.exposure,
    videoLayout: entry.videoLayout,
    contentType: entry.contentType,
  );

  SourceVersionStatus versionStatusFor(GlobalManifestEntry entry) =>
      resolveSourceVersionStatus(
        installedVersion: installedVersions[entry.id],
        candidateVersion: entry.version,
      );

  bool isEntryCompatible(GlobalManifestEntry entry) =>
      entryCompatibility[entry.id] ?? true;

  List<GlobalManifestEntry> get _nsfwGatedEntries {
    if (showNsfwContent) return manifestEntries;
    return manifestEntries
        .where((entry) => safetyFor(entry) != SourceSafety.adult)
        .toList(growable: false);
  }

  /// Dynamic language codes present in the active manifest (respecting NSFW gate).
  List<String> get availableLanguages {
    final codes = <String>{};
    var hasMulti = false;
    for (final entry in _nsfwGatedEntries) {
      for (final lang in entry.effectiveLanguages) {
        if (lang == 'all' || lang == 'global') {
          hasMulti = true;
        } else {
          codes.add(lang);
        }
      }
    }
    final sorted = codes.toList()..sort();
    if (hasMulti) sorted.add('all');
    return List<String>.unmodifiable(sorted);
  }

  /// Filtered and sorted manifest entries ready for display in the browser sheet.
  List<GlobalManifestEntry> get filteredEntries {
    final query = searchQuery.trim().toLowerCase();
    final effectiveRatingFilter =
        (!showNsfwContent && ratingFilter == SourceSafety.adult)
        ? null
        : ratingFilter;

    final filtered = _nsfwGatedEntries.where((entry) {
      if (query.isNotEmpty) {
        final name = (entry.displayName ?? entry.id).toLowerCase();
        if (!name.contains(query) && !entry.id.toLowerCase().contains(query)) {
          return false;
        }
      }
      if (modeFilter != null && categoryFor(entry) != modeFilter) {
        return false;
      }
      if (effectiveRatingFilter != null &&
          safetyFor(entry) != effectiveRatingFilter) {
        return false;
      }
      if (languageFilter != null) {
        final langs = entry.effectiveLanguages;
        if (languageFilter == 'all' || languageFilter == 'global') {
          if (!langs.contains('all') && !langs.contains('global')) {
            return false;
          }
        } else if (!langs.contains(languageFilter)) {
          return false;
        }
      }
      if (updatesOnly &&
          (!entry.enabled ||
              disabledSourceIds.contains(entry.id) ||
              versionStatusFor(entry) != SourceVersionStatus.updateAvailable)) {
        return false;
      }
      return true;
    }).toList();

    switch (sortMode) {
      case ManifestSortMode.updatesFirst:
        return sortUpdateFirst(
          filtered,
          installedVersionOf: (entry) => installedVersions[entry.id],
          candidateVersionOf: (entry) => entry.version,
        );
      case ManifestSortMode.nameAsc:
        filtered.sort((a, b) {
          final nameA = (a.displayName ?? a.id).toLowerCase();
          final nameB = (b.displayName ?? b.id).toLowerCase();
          return nameA.compareTo(nameB);
        });
        return filtered;
      case ManifestSortMode.versionDesc:
        filtered.sort((a, b) {
          switch (compareSourceVersions(b.version, a.version)) {
            case SourceVersionComparison.newer:
              return -1;
            case SourceVersionComparison.older:
              return 1;
            case SourceVersionComparison.same:
            case SourceVersionComparison.unknown:
              break;
          }
          return (a.displayName ?? a.id).toLowerCase().compareTo(
            (b.displayName ?? b.id).toLowerCase(),
          );
        });
        return filtered;
    }
  }

  List<GlobalManifestEntry> get selectedEntries => manifestEntries
      .where((entry) => selectedIds.contains(entry.id))
      .toList(growable: false);

  /// Updates eligible for one-click / Update All (strictly `updateAvailable`
  /// and compatible `minAppVersion`).
  List<SourceUpdateCandidate> get compatibleUpdates {
    return availableUpdates.values
        .where(
          (candidate) =>
              candidate.entry.enabled &&
              !disabledSourceIds.contains(candidate.entry.id) &&
              candidate.isCompatible &&
              resolveSourceVersionStatus(
                    installedVersion:
                        installedVersions[candidate.entry.id] ??
                        candidate.installedVersion,
                    candidateVersion: candidate.entry.version,
                  ) ==
                  SourceVersionStatus.updateAvailable,
        )
        .toList(growable: false);
  }
}
