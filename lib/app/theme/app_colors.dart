import 'package:flutter/material.dart';

abstract final class AppColors {
  static const Color background = Color(0xFF111214);
  static const Color surface = Color(0xFF1A1B1E);
  static const Color surfaceSoft = Color(0xFF24262A);
  static const Color surfaceGlass = Color(0xEB1A1B1E);
  static const Color border = Color(0x26FFFFFF);
  static const Color textPrimary = Color(0xFFF4F4F5);
  static const Color textSecondary = Color(0xFFBBBFC6);
  static const Color textMuted = Color(0xFF9398A1);
  static const Color lightBackground = Color(0xFFF6F6F7);
  static const Color lightSurfaceSoft = Color(0xFFEAECEF);
  static const Color lightTextPrimary = Color(0xFF1C1E22);
  static const Color lightTextSecondary = Color(0xFF51555D);
  static const Color lightTextMuted = Color(0xFF646970);

  static const Color accentPurple = Color(0xFF8B5CF6);
  static const Color accentAqua = Color(0xFF64D8FF);
  static const Color accentViolet = Color(0xFF9B8CFF);
  static const Color accentMint = Color(0xFF8FE388);
  static const Color accentRose = Color(0xFFFF7DAF);
  static const Color accentAmber = Color(0xFFFFC46B);
  static const Color success = Color(0xFF6FE3B1);
  static const Color warning = Color(0xFFFFD166);
  static const Color ratingStar = warning;
  static const Color danger = Color(0xFFFF6B7A);

  static const List<Color> accentOptions = <Color>[
    accentPurple,
    accentAqua,
    accentMint,
    accentRose,
    accentAmber,
  ];
}
