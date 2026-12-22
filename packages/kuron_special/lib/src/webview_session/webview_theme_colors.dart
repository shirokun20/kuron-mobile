/// App-supplied theme colors for visible WebViews launched from
/// `kuron_special`.
///
/// This package cannot depend on the app layer (the app depends on this
/// package), so it cannot read the active `ThemeCubit` itself. The app
/// sets these providers once at startup to its native-theme helpers
/// (plain function pointers — no `BuildContext`, no listener retention);
/// every `showLoginWebView` call made from this package reads the
/// *current* theme through them. Null providers keep the previous
/// platform-default behavior.
class WebViewThemeColors {
  WebViewThemeColors._();

  /// Returns the active background color as a `#AARRGGBB` hex string.
  static String? Function()? backgroundProvider;

  /// Returns the active text color as a `#AARRGGBB` hex string.
  static String? Function()? textProvider;

  static String? get background => backgroundProvider?.call();

  static String? get text => textProvider?.call();
}
