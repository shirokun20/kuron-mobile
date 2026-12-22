import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/pages/settings/backup_flow.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    if (!GetIt.instance.isRegistered<Logger>()) {
      GetIt.instance.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  Widget app(Widget home) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: home),
  );

  testWidgets('run settling before first dialog frame does not strand dialog', (
    tester,
  ) async {
    late Future<int?> flow;
    final labels = <String, String>{'favorites': 'Favorites'};

    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () {
              flow = runBackupProgressFlow<int>(
                context: context,
                title: 'Backup',
                labels: labels,
                run: (onProgress) async {
                  onProgress('favorites', 1, 1);
                  return 42;
                },
              );
            },
            child: const Text('start'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('start'));
    await tester.pumpAndSettle();

    expect(await flow, 42);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('throwing run closes dialog and surfaces via caller null', (
    tester,
  ) async {
    late Future<int?> flow;

    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () {
              flow = runBackupProgressFlow<int>(
                context: context,
                title: 'Backup',
                labels: const {'favorites': 'Favorites'},
                run: (onProgress) async => throw StateError('boom'),
              );
            },
            child: const Text('start'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('start'));
    await tester.pumpAndSettle();

    expect(await flow, isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('synchronous throw from run still closes dialog and disposes', (
    tester,
  ) async {
    late Future<int?> flow;

    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () {
              flow = runBackupProgressFlow<int>(
                context: context,
                title: 'Backup',
                labels: const {'favorites': 'Favorites'},
                // Synchronous throw (not an async error): must be funneled
                // into settle via Future.sync, never bypass disposal.
                run: (onProgress) => throw StateError('sync boom'),
              );
            },
            child: const Text('start'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('start'));
    await tester.pumpAndSettle();

    expect(await flow, isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dead-context showDialog throw cannot write disposed notifier', (
    tester,
  ) async {
    late BuildContext captured;
    final gate = Completer<int>();

    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Unmount the host so `captured` is defunct, then start the flow:
    // showDialog throws synchronously inside the try/finally.
    await tester.pumpWidget(app(const SizedBox.shrink()));
    await tester.pump();

    final flow = runBackupProgressFlow<int>(
      context: captured,
      title: 'Backup',
      labels: const {'favorites': 'Favorites'},
      run: (onProgress) async {
        final value = await gate.future;
        // Emits AFTER the finally disposed the notifier (dialog creation
        // threw): must be a guarded no-op, never a disposed-write throw.
        onProgress('favorites', 1, 1);
        return value;
      },
    );
    // Attach error expectation promptly to avoid unhandled-error noise.
    final expectation = expectLater(flow, throwsA(anything));

    await tester.pump();
    gate.complete(7);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await expectation;
    expect(tester.takeException(), isNull);
  });

  testWidgets('early host dismissal still settles without dispose errors', (
    tester,
  ) async {
    late Future<int?> flow;
    final gate = Completer<int>();

    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () {
              flow = runBackupProgressFlow<int>(
                context: context,
                title: 'Backup',
                labels: const {'favorites': 'Favorites'},
                run: (onProgress) => gate.future,
              );
            },
            child: const Text('start'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('start'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AlertDialog), findsOneWidget);

    // Remove the host subtree while the task is still running, then let
    // the task settle: notifier disposal must happen only afterwards.
    await tester.pumpWidget(app(const SizedBox.shrink()));
    await tester.pump();
    gate.complete(7);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Flow completes (null: caller context gone) with no framework error.
    await expectLater(flow, completes);
    expect(tester.takeException(), isNull);
  });
}
