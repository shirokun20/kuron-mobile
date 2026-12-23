import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/utils/kuron_motion_policy.dart';
import 'package:nhasixapp/presentation/widgets/kuron_components.dart';
import 'package:nhasixapp/presentation/widgets/kuron_sfx_words.dart';
import 'package:nhasixapp/presentation/widgets/pagination_widget.dart';

import 'kuron_fx_p2_support.dart';

/// KuronFxScope reader gating, clamped/anchored bursts, locked SFX words
/// (BYAR! checkbox, MANTAP! mid-progress, wordless inputs), toast landing
/// painter + X-only streak scale, and the thin canonical components.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(setUpFxChannel);
  tearDown(() {
    KuronToast.dismiss();
    tearDownFxChannel();
  });

  Widget triggerButton({bool wrapped = false}) {
    final button = Builder(
      builder: (context) => TextButton(
        onPressed: () => KuronFx.trigger(context, kind: KuronFxKind.favorite),
        child: const Text('fire'),
      ),
    );
    return Scaffold(
      body: Center(
        child: wrapped ? KuronFxScope(isReader: true, child: button) : button,
      ),
    );
  }

  testWidgets(
    'KuronFxScope(isReader: true) blocks FX without manual isReader',
    (tester) async {
      final injected = await pumpFxApp(
        tester,
        mode: KuronFxMode.standard,
        home: triggerButton(wrapped: true),
      );
      await tester.tap(find.text('fire'));
      await tester.pump();
      expect(KuronFx.activeController!.activeEntryCount, 0);
      expect(maybePainterOf(tester), isNull);
      await settleAndClose(tester, injected);
    },
  );

  testWidgets('same trigger outside a reader scope fires', (tester) async {
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: triggerButton(),
    );
    await tester.tap(find.text('fire'));
    await tester.pump();
    expect(KuronFx.activeController!.activeEntryCount, 1);
    expect(painterOf(tester).kind, KuronFxKind.favorite);
    await settleAndClose(tester, injected);
  });

  test('word width is clamped on wide targets', () {
    expect(KuronFxOverlayPainter.wordWidthFor(320, 1.75), 280);
    expect(
      KuronFxOverlayPainter.wordWidthFor(320, 1.75),
      KuronFxOverlayPainter.maxWordWidth,
    );
    expect(KuronFxOverlayPainter.wordWidthFor(100, 1.2), 120);
  });

  test('peak-scaled word stays inside the viewport width', () {
    final fitted = KuronFxOverlayPainter.wordWidthFor(
      1000,
      1.75,
      viewportWidth: 360,
    );
    // Even at the spring's peak overshoot the displayed word plus the
    // safe margins must fit the viewport.
    expect(
      fitted * KuronSfxMotion.peakScale +
          KuronFxOverlayPainter.viewportMargin * 2,
      lessThanOrEqualTo(360),
    );
    expect(fitted, greaterThan(0));
  });

  testWidgets('null targetRect skips the burst (no screen center)', (
    tester,
  ) async {
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: const Scaffold(body: SizedBox.shrink(key: ValueKey('empty'))),
    );
    final context = tester.element(find.byKey(const ValueKey('empty')));
    KuronFx.trigger(context, kind: KuronFxKind.favorite);
    await tester.pump();
    expect(KuronFx.activeController!.activeEntryCount, 0);
    expect(maybePainterOf(tester), isNull);
    await settleAndClose(tester, injected);
  });

  testWidgets('KuronSquash is plain inside a reader scope', (tester) async {
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: const Scaffold(
        body: KuronFxScope(
          isReader: true,
          child: KuronSquash(child: SizedBox(width: 10, height: 10)),
        ),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(KuronSquash),
        matching: find.byType(Transform),
      ),
      findsNothing,
    );
    await settleAndClose(tester, injected);
  });

  testWidgets('KuronSquash is plain when Efek Visual is off (quiet)', (
    tester,
  ) async {
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.quiet,
      home: const Scaffold(
        body: KuronSquash(child: SizedBox(width: 10, height: 10)),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(KuronSquash),
        matching: find.byType(Transform),
      ),
      findsNothing,
    );
    await settleAndClose(tester, injected);
  });

  testWidgets('toast landing painter renders and streak scales X-only', (
    tester,
  ) async {
    final injected = await pumpFxApp(tester, mode: KuronFxMode.standard);
    final context = tester.element(find.byType(Scaffold));
    KuronToast.show(context, message: 'landed');
    await tester.pump(const Duration(milliseconds: 80));

    // Mid-streak: Transform stretches X only (Y stays at hideScale = 1).
    final toastTransform = tester.widget<Transform>(
      find.ancestor(of: find.text('landed'), matching: find.byType(Transform)),
    );
    expect(toastTransform.transform.entry(1, 1), 1.0);
    expect(
      toastTransform.transform.entry(0, 0),
      greaterThan(toastTransform.transform.entry(1, 1)),
    );

    // After touchdown the streak painter's landing branch must be mounted.
    await tester.pump(const Duration(milliseconds: 500));
    // Frame quantization can land a hair below touchdown; settle well
    // inside the landing window (still < show + land).
    await tester.pump(const Duration(milliseconds: 120));
    final landing = find.byWidgetPredicate((widget) {
      if (widget is! CustomPaint) return false;
      final painter = widget.painter;
      if (painter == null) return false;
      if (!painter.runtimeType.toString().contains('Streak')) return false;
      final progress = (painter as dynamic).progress as double;
      return progress >= 1;
    });
    expect(landing, findsOneWidget);
    expect(tester.takeException(), isNull);

    // Landing geometry is clamped inside the painted width: particles at
    // the far left/right edges stay on-screen instead of clipping away.
    final landingPainter = tester.widget<CustomPaint>(landing).painter!;
    expect((landingPainter as dynamic).clampX(-500.0, 360.0), 8.0);
    expect((landingPainter as dynamic).clampX(1000.0, 360.0), 352.0);
    expect((landingPainter as dynamic).clampX(180.0, 360.0), 180.0);

    await tester.pump(KuronToast.totalDuration);
    await settleAndClose(tester, injected);
  });

  testWidgets('MANTAP! fires once mid-progress and re-arms below 0.3', (
    tester,
  ) async {
    final progress = ValueNotifier<double>(0.1);
    addTearDown(progress.dispose);
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 240,
            child: ValueListenableBuilder<double>(
              valueListenable: progress,
              builder: (context, value, _) => KuronSakugaProgressBar(
                progress: value,
                height: 44,
                borderRadius: BorderRadius.circular(12),
                color: Colors.pink,
                backgroundColor: Colors.black12,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final controller = KuronFx.activeController!;
    final baseline = controller.burstCount;

    // Cross into the band: exactly one MANTAP! burst.
    progress.value = 0.5;
    await tester.pump();
    await tester.pump();
    expect(controller.burstCount, baseline + 1);
    expect(painterOf(tester).kind, KuronFxKind.progressMid);
    expect(painterOf(tester).wordSpec?.word.name, 'MANTAP!');

    // Still in band: no spam.
    progress.value = 0.7;
    await tester.pump();
    await tester.pump();
    expect(controller.burstCount, baseline + 1);

    // Drop below threshold (restart), cross again: fires again.
    progress.value = 0.1;
    await tester.pump();
    progress.value = 0.45;
    await tester.pump();
    await tester.pump();
    expect(controller.burstCount, baseline + 2);
    expect(painterOf(tester).wordSpec?.word.name, 'MANTAP!');
    await settleAndClose(tester, injected);
  });

  testWidgets('pagination text input submit fires no KLIK burst', (
    tester,
  ) async {
    var landedPage = 0;
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: PaginationWidget(
          currentPage: 1,
          totalPages: 10,
          hasNext: true,
          hasPrevious: false,
          onNextPage: () {},
          onPreviousPage: () {},
          onGoToPage: (page) => landedPage = page,
          showPageInput: true,
        ),
      ),
    );
    await tester.tap(find.text('Page 1 of 10'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '3');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(landedPage, 3);
    expect(KuronFx.activeController!.activeEntryCount, 0);
    expect(maybePainterOf(tester), isNull);
    await settleAndClose(tester, injected);
  });

  testWidgets('KuronButton fires JEDER anchored; reader scope blocks it', (
    tester,
  ) async {
    var taps = 0;
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Center(
          child: KuronFxScope(
            isReader: true,
            child: KuronButton(
              onPressed: () => taps++,
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pump();
    expect(taps, 1);
    expect(KuronFx.activeController!.activeEntryCount, 0);
    await settleAndClose(tester, injected);
  });

  testWidgets('KuronSwitchTile toggles with wordless beat in standard', (
    tester,
  ) async {
    var value = false;
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => KuronSwitchTile(
            title: 'WiFi only',
            subtitle: 'desc',
            value: value,
            onChanged: (next) => setState(() => value = next),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(value, isTrue);
    // Must fail if the wordless toggle beat is absent.
    expect(KuronFx.activeController!.activeEntryCount, 1);
    expect(maybePainterOf(tester)?.kind, KuronFxKind.toggleOn);
    await settleAndClose(tester, injected);
  });

  testWidgets('KuronButton outside a scope fires anchored JEDER!', (
    tester,
  ) async {
    var taps = 0;
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Center(
          child: KuronButton(onPressed: () => taps++, child: const Text('go')),
        ),
      ),
    );
    final controller = KuronFx.activeController!;
    final baseline = controller.burstCount;
    await tester.tap(find.text('go'));
    await tester.pump();
    expect(taps, 1);
    expect(controller.burstCount, baseline + 1);
    expect(controller.activeEntryCount, 1);
    final painter = painterOf(tester);
    expect(painter.kind, KuronFxKind.favorite);
    expect(painter.wordSpec?.word.name, 'JEDER!');
    expect(painter.targetRect, isNotNull);
    await settleAndClose(tester, injected);
  });

  testWidgets('offstage progress bar crossing the band emits no MANTAP!', (
    tester,
  ) async {
    final progress = ValueNotifier<double>(0.1);
    addTearDown(progress.dispose);
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Offstage(
          offstage: true,
          child: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (context, value, _) => KuronSakugaProgressBar(
              progress: value,
              height: 44,
              borderRadius: BorderRadius.circular(12),
              color: Colors.pink,
              backgroundColor: Colors.black12,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final controller = KuronFx.activeController!;
    final baseline = controller.burstCount;
    progress.value = 0.5;
    await tester.pump();
    await tester.pump();
    expect(controller.burstCount, baseline);
    expect(maybePainterOf(tester), isNull);
    await settleAndClose(tester, injected);
  });

  testWidgets('disabled KuronSlider mounts no FX wrapper', (tester) async {
    final enabled = ValueNotifier<bool>(false);
    addTearDown(enabled.dispose);
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (context, on, _) =>
              KuronSlider(value: 0.5, onChanged: on ? _noopSlider : null),
        ),
      ),
    );
    // Disabled: no drag/CAIR wrapper at all, so no FX can emit.
    expect(find.byType(KuronSliderEffects), findsNothing);
    enabled.value = true;
    await tester.pump();
    expect(find.byType(KuronSliderEffects), findsOneWidget);
    await settleAndClose(tester, injected);
  });

  test('painted word center X is clamped inside the viewport', () {
    // Near the left edge: pushed right so the scaled box fits + margin.
    expect(
      KuronFxOverlayPainter.clampedWordCenterX(20, 200, 360),
      116, // 100 (half) + 16 (margin)
    );
    // Near the right edge: pulled left symmetrically.
    expect(
      KuronFxOverlayPainter.clampedWordCenterX(340, 200, 360),
      244, // 360 - 100 - 16
    );
    // Already inside: untouched.
    expect(KuronFxOverlayPainter.clampedWordCenterX(180, 200, 360), 180);
    // Word wider than the viewport minus margins: center fallback.
    expect(KuronFxOverlayPainter.clampedWordCenterX(0, 400, 360), 180);
    expect(KuronFxOverlayPainter.clampedWordCenterX(999, 400, 360), 180);
  });

  testWidgets('same-frame replacement leaves no orphaned overlay entry', (
    tester,
  ) async {
    final injected = await pumpFxApp(tester, mode: KuronFxMode.standard);
    final context = tester.element(find.byType(Scaffold));
    const rect = Rect.fromLTWH(40, 40, 120, 48);
    // Two bursts in ONE frame: the first entry is inserted but not yet
    // built (mounted == false) when the second replaces it.
    KuronFx.triggerOn(context, rect: rect, kind: KuronFxKind.favorite);
    KuronFx.triggerOn(context, rect: rect, kind: KuronFxKind.rating);
    await tester.pump();
    final controller = KuronFx.activeController!;
    expect(controller.burstCount, 2);
    expect(controller.activeEntryCount, 1);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is KuronFxOverlayPainter,
      ),
      findsOneWidget,
    );
    expect(painterOf(tester).kind, KuronFxKind.rating);
    await settleAndClose(tester, injected);
  });

  testWidgets('toast dismisses cleanly when its host disposes', (tester) async {
    final injected = await pumpFxApp(tester, mode: KuronFxMode.standard);
    final context = tester.element(find.byType(Scaffold));
    KuronToast.show(context, message: 'bye');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(KuronToast.isActive, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(KuronToast.isActive, isFalse);
    expect(KuronFx.activeController, isNull);
    expect(tester.takeException(), isNull);

    for (final cubit in injected) {
      await cubit.close();
    }
  });

  testWidgets('zero-range KuronSlider mounts no FX wrapper', (tester) async {
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: const Scaffold(
        body: KuronSlider(
          value: 0.5,
          min: 0.5,
          max: 0.5,
          onChanged: _noopSlider,
        ),
      ),
    );
    expect(find.byType(KuronSliderEffects), findsNothing);
    await settleAndClose(tester, injected);
  });

  testWidgets('toast stretch settles to 1 at hold inside a 320dp viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 1800);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final injected = await pumpFxApp(tester, mode: KuronFxMode.standard);
    final context = tester.element(find.byType(Scaffold));
    const longMsg =
        'Unduhan dimulai untuk konten dengan judul yang sangat panjang '
        'sekali sehingga membungkus menjadi beberapa baris di layar';
    KuronToast.show(context, message: longMsg);
    // Well into hold (touchdown 0.5s + 0.25s stretch settle).
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pump(const Duration(milliseconds: 900));

    final transform = tester.widget<Transform>(
      find.ancestor(of: find.text(longMsg), matching: find.byType(Transform)),
    );
    // hideScale is 1 during hold, so scaleX == stretch: must be settled.
    expect(transform.transform.entry(0, 0), 1.0);
    expect(transform.transform.entry(1, 1), 1.0);
    // Transformed right edge stays inside the 320dp viewport inset.
    expect(tester.getRect(find.text(longMsg)).right, lessThanOrEqualTo(304));
    expect(tester.takeException(), isNull);

    await tester.pump(KuronToast.totalDuration);
    await settleAndClose(tester, injected);
  });

  testWidgets('squash sees a later quiet flip after isReader restore', (
    tester,
  ) async {
    final paramReader = ValueNotifier<bool>(true);
    final scopeReader = ValueNotifier<bool>(false);
    addTearDown(paramReader.dispose);
    addTearDown(scopeReader.dispose);
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<bool>(
            valueListenable: scopeReader,
            builder: (context, scoped, _) => KuronFxScope(
              isReader: scoped,
              child: ValueListenableBuilder<bool>(
                valueListenable: paramReader,
                builder: (context, explicit, _) => KuronSquash(
                  isReader: explicit,
                  child: const SizedBox(width: 100, height: 50),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Finder squashTransform() => find.descendant(
      of: find.byType(KuronSquash),
      matching: find.byType(Transform),
    );

    // Mounted with explicit isReader:true: plain, but subscribed.
    expect(squashTransform(), findsNothing);

    // Restore: squash animates again at rest scale.
    paramReader.value = false;
    await tester.pump();
    expect(squashTransform(), findsOneWidget);

    // A later quiet-policy change (reader scope on) disables it again —
    // only possible if the true->false transition kept dependencies live.
    scopeReader.value = true;
    await tester.pump();
    expect(squashTransform(), findsNothing);

    scopeReader.value = false;
    await tester.pump();
    expect(squashTransform(), findsOneWidget);
    await settleAndClose(tester, injected);
  });

  testWidgets('squash restores when explicit isReader flips back', (
    tester,
  ) async {
    final reader = ValueNotifier<bool>(true);
    addTearDown(reader.dispose);
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<bool>(
            valueListenable: reader,
            builder: (context, isReader, _) => KuronSquash(
              isReader: isReader,
              child: const SizedBox(width: 100, height: 50),
            ),
          ),
        ),
      ),
    );
    // Explicit isReader (no scope ancestor): plain child, no Transform.
    expect(
      find.descendant(
        of: find.byType(KuronSquash),
        matching: find.byType(Transform),
      ),
      findsNothing,
    );

    reader.value = false;
    await tester.pump();
    final transform = tester.widget<Transform>(
      find.descendant(
        of: find.byType(KuronSquash),
        matching: find.byType(Transform),
      ),
    );
    expect(transform.transform.entry(1, 1), 1.0);
    await settleAndClose(tester, injected);
  });

  testWidgets('host teardown cancels an active burst cleanly', (tester) async {
    final injected = await pumpFxApp(tester, mode: KuronFxMode.standard);
    final context = tester.element(find.byType(Scaffold));
    KuronFx.triggerOn(
      context,
      rect: const Rect.fromLTWH(40, 40, 120, 48),
      kind: KuronFxKind.favorite,
    );
    await tester.pump();
    final captured = KuronFx.activeController!;
    expect(captured.activeEntryCount, 1);
    expect(captured.activeTimerCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(KuronFx.activeController, isNull);
    expect(captured.isDisposed, isTrue);
    expect(captured.activeEntryCount, 0);
    expect(captured.activeTimerCount, 0);
    expect(tester.takeException(), isNull);

    // Close the injected cubits without the fx host harness.
    for (final cubit in injected) {
      await cubit.close();
    }
  });

  testWidgets('squash resets to rest when policy flips quiet mid-press', (
    tester,
  ) async {
    final reader = ValueNotifier<bool>(false);
    addTearDown(reader.dispose);
    final injected = await pumpFxApp(
      tester,
      mode: KuronFxMode.standard,
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<bool>(
            valueListenable: reader,
            builder: (context, isReader, _) => KuronFxScope(
              isReader: isReader,
              child: const KuronSquash(child: SizedBox(width: 100, height: 50)),
            ),
          ),
        ),
      ),
    );
    double scaleY() => tester
        .widget<Transform>(
          find.descendant(
            of: find.byType(KuronSquash),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .entry(1, 1);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(KuronSquash)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(scaleY(), lessThan(1.0));

    // Policy flips to quiet (reader scope) while still pressed.
    reader.value = true;
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(KuronSquash),
        matching: find.byType(Transform),
      ),
      findsNothing,
    );

    // Re-enabling must start from rest, never stuck compressed.
    await gesture.up();
    reader.value = false;
    await tester.pump();
    expect(scaleY(), moreOrLessEquals(1.0, epsilon: 0.001));
    await settleAndClose(tester, injected);
  });
}

void _noopSlider(double _) {}
