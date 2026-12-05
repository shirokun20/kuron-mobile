import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/repositories/app_lock_repository.dart';
import 'package:nhasixapp/presentation/cubits/app_lock/app_lock_cubit.dart';
import 'package:nhasixapp/presentation/cubits/app_lock/app_lock_state.dart';

class MockAppLockRepository extends Mock implements AppLockRepository {}

class MockLogger extends Mock implements Logger {}

String hashPin(String pin) => sha256.convert(utf8.encode(pin)).toString();

void main() {
  late AppLockCubit cubit;
  late MockAppLockRepository repository;
  late MockLogger logger;

  // Explicit counters avoid mocktail's verify() consuming recorded calls.
  late bool sessionActive;
  late int sessionChecks;
  late int pinHashReads;

  setUp(() {
    sessionActive = false;
    sessionChecks = 0;
    pinHashReads = 0;
    repository = MockAppLockRepository();
    logger = MockLogger();
    when(() => logger.i(any())).thenAnswer((_) {});
    when(() => logger.d(any())).thenAnswer((_) {});
    when(() => logger.w(any())).thenAnswer((_) {});
    when(
      () => logger.e(
        any(),
        error: any(named: 'error'),
        stackTrace: any(named: 'stackTrace'),
      ),
    ).thenAnswer((_) {});
    when(() => repository.getPinEnabled()).thenAnswer((_) async => true);
    when(() => repository.getPinHash()).thenAnswer((_) async {
      pinHashReads++;
      return hashPin('123456');
    });
    when(() => repository.getBiometricEnabled()).thenAnswer((_) async => false);
    when(() => repository.isBiometricAvailable()).thenAnswer((_) async => true);
    when(() => repository.isSessionActive()).thenAnswer((_) async {
      sessionChecks++;
      return sessionActive;
    });
    when(() => repository.saveSessionExpiry(any())).thenAnswer((_) async {});
    when(() => repository.clearSession()).thenAnswer((_) async {});
    when(() => repository.clear()).thenAnswer((_) async {});
    when(() => repository.setBiometricAvailable(any()))
        .thenAnswer((_) async {});
  });

  tearDown(() async {
    await cubit.close();
  });

  AppLockCubit createCubit() =>
      AppLockCubit(appLockRepository: repository, logger: logger);

  group('cold-start session', () {
    test('active session unlocks and its timer locks on expiry', () {
      fakeAsync((async) {
        sessionActive = true;
        cubit = createCubit();
        cubit.init();
        async.flushMicrotasks();

        final ready = cubit.state as AppLockReady;
        expect(ready.isLocked, isFalse);
        // A persisted expiry must be reused, not silently extended.
        verifyNever(() => repository.saveSessionExpiry(any()));

        sessionActive = false;
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();

        expect((cubit.state as AppLockReady).isLocked, isTrue);
        expect(sessionChecks, greaterThanOrEqualTo(2));
      });
    });

    test('timer stops once the gate is locked', () {
      fakeAsync((async) {
        sessionActive = true;
        cubit = createCubit();
        cubit.init();
        async.flushMicrotasks();

        sessionActive = false;
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();
        expect((cubit.state as AppLockReady).isLocked, isTrue);
        final checksAtLock = sessionChecks;

        async.elapse(const Duration(seconds: 90));
        async.flushMicrotasks();
        expect(sessionChecks, checksAtLock);
      });
    });
  });

  group('recheckSession', () {
    test('locks when the persisted session has expired', () async {
      sessionActive = true;
      cubit = createCubit();
      await cubit.init();
      expect((cubit.state as AppLockReady).isLocked, isFalse);

      sessionActive = false;
      await cubit.recheckSession();
      expect((cubit.state as AppLockReady).isLocked, isTrue);
    });

    test('fails closed when the expiry cannot be read', () async {
      sessionActive = true;
      cubit = createCubit();
      await cubit.init();

      when(() => repository.isSessionActive()).thenThrow(Exception('storage'));
      await cubit.recheckSession();
      expect((cubit.state as AppLockReady).isLocked, isTrue);
    });

    test('does nothing while already locked', () async {
      cubit = createCubit();
      await cubit.init();
      expect((cubit.state as AppLockReady).isLocked, isTrue);

      final checksBefore = sessionChecks;
      await cubit.recheckSession();
      expect(sessionChecks, checksBefore);
    });
  });

  group('verifyPin rate limit', () {
    test('five consecutive failures pause further PIN verification', () async {
      cubit = createCubit();
      await cubit.init();
      final readsBefore = pinHashReads;

      for (var i = 0; i < 5; i++) {
        expect(await cubit.verifyPin('wrong'), isFalse);
      }
      expect(pinHashReads, readsBefore + 5);

      // Even the correct PIN is refused during the 30s cooldown, and the
      // repository is not touched.
      expect(await cubit.verifyPin('123456'), isFalse);
      expect(pinHashReads, readsBefore + 5);
    });

    test('a successful PIN resets the consecutive failure count', () async {
      cubit = createCubit();
      await cubit.init();

      for (var i = 0; i < 4; i++) {
        expect(await cubit.verifyPin('wrong'), isFalse);
      }
      expect(await cubit.verifyPin('123456'), isTrue);

      for (var i = 0; i < 4; i++) {
        expect(await cubit.verifyPin('wrong'), isFalse);
      }
      // Without the reset this sixth consecutive failure would trip the
      // cooldown and the correct PIN would be refused.
      expect(await cubit.verifyPin('123456'), isTrue);
    });
  });
}
