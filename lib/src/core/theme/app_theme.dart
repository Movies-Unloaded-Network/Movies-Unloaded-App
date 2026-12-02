import 'package:flutter/material.dart';

import 'glass.dart';

class AppTheme {
  static ThemeData dark() {
    final scheme =
        ColorScheme.fromSeed(seedColor: Glass.accent, brightness: Brightness.dark);
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme.copyWith(
        primary: Glass.accent,
        secondary: Glass.accentBright,
        surface: Glass.surface,
        surfaceContainerHighest: Glass.surface,
        onPrimary: Glass.onAccent,
        outlineVariant: Glass.hairline,
      ),
      scaffoldBackgroundColor: Glass.bgBottom,
      appBarTheme: const AppBarTheme(
        centerTitle: false,
        elevation: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        foregroundColor: Colors.white,
      ),
      cardTheme: CardThemeData(
        clipBehavior: Clip.antiAlias,
        color: Glass.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.transparent,
        indicatorColor: Colors.transparent,
        height: 64,
      ),
      searchBarTheme: SearchBarThemeData(
        backgroundColor: WidgetStatePropertyAll(Glass.surface),
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Glass.hairline),
        )),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(color: Colors.white, fontSize: 15),
        ),
        hintStyle: const WidgetStatePropertyAll(
          TextStyle(color: Glass.inkFaint, fontSize: 15),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: Glass.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10)),
        side: BorderSide(color: Glass.hairline),
        labelStyle: const TextStyle(color: Colors.white, fontSize: 12),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: Glass.accent,
          foregroundColor: Glass.onAccent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
          minimumSize: const Size(44, 44),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: BorderSide(color: Colors.white.withValues(alpha: 0.28)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          minimumSize: const Size(44, 44),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: Glass.accent,
          minimumSize: const Size(44, 44),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Glass.accent : Colors.white54,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? Glass.accent.withValues(alpha: 0.35)
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      progressIndicatorTheme:
          const ProgressIndicatorThemeData(color: Glass.accent),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Glass.surface,
        contentTextStyle: TextStyle(color: Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
      ),
    );
  }

  static ThemeData light() {
    final scheme =
        ColorScheme.fromSeed(seedColor: Glass.accentDark, brightness: Brightness.light);
    return ThemeData(useMaterial3: true, colorScheme: scheme);
  }
}
