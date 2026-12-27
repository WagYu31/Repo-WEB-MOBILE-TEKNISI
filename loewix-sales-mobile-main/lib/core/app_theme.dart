import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

// ────────────────────────────────────────────────────────
//  COLOR PALETTE — Corporate Clean Navy & Royal Blue
// ────────────────────────────────────────────────────────
class AppColors {
  AppColors._();

  // Backgrounds (clean enterprise light slate)
  static const bg      = Color(0xFFF4F7FA);
  static const surface = Color(0xFFFFFFFF);
  static const card    = Color(0xFFFFFFFF);
  static const cardAlt = Color(0xFFEEF2F6);

  // Borders
  static const border      = Color(0xFFE2E8F0);
  static const borderLight = Color(0xFFCBD5E1);

  // Brand — Corporate Navy & Royal Blue (serasi Web Loewix Sales)
  static const navy         = Color(0xFF0F172A);
  static const navySoft     = Color(0xFF1B2738);
  static const primary      = Color(0xFF2563EB); // Royal Blue 600
  static const primaryLight = Color(0xFF3B82F6); // Royal Blue 500
  static const primaryDark  = Color(0xFF1D4ED8); // Royal Blue 700
  static const primarySoft  = Color(0xFFEFF6FF); // Blue 50
  static const primaryGlow  = Color(0x262563EB);

  // Status — semantic
  static const success    = Color(0xFF059669); // Emerald 600
  static const successBg  = Color(0xFFECFDF5); // Emerald 50
  static const warning    = Color(0xFFD97706); // Amber 600
  static const warningBg  = Color(0xFFFFFBEB); // Amber 50
  static const error      = Color(0xFFDC2626); // Red 600
  static const errorBg    = Color(0xFFFEF2F2); // Red 50
  static const pending    = Color(0xFF475569); // Slate 600
  static const pendingBg  = Color(0xFFF1F5F9); // Slate 100
  static const info       = Color(0xFF0284C7); // Sky 600

  // Text hierarchy
  static const textPrimary   = Color(0xFF0F172A);
  static const textSecondary = Color(0xFF475569);
  static const textMuted     = Color(0xFF64748B);
  static const textHint      = Color(0xFF94A3B8);

  // Utility
  static const divider = Color(0xFFE2E8F0);
  static const overlay = Color(0x660F172A);
  static const white   = Colors.white;

