import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:nhasixapp/presentation/pages/settings/settings_download_widgets.dart';

void main() {
  testWidgets('preview updates during drag without committing until drag end', (
    tester,
  ) async {
    final commits = <double>[];

    Widget app(double value) => MaterialApp(
      home: Scaffold(
        body: DownloadSettingsSlider(
          value: value,
          min: 1,
          max: 10,
          divisions: 9,
          labelBuilder: (preview) => '${preview.round()}',
          onCommit: commits.add,
        ),
      ),
    );

    await tester.pumpWidget(app(3));
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider)).value, 3);
    expect(commits, isEmpty);

    final center = tester.getCenter(find.byType(Slider));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(60, 0));
    await tester.pump();

    final duringDrag = tester.widget<Slider>(find.byType(Slider)).value;
    expect(
      duringDrag,
      greaterThan(3),
      reason: 'local preview must follow the drag',
    );
    expect(commits, isEmpty, reason: 'drag ticks must not persist');

    await gesture.up();
    await tester.pump();

    expect(commits.length, 1);
    expect(commits.single, duringDrag);

    // External value changes resync the preview when not dragging.
    await tester.pumpWidget(app(7));
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider)).value, 7);
  });

  testWidgets('external reset mid-drag wins over the stale drag commit', (
    tester,
  ) async {
    final commits = <double>[];

    Widget app(double value) => MaterialApp(
      home: Scaffold(
        body: DownloadSettingsSlider(
          value: value,
          min: 1,
          max: 10,
          divisions: 9,
          labelBuilder: (preview) => '${preview.round()}',
          onCommit: commits.add,
        ),
      ),
    );

    await tester.pumpWidget(app(3));
    await tester.pump();

    final center = tester.getCenter(find.byType(Slider));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider)).value, greaterThan(3));

    // External reset/reload lands while the drag is still in flight.
    await tester.pumpWidget(app(8));
    await tester.pump();

    await gesture.up();
    await tester.pump();

    expect(
      commits,
      isEmpty,
      reason: 'stale drag value must not overwrite an external reset',
    );
    expect(tester.widget<Slider>(find.byType(Slider)).value, 8);
  });
}
