import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Phase A4: every `showModalBottomSheet` that owns a `TextEditingController`
/// must dispose it when the sheet settles — via `.whenComplete(dispose)` for
/// fire-and-forget sheets (`reader_translation_widgets._showEditSheet`) or
/// `try/finally` around the awaited sheet
/// (`settings_privacy_widgets.showTagBlacklistSheet`).
///
/// These tests pin the disposal contract through the real bottom-sheet
/// lifecycle (save-pop and swipe-dismiss) using a dispose-tracking
/// controller with the same ownership shape as the production call sites.
class _DisposeTrackingController extends TextEditingController {
  _DisposeTrackingController({super.text});

  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

/// Mirrors `_showEditSheet`: controller created in the opener, sheet future
/// not awaited, disposal chained with `whenComplete`.
void _openEditStyleSheet(
  BuildContext context,
  _DisposeTrackingController controller,
) {
  showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: controller),
          FilledButton(
            onPressed: () => Navigator.pop(sheetContext),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  ).whenComplete(controller.dispose);
}

/// Mirrors `showTagBlacklistSheet`: controller created in the opener, sheet
/// awaited, disposal in `finally`.
Future<void> _openAwaitedStyleSheet(
  BuildContext context,
  _DisposeTrackingController controller,
) async {
  try {
    await showModalBottomSheet<void>(
      context: context,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(20),
        child: TextField(controller: controller),
      ),
    );
  } finally {
    controller.dispose();
  }
}

void main() {
  testWidgets('whenComplete sheet disposes controller on save-pop', (
    tester,
  ) async {
    final controller = _DisposeTrackingController(text: 'hello');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => _openEditStyleSheet(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(controller.disposed, isFalse);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(controller.disposed, isTrue);
  });

  testWidgets('try/finally sheet disposes controller on swipe-dismiss', (
    tester,
  ) async {
    final controller = _DisposeTrackingController(text: 'tags');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => _openAwaitedStyleSheet(context, controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(controller.disposed, isFalse);

    await tester.fling(find.byType(TextField), const Offset(0, 500), 1000);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(controller.disposed, isTrue);
  });
}
