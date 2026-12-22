import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/presentation/cubits/theme/theme_cubit.dart';
import 'package:nhasixapp/core/constants/colors_const.dart';

// Helper to extract current active theme colors as Hex strings
// for passing to native Android activities via MethodChannels.
class NativeThemeHelper {
  static String? get backgroundColorHex {
    try {
      final theme = getIt<ThemeCubit>().state.themeData;
      return _colorToHex(theme.scaffoldBackgroundColor);
    } catch (_) {
      return null;
    }
  }

  static String? get textColorHex {
    try {
      final theme = getIt<ThemeCubit>().state.themeData;
      final color =
          theme.textTheme.bodyLarge?.color ?? theme.colorScheme.onSurface;
      return _colorToHex(color);
    } catch (_) {
      return null;
    }
  }

  static String? get readerBackgroundColorHex {
    try {
      final theme = getIt<ThemeCubit>().state.themeData;
      final kuronColors = theme.extension<KuronColors>();
      return _colorToHex(
        kuronColors?.readerBg ?? theme.scaffoldBackgroundColor,
      );
    } catch (_) {
      return null;
    }
  }

  static String? get readerTextColorHex {
    try {
      final theme = getIt<ThemeCubit>().state.themeData;
      final kuronColors = theme.extension<KuronColors>();
      final fallbackColor =
          theme.textTheme.bodyLarge?.color ?? theme.colorScheme.onSurface;
      return _colorToHex(kuronColors?.readerText ?? fallbackColor);
    } catch (_) {
      return null;
    }
  }

  /// Active theme colors for the native video player chrome, as opaque
  /// ARGB ints. Null when the theme cubit is unavailable (tests, early
  /// startup) — native then keeps its dark-warm defaults.
  static Map<String, int>? get videoPlayerThemeColors {
    try {
      return extractVideoPlayerThemeColors(
        getIt<ThemeCubit>().state.themeData.colorScheme,
      );
    } catch (_) {
      return null;
    }
  }

  /// Extracts the player-chrome color roles from [scheme] (alpha forced
  /// opaque; the native side derives gradient alphas itself).
  static Map<String, int> extractVideoPlayerThemeColors(ColorScheme scheme) {
    int opaque(Color color) => (color.toARGB32() & 0x00FFFFFF) | 0xFF000000;
    return {
      'primary': opaque(scheme.primary),
      'onPrimary': opaque(scheme.onPrimary),
      'surface': opaque(scheme.surface),
      'onSurface': opaque(scheme.onSurface),
      'onSurfaceVariant': opaque(scheme.onSurfaceVariant),
      'primaryContainer': opaque(scheme.primaryContainer),
      'surfaceContainerHighest': opaque(scheme.surfaceContainerHighest),
      'outline': opaque(scheme.outline),
      'scrim': opaque(scheme.scrim),
      'inverseSurface': opaque(scheme.inverseSurface),
      'onInverseSurface': opaque(scheme.onInverseSurface),
    };
  }

  static String _colorToHex(Color color) {
    // toARGB32() returns AARRGGBB
    return '#${color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
  }
}