  // Gradients — Corporate Clean
  static const gradientPrimary = LinearGradient(
    colors: [Color(0xFF1D4ED8), Color(0xFF2563EB)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
  static const gradientBg = LinearGradient(
    colors: [Color(0xFFF4F7FA), Color(0xFFFFFFFF), Color(0xFFEEF2F6)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
  static const gradientHeader = LinearGradient(
    colors: [Color(0xFF0F172A), Color(0xFF1E3A8A)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

// ────────────────────────────────────────────────────────
//  TYPOGRAPHY — Inter (Corporate Standard)
// ────────────────────────────────────────────────────────
class S {
  S._();

  static TextStyle display([Color? c]) => GoogleFonts.inter(
    fontSize: 26, fontWeight: FontWeight.w800,
    color: c ?? AppColors.textPrimary,
    letterSpacing: -0.7, height: 1.15,
  );

  static TextStyle h1([Color? c]) => GoogleFonts.inter(
    fontSize: 22, fontWeight: FontWeight.w700,
    color: c ?? AppColors.textPrimary,
    letterSpacing: -0.5, height: 1.2,
  );

  static TextStyle h2([Color? c]) => GoogleFonts.inter(
    fontSize: 17, fontWeight: FontWeight.w700,
    color: c ?? AppColors.textPrimary,
    letterSpacing: -0.3, height: 1.3,
  );

  static TextStyle h3([Color? c]) => GoogleFonts.inter(
    fontSize: 15, fontWeight: FontWeight.w600,
    color: c ?? AppColors.textPrimary, height: 1.35,
  );

  static TextStyle bodyLg([Color? c]) => GoogleFonts.inter(
    fontSize: 14.5, fontWeight: FontWeight.w600,
    color: c ?? AppColors.textPrimary, height: 1.45,
  );

  static TextStyle body([Color? c]) => GoogleFonts.inter(
    fontSize: 14, fontWeight: FontWeight.w400,
    color: c ?? AppColors.textSecondary, height: 1.5,
  );

  static TextStyle bodySm([Color? c]) => GoogleFonts.inter(
    fontSize: 13, fontWeight: FontWeight.w500,
    color: c ?? AppColors.textSecondary, height: 1.4,
  );

  static TextStyle caption([Color? c]) => GoogleFonts.inter(
    fontSize: 12, fontWeight: FontWeight.w400,
    color: c ?? AppColors.textMuted, height: 1.4,
  );

  static TextStyle micro([Color? c]) => GoogleFonts.inter(
    fontSize: 11, fontWeight: FontWeight.w600,
    color: c ?? AppColors.textMuted, letterSpacing: 0.15,
  );

  static TextStyle label([Color? c]) => GoogleFonts.inter(
    fontSize: 10.5, fontWeight: FontWeight.w600,
    color: c ?? AppColors.textMuted, letterSpacing: 0.35,
  );

  static TextStyle btn([Color? c]) => GoogleFonts.inter(
    fontSize: 14.5, fontWeight: FontWeight.w700,
    color: c ?? AppColors.white, letterSpacing: 0.1,
  );

  static TextStyle btnSm([Color? c]) => GoogleFonts.inter(
    fontSize: 12.5, fontWeight: FontWeight.w600,
    color: c ?? AppColors.white,
  );
}

// ────────────────────────────────────────────────────────
//  THEME & DECORATION HELPERS
// ────────────────────────────────────────────────────────
class AppTheme {
  AppTheme._();

  static ThemeData get light => ThemeData(
    brightness: Brightness.light,
    scaffoldBackgroundColor: AppColors.bg,
    colorScheme: const ColorScheme.light(
      primary: AppColors.primary,
      secondary: AppColors.navy,
      surface: AppColors.surface,
      error: AppColors.error,
    ),
    useMaterial3: true,
    fontFamily: GoogleFonts.inter().fontFamily,
    appBarTheme: AppBarTheme(
      backgroundColor: AppColors.surface,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      centerTitle: false,
      titleTextStyle: S.h3(),
      iconTheme: const IconThemeData(color: AppColors.textPrimary, size: 22),
      systemOverlayStyle: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
      ),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: AppColors.surface,
      selectedItemColor: AppColors.primary,
      unselectedItemColor: AppColors.textMuted,
      selectedLabelStyle: S.label(AppColors.primary),
      unselectedLabelStyle: S.label(AppColors.textMuted),
      type: BottomNavigationBarType.fixed,
      elevation: 0,
      showSelectedLabels: true,
      showUnselectedLabels: true,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFFF8FAFC),
      hintStyle: S.body(AppColors.textHint),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.6),
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.primary,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.navy,
      contentTextStyle: S.body(AppColors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      behavior: SnackBarBehavior.floating,
    ),
  );

  static ThemeData get dark => light;

  // ── Card Decoration ───────────────────────────────────
  static BoxDecoration cardDeco({
    Color? accentColor,
    double radius = 14,
    bool elevated = false,
  }) =>
      BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: accentColor?.withOpacity(0.32) ?? AppColors.border,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F172A).withOpacity(elevated ? 0.08 : 0.04),
            blurRadius: elevated ? 16 : 8,
            offset: const Offset(0, 3),
          ),
        ],
      );

  // ── Gradient Button Decoration ────────────────────────
  static BoxDecoration btnDeco({double radius = 12}) => BoxDecoration(
    gradient: AppColors.gradientPrimary,
    borderRadius: BorderRadius.circular(radius),
    boxShadow: [
      BoxShadow(
        color: AppColors.primary.withOpacity(0.28),
        blurRadius: 12,
        offset: const Offset(0, 4),
      ),
    ],
  );

  // ── Clean Elevated Card ───────────────────────────────
  static BoxDecoration glassDeco({double radius = 18}) => BoxDecoration(
    color: AppColors.card,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: AppColors.border),
    boxShadow: [
      BoxShadow(
        color: const Color(0xFF0F172A).withOpacity(0.08),
        blurRadius: 20,
        offset: const Offset(0, 8),
      ),
    ],
  );
}
