import 'package:material_ui/material_ui.dart';

/// Inherited reader gate for Sakuga FX.
///
/// Wrap a reader subtree once (`KuronFxScope(isReader: true, child: ...)`)
/// and every descendant FX consults it automatically via
/// `KuronMotionPolicy.effectiveMode` / `KuronFx.triggerOn` — no per-call
/// `isReader: true` needed inside the wrapped tree. Explicit
/// `isReader: true` at a call site still works (e.g. sheets/dialogs shown
/// from the reader, which live outside this subtree).
class KuronFxScope extends InheritedWidget {
  const KuronFxScope({super.key, this.isReader = false, required super.child});

  final bool isReader;

  /// Whether [context] sits under a reader scope. Registers a dependency
  /// when [listen] is true (build paths); callback paths pass false.
  static bool isReaderOf(BuildContext context, {bool listen = true}) {
    // listen:false is the callback path (`onTap`, timers, post-frame):
    // a non-subscribing read, so no illegal dependency is registered on
    // an element that is not building.
    final scope = listen
        ? context.dependOnInheritedWidgetOfExactType<KuronFxScope>()
        : context.getInheritedWidgetOfExactType<KuronFxScope>();
    return scope?.isReader ?? false;
  }

  @override
  bool updateShouldNotify(KuronFxScope oldWidget) =>
      isReader != oldWidget.isReader;
}
