import 'package:flutter/material.dart';

/// Values lifted from the Style Guide page in the design file
/// (figma file gwIcJDLk8EckJ6mUgfL8dt). Every colour here is used by a screen;
/// nothing was added for completeness.
abstract final class Pd {
  static const canvas = Color(0xFFF6F3EE);
  static const surface = Color(0xFFFFFFFF);
  static const surfaceTint = Color(0xFFFBF9F5);
  static const sand = Color(0xFFF1E8DB);
  static const hairline = Color(0xFFE7E1D6);
  static const ink = Color(0xFF1C1A17);
  static const muted = Color(0xFF7A746A);
  static const faint = Color(0xFFA9A296);
  static const accent = Color(0xFFC96442);
  static const accentSoft = Color(0xFFF6E7DF);
  static const accentInk = Color(0xFFA8502F);
  static const liveGreen = Color(0xFF2F7D5A);
  static const liveSoft = Color(0xFFE6F1EA);
  static const stuckAmber = Color(0xFFB4703C);
  static const mcpViolet = Color(0xFF5B5A78);
  static const mcpSoft = Color(0xFFEDEBF3);

  static const radiusCard = 16.0;
  static const radiusSheet = 28.0;
}

ThemeData buildTheme() {
  final base = ThemeData(fontFamily: 'Inter', useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: Pd.canvas,
    colorScheme: base.colorScheme.copyWith(
      primary: Pd.accent,
      secondaryContainer: Pd.accentSoft,
      onSecondaryContainer: Pd.accentInk,
      surface: Pd.surface,
      onSurface: Pd.ink,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: Pd.ink,
      displayColor: Pd.ink,
    ),
    chipTheme: const ChipThemeData(backgroundColor: Pd.surface),
    dividerColor: Pd.hairline,
  );
}
