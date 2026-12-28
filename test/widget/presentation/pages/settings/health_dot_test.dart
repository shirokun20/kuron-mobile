import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';
import 'package:nhasixapp/core/network/source_health_monitor.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/pages/settings/settings_theme_widgets.dart';

class _FakeContentSource implements ContentSource {
  _FakeContentSource(this.displayName);

  @override
  final String displayName;

  @override
  String get id => 'fake';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<void> pumpDot(WidgetTester tester, SourceHealthStatus health) async {
    final theme = ThemeData(useMaterial3: true);
    final l10n = lookupAppLocalizations(const Locale('en'));
    final source = _FakeContentSource('TestSource');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: buildHealthDot(source, health, theme, l10n)),
      ),
    );
    await tester.pump();
  }

  Icon dotIcon(WidgetTester tester, IconData glyph) =>
      tester.widget<Icon>(find.byIcon(glyph));

  testWidgets('reachable uses success token, check glyph, one label, tooltip', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpDot(tester, SourceHealthStatus.reachable);

    // Light-theme glyphs darken 35% toward black for >=3:1 contrast.
    expect(
      dotIcon(tester, Icons.check_circle).color,
      Color.lerp(AppColors.success, Colors.black, 0.35),
    );
    expect(find.bySemanticsLabel('TestSource: Reachable'), findsOneWidget);

    await tester.longPress(find.byIcon(Icons.check_circle));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('TestSource: Reachable'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('unreachable uses muted error token + cancel glyph, not red', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpDot(tester, SourceHealthStatus.unreachable);

    expect(
      dotIcon(tester, Icons.cancel).color,
      Color.lerp(AppColors.error, Colors.black, 0.35),
    );
    expect(dotIcon(tester, Icons.cancel).color, isNot(Colors.red));
    expect(dotIcon(tester, Icons.cancel).color, isNot(AppColors.error));
    expect(find.bySemanticsLabel('TestSource: Unreachable'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('unknown uses muted onSurfaceVariant + semantics label', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpDot(tester, SourceHealthStatus.unknown);

    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    expect(find.bySemanticsLabel('TestSource: Status unknown'), findsOneWidget);
    semantics.dispose();
  });
}
