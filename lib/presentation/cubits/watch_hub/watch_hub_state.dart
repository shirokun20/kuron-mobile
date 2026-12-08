import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../domain/value_objects/watch_role.dart';
import '../base/base_cubit.dart';

part 'watch_hub_state.freezed.dart';

/// Authorization state for the Netflix-style Watch Hub.
///
/// Two independent pieces (never conflated):
/// * [showNsfwContent]: persisted user preference (settings). When `false`,
///   the adult role stays locked no matter what.
/// * [watchAdultSessionGranted]: in-memory session flag for this run only.
///   Never persisted; cold start always begins locked.
@freezed
abstract class WatchHubState with _$WatchHubState implements BaseCubitState {
  const WatchHubState._();

  const factory WatchHubState({
    /// Active watch catalog filter. `null` means no watch filter
    /// (reading / unfiltered browsing).
    WatchRole? activeRole,
    @Default(true) bool showNsfwContent,
    @Default(false) bool watchAdultSessionGranted,
    @Default(false) bool isVerifying,
    String? errorMessage,
  }) = _WatchHubState;

  @override
  List<Object?> get props => [
    activeRole,
    showNsfwContent,
    watchAdultSessionGranted,
    isVerifying,
    errorMessage,
  ];

  @override
  bool? get stringify => true;

  /// Whether adult/mixed-adult catalogs may be shown right now: the
  /// persisted preference allows it AND this session unlocked it.
  bool get isAdultUnlocked => showNsfwContent && watchAdultSessionGranted;
}
