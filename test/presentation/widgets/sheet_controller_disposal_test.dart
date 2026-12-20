import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Phase A4 (P2 #13): every `showModalBottomSheet` that owns a
/// `TextEditingController` must dispose it in the sheet body's State.dispose —
/// which runs when the route content unmounts AFTER the exit animation — so
/// sheet fields never reference a disposed controller while the sheet
/// animates out. (Disposing on the sheet future's completion fires at pop
/// time, too early: the TextField is still mounted during the exit
/// animation.)
///
/// These tests pin the disposal contract through the real bottom-sheet
/// lifecycle (save-pop and swipe-dismiss) using a dispose-tracking
/// controller with the same ownership shape as the production call sites
/// (`_SheetControllerScope` in reader_translation_widgets and
/// settings_privacy_widgets).
class _DisposeTrackingController extends TextEditingController {
  _DisposeTrackingController({super.text});

  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
}

/// Mirrors production `_SheetControllerScope`: the controller is owned by the
/// sheet body's State and disposed in State.dispose.
class _ScopeMirror extends StatefulWidget {
  const _ScopeMirror({required this.controller, required this.child});

  final _DisposeTrackingController controller;
  final Widget child;

  @override
  State<_ScopeMirror> createState() => _ScopeMirrorState();
}

class _ScopeMirrorState extends State<_ScopeMirror> {
  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void _openScopedSheet(
  BuildContext context,
  _DisposeTrackingController controller, {
  bool saveButton = true,
}) {
  showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => _ScopeMirror(
      controller: controller,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: controller),
            if (saveButton)
              FilledButton(
                onPressed: () => Navigator.pop(sheetContext),
                child: const Text('Save'),
              ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('scoped sheet disposes controller on save-pop', (tester) async {
    final controller = _DisposeTrackingController(text: 'hello');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => _openScopedSheet(context, controller),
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

  testWidgets('scoped sheet disposes controller on swipe-dismiss', (
    tester,
  ) async {
    final controller = _DisposeTrackingController(text: 'tags');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  _openScopedSheet(context, controller, saveButton: false),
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
