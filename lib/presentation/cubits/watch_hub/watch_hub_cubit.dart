// ignore_for_file: prefer_initializing_formals
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:local_auth/local_auth.dart';
import 'package:logger/logger.dart';

import '../../../core/config/source_video_profile_resolver.dart';
import '../../../core/services/preferences_service.dart';
import '../../../domain/repositories/app_lock_repository.dart';
import '../../../domain/value_objects/watch_role.dart';
import '../base/base_cubit.dart';
import '../combined_home/combined_home_cubit.dart';
import 'watch_hub_state.dart';

import 'package:kuron_core/kuron_core.dart' show ContentSourceRegistry;

/// Central reactive authorization for the Watch Hub (`Anime & Donghua`,
/// `Movies & Drama`, `18+ Adult`) — strictly for pure-watching sources.
///
/// Rules:
/// * The persisted `showNsfwContent` preference and the in-memory
///   `watchAdultSessionGranted` flag are separate. Cold start always begins
///   locked; the flag is never written to disk.
/// * PIN/biometric verification runs directly against [AppLockRepository]
///   (hash compare) and [LocalAuthentication] — never through
///   `AppLockCubit.verifyPin`, so unlocking adult videos never extends the
///   whole-app lock session. If `showNsfwContent == false`, adult stays
///   locked even when the PIN/biometric check succeeds.
/// * Entering a single watch role releases Combined Home mode via
///   [onEnterSingleRole] (wired by the UI layer, which owns that instance)
///   and the bound [CombinedHomeCubit] (see [bindCombinedHome]).
class WatchHubCubit extends BaseCubit<WatchHubState> {
  WatchHubCubit({
    required PreferencesService preferencesService,
    required AppLockRepository appLockRepository,
    required SourceVideoProfileResolver profileResolver,
    required ContentSourceRegistry registry,
    Logger? logger,
    Future<bool> Function()? biometricAuth,
    void Function()? onEnterSingleRole,
    this._isSourceDisabled,
  }) : _preferencesService = preferencesService,
       _appLockRepository = appLockRepository,
       _profileResolver = profileResolver,
       _registry = registry,
       _biometricAuth = biometricAuth,
       _onEnterSingleRole = onEnterSingleRole,
       super(initialState: const WatchHubState(), logger: logger ?? Logger());

  final PreferencesService _preferencesService;
  final AppLockRepository _appLockRepository;
  final SourceVideoProfileResolver _profileResolver;
  final ContentSourceRegistry _registry;
  final Future<bool> Function()? _biometricAuth;
  final void Function()? _onEnterSingleRole;
  final bool Function(String sourceId)? _isSourceDisabled;
  CombinedHomeCubit? _boundCombinedHome;

  /// Binds the Home screen's [CombinedHomeCubit] so entering a single
  /// watch role releases Combined Home mode even though the cubit instance
  /// is route-owned (factory) while this cubit is app-wide (singleton).
  void bindCombinedHome(CombinedHomeCubit cubit) {
    _boundCombinedHome = cubit;
  }

  /// Releases the Home screen's Combined ("Semua") mode if currently active.
  void exitCombinedHome() {
    _onEnterSingleRole?.call();
    final bound = _boundCombinedHome;
    if (bound != null && !bound.isClosed) bound.exitCombined();
  }

  static String _hashPin(String pin) =>
      sha256.convert(utf8.encode(pin)).toString();

