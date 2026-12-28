import 'package:flutter/material.dart';

/// App-wide colour tokens. Semantic names — do not reference raw Colors.*
/// swatches from feature code; import these instead. Palette is shared with
/// Lisanish (navy / muted gold / warm cream); only hex values may change.
class AppColors {
  AppColors._();

  static const primary = Color(0xFF0B2545);
  static const primaryDark = Color(0xFF061529);
  static const accent = Color(0xFFC9A24B);
  static const scaffold = Color(0xFFF5F0E3);
  static const surface = Color(0xFFFFFFFF);
  static const onSurface = Color(0xFF0B2545);
  static const onSurfaceMuted = Color(0xFF5A6478);
  static const divider = Color(0xFFD8CEB4);

  // Event status chips.
  static const verifiedBg = Color(0xFFDDEBD8);
  static const verifiedFg = Color(0xFF24502A);
  static const disputedBg = Color(0xFFF6DCD3);
  static const disputedFg = Color(0xFF7A2E17);
  static const pendingBg = Color(0xFFD9E1EC);
  static const pendingFg = Color(0xFF0B2545);

  // Points / rewards.
  static const pointsAccent = Color(0xFFC9A24B);
  static const pointsBg = Color(0xFFEFDDA4);
  static const pointsFg = Color(0xFF4A3A00);

  // Timeline relevance tiers, most relevant first.
  static const timelineTier1 = Color(0xFFC9A24B);
  static const timelineTier2 = Color(0xFF0B2545);
  static const timelineTier3 = Color(0xFF5A6478);

  static const warningBg = Color(0xFFFFF4CE);
  static const warningFg = Color(0xFF7A5B00);
  static const warningBorder = Color(0xFFD9A800);
}

const String kScriptFont = 'Amiri';

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.primary,
    primary: AppColors.primary,
    secondary: AppColors.accent,
    surface: AppColors.surface,
    onSurface: AppColors.onSurface,
    brightness: Brightness.light,
  );

  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.scaffold,
    dividerColor: AppColors.divider,
    appBarTheme: const AppBarTheme(
      backgroundColor: AppColors.primary,
      foregroundColor: Colors.white,
      elevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        color: Colors.white,
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
      ),
    ),
    drawerTheme: const DrawerThemeData(
      backgroundColor: AppColors.surface,
    ),
    cardTheme: CardThemeData(
      color: AppColors.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.divider),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.primary,
      ),
    ),
    iconTheme: const IconThemeData(color: AppColors.primary),
    listTileTheme: const ListTileThemeData(
      iconColor: AppColors.primary,
      selectedColor: AppColors.primaryDark,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.primaryDark,
      contentTextStyle: TextStyle(color: Colors.white),
      behavior: SnackBarBehavior.floating,
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.divider),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
      ),
    ),
  );
}
