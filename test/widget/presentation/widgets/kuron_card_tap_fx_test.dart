import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nhasixapp/domain/entities/user_preferences.dart';
import 'package:nhasixapp/presentation/cubits/settings/settings_cubit.dart';
import 'package:nhasixapp/presentation/widgets/kuron_card_tap_fx.dart';

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

void main() {
  late _MockSettingsCubit settingsCubit;

  setUp(() {
    settingsCubit = _MockSettingsCubit();
  });

  Widget host({
    required String fxMode,
    required VoidCallback onTap,
    bool disableAnimations = false,
    double width = 160,
  }) {
    when(() => settingsCubit.state).thenReturn(
      SettingsLoaded(
        preferences: UserPreferences(kuronFxMode: fxMode),
        lastUpdated: DateTime(2026, 12, 26),
      ),
    );
    return BlocProvider<SettingsCubit>.value(
      value: settingsCubit,
      child: MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: 200,
                child: KuronCardTapFx(
                  borderRadius: BorderRadius.circular(14),
                  onTap: onTap,
                  child: const ColoredBox(color: Colors.brown),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('triggers InkWell and Sakuga micro-burst when VFX enabled', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(host(fxMode: 'standard', onTap: () => tapped++));

    expect(find.byKey(const Key('kuronCardInkWell')), findsOneWidget);
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsNothing);

    await tester.tap(find.byKey(const Key('kuronCardInkWell')));
    await tester.pump(const Duration(milliseconds: 60));

    expect(tapped, 1);
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('skips Sakuga burst when Efek Visual is quiet/off', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(host(fxMode: 'quiet', onTap: () => tapped++));

    await tester.tap(find.byKey(const Key('kuronCardInkWell')));
    await tester.pump(const Duration(milliseconds: 60));

    expect(tapped, 1);
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsNothing);
  });

  testWidgets('skips Sakuga burst when reduced motion is enabled', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(
      host(fxMode: 'standard', disableAnimations: true, onTap: () => tapped++),
    );

    await tester.tap(find.byKey(const Key('kuronCardInkWell')));
    await tester.pump(const Duration(milliseconds: 60));

    expect(tapped, 1);
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsNothing);
  });

  testWidgets('disposes cleanly mid-animation with no errors', (tester) async {
    await tester.pumpWidget(host(fxMode: 'standard', onTap: () {}));
    await tester.tap(find.byKey(const Key('kuronCardInkWell')));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsOneWidget);

    // Unmount mid-animation
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('canceled drag clears tapOrigin and leaves no stuck burst', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(host(fxMode: 'standard', onTap: () => tapped++));

    final rect = tester.getRect(find.byKey(const Key('kuronCardInkWell')));
    final gesture = await tester.startGesture(
      rect.topLeft + const Offset(20, 20),
    );
    await tester.pump(const Duration(milliseconds: 40));
    // Drag off the card to cancel tap.
    await gesture.moveBy(const Offset(0, 250));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.up();
    await tester.pump();

    expect(tapped, 0);
    expect(find.byKey(const Key('kuronCardSakugaBurst')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