  /// Loads the persisted NSFW preference and applies the cold-start guard:
  /// when the saved/current source is adult- or mixed-adult-exposing and
  /// the session starts locked, switches to the first eligible SFW
  /// pure-watching source, else falls back to reading (role cleared).
  Future<void> init({String? savedSourceId}) async {
    try {
      final prefs = await _preferencesService.getUserPreferences();
      emit(
        state.copyWith(
          showNsfwContent: prefs.showNsfwContent,
          watchAdultSessionGranted: prefs.showNsfwContent,
          isVerifying: false,
          errorMessage: null,
        ),
      );

      final saved = savedSourceId?.trim().isNotEmpty == true
          ? savedSourceId!.trim()
          : _registry.currentSourceId;
      if (saved == null || saved.isEmpty) return;
      if (!_profileResolver.isPureWatchingSource(saved)) return;
      if (prefs.showNsfwContent) return;
      if (!_profileResolver.exposureFor(saved).requiresAdultUnlock) return;
      // When NSFW content is disabled in settings, move away from a gated saved source.
      final fallback = _firstSfwWatchSource() ?? _firstReadingSourceId();
      if (fallback != null) {
        _registry.switchSource(fallback);
        emit(state.copyWith(activeRole: _profileResolver.roleFor(fallback)));
        logInfo('Cold-start guard: $saved is gated, switched to $fallback');
      } else {
        emit(state.copyWith(activeRole: null));
        logInfo('Cold-start guard: $saved is gated, no fallback (reading)');
      }
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'init watch hub');
    }
  }

  /// Re-reads the persisted NSFW preference. Turning it off revokes the
  /// in-memory adult session immediately (in-flight revocation).
  Future<void> refreshNsfwPreference() async {
    try {
      final prefs = await _preferencesService.getUserPreferences();
      final granted = prefs.showNsfwContent
          ? state.watchAdultSessionGranted
          : false;
      emit(
        state.copyWith(
          showNsfwContent: prefs.showNsfwContent,
          watchAdultSessionGranted: granted,
        ),
      );
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'refresh NSFW preference');
    }
  }

  /// Selects the active watch catalog filter. Entering a single role
  /// releases Combined Home mode (via [onEnterSingleRole] and the bound
  /// [CombinedHomeCubit]).
  void setActiveRole(WatchRole? role) {
    emit(state.copyWith(activeRole: role, errorMessage: null));
    if (role != null) {
      _onEnterSingleRole?.call();
      final bound = _boundCombinedHome;
      if (bound != null && !bound.isClosed) bound.exitCombined();
    }
  }

  /// Unlocks the adult session with the device PIN. Returns `true` only
  /// when the hash matches AND `showNsfwContent` is on. Never touches the
  /// whole-app lock session.
  Future<bool> unlockAdultWithPin(String pin) async {
    if (state.isVerifying) return false;
    emit(state.copyWith(isVerifying: true, errorMessage: null));
    try {
      final prefs = await _preferencesService.getUserPreferences();
      if (!prefs.showNsfwContent) {
        emit(
          state.copyWith(
            showNsfwContent: false,
            isVerifying: false,
            errorMessage: 'NSFW content is disabled in settings',
          ),
        );
        return false;
      }
      if (state.showNsfwContent != true) {
        emit(state.copyWith(showNsfwContent: true));
      }
      final storedHash = await _appLockRepository.getPinHash();
      if (pin.isEmpty || storedHash == null || storedHash.isEmpty) {
        emit(
          state.copyWith(isVerifying: false, errorMessage: 'PIN is not set up'),
        );
        return false;
      }
      final ok = _hashPin(pin) == storedHash;
      emit(
        state.copyWith(
          isVerifying: false,
          watchAdultSessionGranted: ok,
          errorMessage: ok ? null : 'Incorrect PIN',
        ),
      );
      logInfo(
        ok ? 'Adult session unlocked via PIN' : 'Adult unlock: wrong PIN',
      );
      return ok;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'unlock adult with PIN');
      if (!isClosed) {
        emit(state.copyWith(isVerifying: false, errorMessage: e.toString()));
      }
      return false;
    }
  }

  /// Unlocks the adult session with biometrics. Same gating as the PIN
  /// path: `showNsfwContent == false` stays locked even on biometric
  /// success, and the whole-app lock session is untouched.
  Future<bool> unlockAdultWithBiometric() async {
    if (state.isVerifying) return false;
    emit(state.copyWith(isVerifying: true, errorMessage: null));
    try {
      final authed = _biometricAuth != null
          ? await _biometricAuth()
          : await _defaultBiometricAuth();
      if (!authed) {
        emit(
          state.copyWith(
            isVerifying: false,
            errorMessage: 'Biometric authentication failed',
          ),
        );
        return false;
      }
      final prefs = await _preferencesService.getUserPreferences();
      if (!prefs.showNsfwContent) {
        emit(
          state.copyWith(
            showNsfwContent: false,
            isVerifying: false,
            errorMessage: 'NSFW content is disabled in settings',
          ),
        );
        return false;
      }
      emit(
        state.copyWith(
          showNsfwContent: true,
          isVerifying: false,
          watchAdultSessionGranted: true,
          errorMessage: null,
        ),
      );
      logInfo('Adult session unlocked via biometric');
      return true;
    } catch (e, stackTrace) {
      handleError(e, stackTrace, 'unlock adult with biometric');
      if (!isClosed) {
        emit(state.copyWith(isVerifying: false, errorMessage: e.toString()));
      }
      return false;
    }
  }

  /// Revokes the in-memory adult session (drawer lock action, revocation
  /// events). The persisted preference is untouched.
  void lockAdultSession() {
    if (state.watchAdultSessionGranted || state.errorMessage != null) {
      emit(state.copyWith(watchAdultSessionGranted: false, errorMessage: null));
    }
    logInfo('Adult session locked');
  }

  /// Whether [sourceId] passes the active watch-role filter. Reading and
  /// mixed (non-pure-watching) sources always pass — roles only narrow the
  /// pure-watching shelf, they never hide reading.
  bool matchesActiveRole(String sourceId) {
    final role = state.activeRole;
    if (role == null) return true;
    final sourceRole = _profileResolver.roleFor(sourceId);
    if (sourceRole == null) return true;
    return sourceRole == role;
  }

  /// Whether [sourceId] may be used in the watch experience right now.
  /// Non-pure-watching (reading/mixed) sources are always allowed here —
  /// they are filtered by role selection elsewhere, never by this lock —
  /// so the watch gate can never lock reading.
  bool canAccessSource(String sourceId) {
    if (!_profileResolver.isPureWatchingSource(sourceId)) return true;
    if (_profileResolver.exposureFor(sourceId).requiresAdultUnlock) {
      return state.isAdultUnlocked;
    }
    return true;
  }

  String? _firstSfwWatchSource() {
    for (final source in _registry.allSources) {
      if (_isSourceDisabled?.call(source.id) ?? false) continue;
      if (!_profileResolver.isPureWatchingSource(source.id)) continue;
      if (_profileResolver.exposureFor(source.id) == WatchExposure.sfw) {
        return source.id;
      }
    }
    return null;
  }

  String? _firstReadingSourceId() {
    for (final source in _registry.allSources) {
      if (_isSourceDisabled?.call(source.id) ?? false) continue;
      if (!_profileResolver.isPureWatchingSource(source.id)) {
        return source.id;
      }
    }
    return null;
  }

  Future<bool> _defaultBiometricAuth() async {
    try {
      final auth = LocalAuthentication();
      return await auth.authenticate(localizedReason: 'Unlock 18+ videos');
    } catch (_) {
      return false;
    }
  }
}
