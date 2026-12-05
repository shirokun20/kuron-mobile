import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nhasixapp/core/utils/tag_color_palette.dart';
import 'package:nhasixapp/domain/entities/entities.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/widgets/filter_item_card_widget.dart';

// Focused test for task 2.5 taxonomy colors: explicit genre entries stay
// distinct from category and tag in both modes, unclassified/unknown fall
// back to neutral, and FilterItemCard routes its type badge through the
// shared palette used by content cards and Detail.
void main() {
  group('TagColorPalette taxonomy kinds', () {
    test('genre is explicit and distinct from category and tag', () {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final genre = TagColorPalette.resolve('genre', brightness: brightness);
        final category = TagColorPalette.resolve(
          'category',
          brightness: brightness,
        );
        final tag = TagColorPalette.resolve('tag', brightness: brightness);
        expect(genre, isNot(category));
        expect(genre, isNot(tag));
      }
      expect(
        TagColorPalette.resolve('genre', brightness: Brightness.light),
        const Color(0xFF8E6FB8),
      );
      expect(
        TagColorPalette.resolve('genre', brightness: Brightness.dark),
        const Color(0xFFA98FD4),
      );
    });

    test('unclassified and unknown fall back to neutral', () {
      expect(
        TagColorPalette.resolve('unclassified', brightness: Brightness.light),
        const Color(0xFF9B9B9B),
      );
      expect(
        TagColorPalette.resolve('unknown', brightness: Brightness.dark),
        const Color(0xFF8E8E93),
      );
      expect(
        TagColorPalette.resolve('unclassified', brightness: Brightness.dark),
        TagColorPalette.resolve('unknown', brightness: Brightness.dark),
      );
    });
  });

  group('FilterItemCard shared palette routing', () {
    testWidgets('genre badge uses the shared palette color', (tester) async {
      const genre = Color(0xFF8E6FB8);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.light(),
          home: Scaffold(
            body: FilterItemCard(
              tag: const Tag(id: 1, name: 'Action', type: 'genre', count: 3),
              isIncluded: false,
              isExcluded: false,
              onTap: () {},
              onInclude: () {},
              onExclude: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      final badge = find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.style?.color == genre &&
            widget.style?.fontWeight == FontWeight.w600,
      );
      expect(badge, findsOneWidget);
    });
  });
}
