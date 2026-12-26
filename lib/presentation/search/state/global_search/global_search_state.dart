import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../../domain/entities/global_search_models.dart';
import '../../../cubits/base/base_cubit.dart';

part 'global_search_state.freezed.dart';

@freezed
abstract class GlobalSearchState extends BaseCubitState
    with _$GlobalSearchState {
  const GlobalSearchState._();

  const factory GlobalSearchState({
    @Default('') String query,
    @Default('') String activeQuery,
    @Default(GlobalSearchFilter()) GlobalSearchFilter filter,
    @Default(false) bool isSearching,
    @Default(false) bool hasSearched,
    @Default(<GlobalSourceResult>[]) List<GlobalSourceResult> results,
    @Default(<GlobalSourceResult>[]) List<GlobalSourceResult> skippedResults,
    @Default(0) int totalEligibleCount,
    @Default(0) int completedCount,
    @Default(0) int remainingSourcesCount,
    @Default(0) int skippedDisabledCount,
    @Default(12) int waveSize,
  }) = _GlobalSearchState;

  List<GlobalSourceResult> get loadedResults => results
      .where((r) => r.status == GlobalSourceStatus.loaded && r.items.isNotEmpty)
      .toList(growable: false);

  List<GlobalSourceResult> get loadingResults => results
      .where((r) => r.status == GlobalSourceStatus.loading)
      .toList(growable: false);

  List<GlobalSourceResult> get emptyResults => results
      .where((r) => r.status == GlobalSourceStatus.empty)
      .toList(growable: false);

  List<GlobalSourceResult> get failedResults => results
      .where(
        (r) =>
            r.status == GlobalSourceStatus.timeout ||
            r.status == GlobalSourceStatus.error,
      )
      .toList(growable: false);

  List<GlobalSourceResult> get cfRequiredResults {
    final byId = <String, GlobalSourceResult>{};
    for (final r in skippedResults) {
      if (r.status == GlobalSourceStatus.cfRequired) {
        byId[r.sourceId] = r;
      }
    }
    for (final r in results) {
      if (r.status == GlobalSourceStatus.cfRequired) {
        byId[r.sourceId] = r;
      }
    }
    return List<GlobalSourceResult>.unmodifiable(byId.values);
  }

  List<GlobalSourceResult> get skippedDisabledResults => skippedResults
      .where((r) => r.skipReason == GlobalSearchSkipReason.disabled)
      .toList(growable: false);

  int get nextWaveCount =>
      remainingSourcesCount > waveSize ? waveSize : remainingSourcesCount;

  int get footerIssueCount =>
      emptyResults.length +
      failedResults.length +
      cfRequiredResults.length +
      skippedDisabledCount;

  @override
  List<Object?> get props => [
    query,
    activeQuery,
    filter,
    isSearching,
    hasSearched,
    results,
    skippedResults,
    totalEligibleCount,
    completedCount,
    remainingSourcesCount,
    skippedDisabledCount,
    waveSize,
  ];
}
