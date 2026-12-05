import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:local_auth/local_auth.dart';
import 'package:nhasixapp/domain/repositories/app_lock_repository.dart';

import '../base/base_cubit.dart';
import 'app_lock_state.dart';

class AppLockCubit extends BaseCubit<AppLockState> {
  AppLockCubit({
    required AppLockRepository appLockRepository,
    required super.logger,
    this._biometricAuth,
  }) : _repository = appLockRepository,
       super(initialState: const AppLockLoading());

  final AppLockRepository _repository;
  final Future<bool> Function()? _biometricAuth;
  LocalAuthentication? _localAuth;
  bool _inited = false;
  Timer? _sessionTimer;

  static const _sessionDuration = Duration(minutes: 10);
  static const _sessionCheckInterval = Duration(seconds: 30);

  // Consecutive failed PIN attempts trigger a cooldown to stop brute force.
  static const _maxFailedAttempts = 5;
  static const _failureCooldown = Duration(seconds: 30);
  int _failedAttempts = 0;
  DateTime? _failureCooldownUntil;

  // Call after splash completes. Checks session first — if session active,
  // gate is unlocked. Otherwise shows PIN/biometric unlock.
  Future<void> init() async {
    // Allow the fail-closed recovery screen to retry after an init failure.
    if (_inited && state is! AppLockError) return;
    _inited = true;
    try {
      logInfo('Loading app lock');
      emit(const AppLockLoading());

      final isPinEnabled = await _repository.getPinEnabled();
      final pinHash = await _repository.getPinHash();
      final hasPin = pinHash != null && pinHash.isNotEmpty;
      final isBiometricEnabled = await _repository.getBiometricEnabled();
      bool biometricAvailable = await _repository.isBiometricAvailable();

      if (!biometricAvailable) {
        biometricAvailable = await _checkBiometricSupport();
        if (biometricAvailable) {
          await _repository.setBiometricAvailable(true);
        }
      }

      // Session check — skip lock if session still active
      final sessionActive = await _repository.isSessionActive();
      final isLocked = !sessionActive && hasPin && isPinEnabled;

      emit(
        AppLockReady(
          isLocked: isLocked,
          isPinEnabled: isPinEnabled,
          isBiometricEnabled: isBiometricEnabled,
          hasPin: hasPin,
          isBiometricAvailable: biometricAvailable,
        ),
      );

      // A persisted active session must still expire after a cold start:
      // reuse the existing expiry and re-arm the periodic check instead of
      // writing a fresh 10-minute expiry.
      if (sessionActive) _startSessionTimer();

      logInfo(
        'App lock: pin=$isPinEnabled bio=$isBiometricEnabled '
        'hasPin=$hasPin locked=$isLocked session=$sessionActive',
      );
    } catch (e, st) {
      logger.e('App lock init failed: $e', error: e, stackTrace: st);
      emit(AppLockError(message: 'Failed to load lock settings'));
    }
  }

