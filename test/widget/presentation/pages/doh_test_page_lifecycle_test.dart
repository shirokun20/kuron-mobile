import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/presentation/pages/settings/doh_test_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('kuron_native');

  testWidgets('unmounting mid-probe does not setState after dispose', (
    tester,
  ) async {
    final gate = Completer<Object?>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      switch (call.method) {
        case 'getDohProvider':
          return 0;
        case 'makeHttpRequest':
          return gate.future;
        default:
          return null;
      }
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });

    await tester.pumpWidget(const MaterialApp(home: DohTestPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Test API Request'));
    await tester.pump();
    await tester.pump();

    // Leave the page while the probe is still in flight.
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();

    gate.complete({'statusCode': 200});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
  });
}
