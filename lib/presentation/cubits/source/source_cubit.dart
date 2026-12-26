import 'package:kuron_core/kuron_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../base/base_cubit.dart';
import 'source_state.dart';

class SourceCubit extends BaseCubit<SourceState> {
  SourceCubit({
    required ContentSourceRegistry registry,
    required this._prefs,
    required super.logger,
    this._isSourceDisabled,
  }) : _registry = registry,
       super(
         initialState: SourceState(
           availableSources: registry.allSources,
           activeSource: registry.currentSource,
         ),
       ) {
    _loadSavedSource();
  }

  final ContentSourceRegistry _registry;
  final SharedPreferences _prefs;
  final bool Function(String sourceId)? _isSourceDisabled;
  static const String _keySelectedSource = 'selected_source_id';

  void _loadSavedSource() {
    final savedId = _prefs.getString(_keySelectedSource);
    if (savedId != null &&
        _registry.hasSource(savedId) &&
        !(_isSourceDisabled?.call(savedId) ?? false)) {
      if (_registry.switchSource(savedId)) {
        emit(state.copyWith(activeSource: _registry.currentSource));
      }
    }
  }

  void switchSource(String sourceId) {
    final currentId = state.activeSource?.id ?? _registry.currentSourceId;

    // No-op if user selects the same source again.
    if (currentId == sourceId) {
      if (state.isSwitching) {
        emit(state.copyWith(isSwitching: false));
      }
      return;
    }

    if (_isSourceDisabled?.call(sourceId) ?? false) {
      logWarning('Blocked switch to disabled source $sourceId');
      if (state.isSwitching) {
        emit(state.copyWith(isSwitching: false));
      }
      return;
    }

    // Emit loading state immediately so the UI can show a shimmer.
    emit(state.copyWith(isSwitching: true));
    if (_registry.switchSource(sourceId)) {
      _prefs.setString(_keySelectedSource, sourceId);
      logInfo('Switched source to $sourceId');
      // Keep isSwitching: true — caller must call clearSwitching() after content loads.
      emit(state.copyWith(activeSource: _registry.currentSource));
    } else {
      logWarning('Failed to switch to source $sourceId (not found)');
      emit(state.copyWith(isSwitching: false));
    }
  }

  // Call after content has been fully reloaded to hide the switching shimmer.
  void clearSwitching() => emit(state.copyWith(isSwitching: false));

  // Explicitly refresh available sources. Increments refreshRevision so
  // listeners rebuild even when the active source ID is unchanged.
  void refreshSources() {
    emit(
      state.copyWith(
        availableSources: List<ContentSource>.unmodifiable(
          _registry.allSources,
        ),
        activeSource: _registry.currentSource,
        refreshRevision: state.refreshRevision + 1,
      ),
    );
  }
}
