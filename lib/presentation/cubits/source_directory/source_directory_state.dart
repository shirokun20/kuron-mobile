import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:kuron_core/kuron_core.dart' show Content;

import '../../../domain/entities/video_rail_section.dart';
import '../base/base_cubit.dart';

part 'source_directory_state.freezed.dart';

/// State for [SourceDirectoryCubit]: the captured directory spec, all
/// fetched items, the locally filtered view, and per-mode paging status.
///
/// [selectedLetter] applies to `letter` mode only (one of
/// [DirectorySpec.letters]); `azIndex`/`paginated` leave it empty.
/// [filteredItems] is the in-memory title filter over [items] — typing in
/// the search bar never hits the network.
@freezed
abstract class SourceDirectoryState
    with _$SourceDirectoryState
    implements BaseCubitState {
  const SourceDirectoryState._();

  const factory SourceDirectoryState({
    DirectorySpec? spec,
    @Default(<Content>[]) List<Content> items,
    @Default(<Content>[]) List<Content> filteredItems,
    @Default('') String searchQuery,
    @Default('') String selectedLetter,
    @Default(1) int currentPage,
    @Default(false) bool hasNextPage,
    @Default(false) bool isLoading,
    @Default(false) bool isLoadingMore,
    String? errorMessage,
    @Default(0) int requestGeneration,
    // Non-empty while the visible results come from an explicit
    // server search ([SourceDirectoryCubit.searchOnServer]). While set,
    // [SourceDirectoryCubit.loadMore] paginates that server query instead
    // of the directory browse route, so the two never interleave.
    @Default('') String serverQuery,
  }) = _SourceDirectoryState;

  @override
  List<Object?> get props => [
    spec,
    items,
    filteredItems,
    searchQuery,
    selectedLetter,
    currentPage,
    hasNextPage,
    isLoading,
    isLoadingMore,
    errorMessage,
    requestGeneration,
    serverQuery,
  ];

  @override
  bool? get stringify => true;
}
