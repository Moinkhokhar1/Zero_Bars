// lib/app_colors.dart
import 'package:flutter/material.dart';

class AppColors {
  final bool isDark;

  const AppColors({required this.isDark});

  // ── Backgrounds ───────────────────────────────────────────────────
  // Dark mode now leans into a true near-black, glow-friendly canvas
  // (matches the reference brand) instead of a flat dark grey.
  Color get bg         => isDark ? const Color(0xFF0A0910) : const Color(0xFFF8F6F2);
  Color get surface    => isDark ? const Color(0xFF17131F) : const Color(0xFFFFFFFF);
  Color get surfaceAlt => isDark ? const Color(0xFF201A2C) : const Color(0xFFF2EEE7);

  // ── Border ────────────────────────────────────────────────────────
  Color get border => isDark ? const Color(0xFF2E2740) : const Color(0xFFEBE6DC);

  // ── Text ──────────────────────────────────────────────────────────
  Color get textPrimary   => isDark ? const Color(0xFFF6F3FB) : const Color(0xFF1B1625);
  Color get textSecondary => isDark ? const Color(0xFF9992AD) : const Color(0xFF6B6478);

  // ── Purple (brand / primary) ───────────────────────────────────────
  // Deep violet, matching the reference app's scan/splash screens.
  Color get purple      => isDark ? const Color(0xFFAB8BFF) : const Color(0xFF7C3AED);
  Color get purpleDark  => isDark ? const Color(0xFFD4C4FF) : const Color(0xFF5B21B6);
  Color get purpleLight => isDark ? const Color(0xFFAB8BFF).withOpacity(0.16)
      : const Color(0xFF7C3AED).withOpacity(0.08);
  // Soft neon halo for BoxShadow behind hero surfaces (balance card, CTAs) —
  // additive, doesn't replace anything already using `purple`.
  Color get purpleGlow => isDark ? const Color(0xFF8B5CF6).withOpacity(0.35)
      : const Color(0xFF7C3AED).withOpacity(0.18);

  // ── Teal ──────────────────────────────────────────────────────────
  Color get teal      => isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0D9488);
  Color get tealLight => isDark ? const Color(0xFF2DD4BF).withOpacity(0.15)
      : const Color(0xFF0D9488).withOpacity(0.08);

  // ── Amber (brand orange — the reference app's "P" mark / reward glow) ──
  Color get amber      => isDark ? const Color(0xFFFF8A3D) : const Color(0xFFE8480C);
  Color get amberLight => isDark ? const Color(0xFFFF8A3D).withOpacity(0.16)
      : const Color(0xFFE8480C).withOpacity(0.08);
  Color get amberGlow => isDark ? const Color(0xFFFF6B1A).withOpacity(0.35)
      : const Color(0xFFE8480C).withOpacity(0.18);

  // ── Blue ──────────────────────────────────────────────────────────
  Color get blue      => isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);
  Color get blueLight => isDark ? const Color(0xFF60A5FA).withOpacity(0.15)
      : const Color(0xFF2563EB).withOpacity(0.08);

  // ── Success ───────────────────────────────────────────────────────
  Color get successText => isDark ? const Color(0xFF4ADE80) : const Color(0xFF16A34A);
  Color get successBg   => isDark ? const Color(0xFF4ADE80).withOpacity(0.15)
      : const Color(0xFF16A34A).withOpacity(0.08);

  // ── Danger ────────────────────────────────────────────────────────
  Color get dangerText => isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
  Color get dangerBg   => isDark ? const Color(0xFFF87171).withOpacity(0.15)
      : const Color(0xFFDC2626).withOpacity(0.08);
}
