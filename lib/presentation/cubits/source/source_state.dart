import 'package:kuron_core/kuron_core.dart';

import '../base/base_cubit.dart';

class SourceState extends BaseCubitState {
  const SourceState({
    this.availableSources = const [],
    this.activeSource,
    this.isSwitching = false,
    this.refreshRevision = 0,
  });

  final List<ContentSource> availableSources;
  final ContentSource? activeSource;

  // True while a source switch is in progress (triggers loading UI).
  final bool isSwitching;

  // Monotonically incremented on explicit refreshSources() so Bloc emits even
  // when activeSource.id and source IDs are unchanged (e.g. in-place update).
  final int refreshRevision;

  @override
  List<Object?> get props => [
    availableSources,
    activeSource,
    isSwitching,
    refreshRevision,
  ];

  SourceState copyWith({
    List<ContentSource>? availableSources,
    ContentSource? activeSource,
    bool? isSwitching,
    int? refreshRevision,
  }) {
    return SourceState(
      availableSources: availableSources ?? this.availableSources,
      activeSource: activeSource ?? this.activeSource,
      isSwitching: isSwitching ?? this.isSwitching,
      refreshRevision: refreshRevision ?? this.refreshRevision,
    );
  }
}
