import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/services/request_deduplication_service.dart';

void main() {
  setUp(() {
    // RequestDeduplicationService resolves a Logger from GetIt at construction.
    if (!GetIt.I.isRegistered<Logger>()) {
      GetIt.I.registerSingleton<Logger>(
        Logger(level: Level.off),
        dispose: (_) {},
      );
    }
  });

  test(
    'cancelling one waiter does not cancel shared token; last does',
    () async {
      final svc = RequestDeduplicationService();
      CancelToken? shared;
      final gate = Completer<String>();

      Future<String> request(CancelToken token) async {
        shared = token;
        token.whenCancel.then((_) {
          if (!gate.isCompleted) {
            gate.completeError(StateError('transport cancelled'));
          }
        });
        return gate.future;
      }

      final ownerToken = CancelToken();
      final waiterToken = CancelToken();
      final fOwner = svc.deduplicate<String>(
        'k-refcount',
        request,
        cancelToken: ownerToken,
      );
      final fWaiter = svc.deduplicate<String>(
        'k-refcount',
        request,
        cancelToken: waiterToken,
      );

      waiterToken.cancel('waiter leaves');
      await expectLater(
        fWaiter,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(
        shared!.isCancelled,
        isFalse,
        reason: 'one waiter leaving must not kill the shared transport',
      );

      ownerToken.cancel('owner leaves');
      await expectLater(fOwner, throwsA(isA<DioException>()));
      expect(
        shared!.isCancelled,
        isTrue,
        reason: 'last active waiter cancels the upstream token',
      );
    },
  );

  test('remaining waiter still receives result after peer cancels', () async {
    final svc = RequestDeduplicationService();
    final gate = Completer<String>();

    Future<String> request(CancelToken token) async {
      token.whenCancel.then((_) {
        if (!gate.isCompleted) {
          gate.completeError(StateError('transport cancelled'));
        }
      });
      return gate.future;
    }

    final ownerToken = CancelToken();
    final waiterToken = CancelToken();
    final fOwner = svc.deduplicate<String>(
      'k-peer',
      request,
      cancelToken: ownerToken,
    );
    final fWaiter = svc.deduplicate<String>(
      'k-peer',
      request,
      cancelToken: waiterToken,
    );

    waiterToken.cancel('waiter leaves');
    await expectLater(fWaiter, throwsA(isA<DioException>()));
    gate.complete('ok');
    expect(await fOwner, 'ok');
  });

  test('timeout cancels the underlying shared token', () async {
    final svc = RequestDeduplicationService();
    CancelToken? shared;

    final f = svc.deduplicate<String>('k-timeout', (token) async {
      shared = token;
      await Completer<void>().future; // hanging transport
      return 'never';
    }, timeout: const Duration(milliseconds: 60));

    await expectLater(f, throwsA(isA<TimeoutException>()));
    expect(
      shared!.isCancelled,
      isTrue,
      reason: 'Future.timeout alone leaves Cronet running; token must fire',
    );
  });

  test('caller after last-waiter cancel starts a fresh request', () async {
    final svc = RequestDeduplicationService();
    var calls = 0;
    final gate = Completer<String>();

    // Transport ignores its token, so the cancelled entry outlives
    // the waiter that aborted it.
    Future<String> hanging(CancelToken token) async {
      calls++;
      return gate.future;
    }

    final ownerToken = CancelToken();
    final first = svc.deduplicate<String>(
      'k-evict',
      hanging,
      cancelToken: ownerToken,
    );
    ownerToken.cancel('owner leaves');
    await expectLater(
      first,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );

    final result = await svc.deduplicate<String>('k-evict', (token) async {
      calls++;
      return 'fresh';
    });
    expect(result, 'fresh');
    expect(calls, 2);

    gate.complete('stale');
    await Future<void>.delayed(Duration.zero);
  });
}
