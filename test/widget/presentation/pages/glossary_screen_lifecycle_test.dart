import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/domain/entities/glossary.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/pages/settings/glossary_screen.dart';

class _GatedGlossaryRepository implements GlossaryRepository {
  final entry = const GlossaryEntry(
    id: '1',
    sourceText: 'hello',
    translatedText: 'halo',
    contentId: '',
    pageIndex: 0,
    timestamp: 1,
  );
  final Completer<void> deleteGate = Completer<void>();
  bool deleted = false;

  @override
  Future<List<GlossaryEntry>> getAll() async => deleted ? const [] : [entry];

  @override
  Future<void> save(GlossaryEntry entry) async {}

  @override
  Future<void> delete(String id) async {
    await deleteGate.future;
    deleted = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('unmounting during delete does not setState after dispose', (
    tester,
  ) async {
    final repo = _GatedGlossaryRepository();
    GetIt.instance.registerSingleton<GlossaryRepository>(repo);
    addTearDown(() async {
      await GetIt.instance.unregister<GlossaryRepository>();
    });

    Widget app(Widget home) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

    await tester.pumpWidget(app(const GlossaryScreen()));
    await tester.pumpAndSettle();
    expect(find.text('hello'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pump();

    // Leave while delete is still in flight, then let it finish.
    await tester.pumpWidget(app(const SizedBox.shrink()));
    await tester.pump();
    repo.deleteGate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
  });
}