  Future<bool> _checkBiometricSupport() async {
    try {
      return await LocalAuthentication().isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  Future<bool> setupPin(String pin) async {
    try {
      final hash = _hashPin(pin);
      await _repository.savePinHash(hash);
      await _repository.setPinEnabled(true);
      await _startSession();
      _emitWith(isLocked: false, isPinEnabled: true, hasPin: true);
      return true;
    } catch (e, st) {
      logger.e('Setup PIN failed: $e', error: e, stackTrace: st);
      return false;
    }
  }

  Future<bool> verifyPin(String pin) async {
    final cooldownUntil = _failureCooldownUntil;
    if (cooldownUntil != null) {
      if (DateTime.now().isBefore(cooldownUntil)) return false;
      // Cooldown elapsed — allow a fresh set of attempts.
      _resetFailedAttempts();
    }
    try {
      final storedHash = await _repository.getPinHash();
      if (storedHash == null || storedHash.isEmpty) return false;
      final correct = _hashPin(pin) == storedHash;
      if (correct) {
        _resetFailedAttempts();
        await _startSession();
        _emitWith(isLocked: false);
      } else {
        _failedAttempts++;
        if (_failedAttempts >= _maxFailedAttempts) {
          _failureCooldownUntil = DateTime.now().add(_failureCooldown);
          _failedAttempts = 0;
          logWarning(
            'Too many failed PIN attempts — pausing verification '
            'for ${_failureCooldown.inSeconds}s',
          );
        }
      }
      return correct;
    } catch (e) {
      return false;
    }
  }

  void _resetFailedAttempts() {
    _failedAttempts = 0;
    _failureCooldownUntil = null;
  }

  Future<bool> changePin(String oldPin, String newPin) async {
    if (!await verifyPin(oldPin)) return false;
    return setupPin(newPin);
  }

  Future<bool> removePin(String pin) async {
    if (!await verifyPin(pin)) return false;
    await _repository.clear();
    _sessionTimer?.cancel();
    _emitWith(
      isLocked: false,
      isPinEnabled: false,
      isBiometricEnabled: false,
      hasPin: false,
    );
    return true;
  }

  Future<void> enableBiometric() async {
    await _repository.setBiometricEnabled(true);
    _emitWith(isBiometricEnabled: true);
  }

  Future<void> disableBiometric() async {
    await _repository.setBiometricEnabled(false);
    _emitWith(isBiometricEnabled: false);
  }

  Future<bool> authenticateBiometric() async {
    try {
      if (_biometricAuth != null) return await _biometricAuth();
      _localAuth ??= LocalAuthentication();
      final authed = await _localAuth!
          .authenticate(
            localizedReason: 'Unlock Kuron',
            biometricOnly: true,
            sensitiveTransaction: false,
          )
          .timeout(const Duration(seconds: 15), onTimeout: () => false);
      if (authed) {
        // A successful biometric unlock also breaks the failed-PIN streak.
        _resetFailedAttempts();
        await _startSession();
        _emitWith(isLocked: false);
      }
      return authed;
    } catch (e) {
      logWarning('Biometric auth failed: $e');
      return false;
    }
  }

  // Start a new session — after this, [isSessionActive] returns true
  // for [_sessionDuration]. Gate skips lock during active session.
  Future<void> _startSession() async {
    final expiry = DateTime.now().add(_sessionDuration);
    await _repository.saveSessionExpiry(expiry);
    _startSessionTimer();
    logInfo('Session started until $expiry');
  }

  // Re-arms the periodic check without overwriting a persisted expiry — used
  // on cold start when a session is still active.
  void _startSessionTimer() {
    _sessionTimer?.cancel();
    _sessionTimer = Timer.periodic(
      _sessionCheckInterval,
      (_) => _checkSession(),
    );
  }

  void _checkSession() {
    final s = state;
    if (s is! AppLockReady || s.isLocked) {
      _sessionTimer?.cancel();
      return;
    }
    unawaited(recheckSession());
  }

  // Re-evaluates the persisted session. Public so the gate can call it on
  // app resume, when timers do not run while suspended.
  Future<void> recheckSession() async {
    final s = state;
    if (s is! AppLockReady || s.isLocked) return;
    bool active;
    try {
      active = await _repository.isSessionActive();
    } catch (e, st) {
      logger.e('Session check failed: $e', error: e, stackTrace: st);
      active = false; // Fail closed when expiry cannot be verified.
    }
    if (!active && state is AppLockReady && !(state as AppLockReady).isLocked) {
      _sessionTimer?.cancel();
      _emitWith(isLocked: true);
      logInfo('Session expired — locked');
    }
  }

  void _emitWith({
    bool? isLocked,
    bool? isPinEnabled,
    bool? isBiometricEnabled,
    bool? hasPin,
    bool? isBiometricAvailable,
  }) {
    final s = state;
    if (s is! AppLockReady) return;
    emit(
      s.copyWith(
        isLocked: isLocked,
        isPinEnabled: isPinEnabled,
        isBiometricEnabled: isBiometricEnabled,
        hasPin: hasPin,
        isBiometricAvailable: isBiometricAvailable,
      ),
    );
  }

  @override
  Future<void> close() {
    _sessionTimer?.cancel();
    return super.close();
  }

  String _hashPin(String pin) => sha256.convert(utf8.encode(pin)).toString();
}
