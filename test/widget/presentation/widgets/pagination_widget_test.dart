import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/widgets/pagination_widget.dart';

void main() {
  Future<List<int>> pumpPagination(
    WidgetTester tester, {
    bool showPageInput = true,
  }) async {
    final pages = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: Scaffold(
          body: PaginationWidget(
            currentPage: 1,
            totalPages: 10,
            hasNext: true,
            hasPrevious: false,
            onNextPage: () {},
            onPreviousPage: () {},
            onGoToPage: pages.add,
            showPageInput: showPageInput,
          ),
        ),
      ),
    );
    await tester.pump();
    return pages;
  }

  testWidgets('trigger is InkWell ≥48dp with button semantics', (tester) async {
    await pumpPagination(tester);
    final pageText = find.text('Page 1 of 10');
    expect(pageText, findsOneWidget);
    expect(
      find.ancestor(of: pageText, matching: find.byType(InkWell)),
      findsOneWidget,
    );
    // InkWell internally wraps its child in a GestureDetector; the
    // trigger itself is the InkWell (semantics + ink), not a bare one.
    expect(tester.getSize(pageText).height, lessThan(48));
    final ink = find.ancestor(of: pageText, matching: find.byType(InkWell));
    expect(tester.getSize(ink).height, greaterThanOrEqualTo(48));
    final buttonSemantics = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.button == true &&
          (w.properties.label ?? '').contains('Go to'),
    );
    expect(buttonSemantics, findsOneWidget);
    expect(
      tester.widget<Semantics>(buttonSemantics).properties.label,
      contains('Go to'),
    );
  });

  testWidgets('valid page pops and callbacks once; invalid keeps dialog open', (
    tester,
  ) async {
    final pages = await pumpPagination(tester);
    await tester.tap(find.text('Page 1 of 10'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(FilledButton), findsWidgets);
    expect(find.byType(ElevatedButton), findsNothing);

    final shape = tester.widget<AlertDialog>(find.byType(AlertDialog)).shape;
    expect(
      shape,
      isA<RoundedRectangleBorder>().having(
        (s) => (s.borderRadius as BorderRadius).topLeft.x,
        'radius',
        20,
      ),
    );
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.textAlign, TextAlign.center);
    expect(field.decoration?.filled, isTrue);
    expect(
      (field.decoration!.border as OutlineInputBorder).borderRadius.topLeft.x,
      12,
    );

    await tester.enterText(find.byType(TextField), '0');
    await tester.tap(find.widgetWithText(FilledButton, 'Go'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(pages, isEmpty);

    await tester.enterText(find.byType(TextField), '3');
    await tester.tap(find.widgetWithText(FilledButton, 'Go'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(pages, [3]);
  });

  testWidgets('showPageInput false: no button semantics on page info', (
    tester,
  ) async {
    await pumpPagination(tester, showPageInput: false);
    final pageText = find.text('Page 1 of 10');
    expect(find.byType(AlertDialog), findsNothing);
    final ink = find.ancestor(of: pageText, matching: find.byType(InkWell));
    expect(ink, findsWidgets);
    await tester.tap(pageText);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
