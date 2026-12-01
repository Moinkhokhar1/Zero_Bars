import 'package:flutter/material.dart';

/// Semantic colour tokens (ZB-DS 01 + 03). Screens use these only, never raw hex.
@immutable
class ZbColors {
  const ZbColors({
    required this.canvas,
    required this.surface,
    required this.sunken,
    required this.slab,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.hairline,
    required this.strong,
    required this.actionPrimary,
    required this.focusRing,
    required this.settled,
    required this.pending,
    required this.syncing,
    required this.offline,
    required this.failed,
  });

  final Color canvas, surface, sunken, slab;
  final Color textPrimary, textSecondary, textMuted;
  final Color hairline, strong;
  final Color actionPrimary, focusRing;
  final Color settled, pending, syncing, offline, failed;

  /// Volt: Send button, spendable bar, nav marker, Baseline. Never text on light.
  static const Color volt = Color(0xFFC6F36B);
  static const Color volt800 = Color(0xFF4F6B12);

  static const light = ZbColors(
    canvas: Color(0xFFF5F6F2),
    surface: Color(0xFFFFFFFF),
    sunken: Color(0xFFECEEE8),
    slab: Color(0xFF0E151C),
    textPrimary: Color(0xFF0E151C),
    textSecondary: Color(0xFF3A4653),
    textMuted: Color(0xFF646C73),
    hairline: Color(0xFFE2E4DE),
    strong: Color(0xFFC9CDC4),
    actionPrimary: Color(0xFF0E151C),
    focusRing: Color(0xFF2152B8),
    settled: Color(0xFF1E7046),
    pending: Color(0xFF9A5B00),
    syncing: Color(0xFF2152B8),
    offline: Color(0xFF45596B),
    failed: Color(0xFFB42318),
  );

  static const dark = ZbColors(
    canvas: Color(0xFF0B1117),
    surface: Color(0xFF121A22),
    sunken: Color(0xFF070B0F),
    slab: Color(0xFF1A242E),
    textPrimary: Color(0xFFEEF1EC),
    textSecondary: Color(0xFFB7BFC6),
    textMuted: Color(0xFF8E979F),
    hairline: Color(0xFF26323D),
    strong: Color(0xFF3A4653),
    actionPrimary: Color(0xFFEEF1EC),
    focusRing: Color(0xFFC6F36B),
    settled: Color(0xFF6FD39B),
    pending: Color(0xFFF2B84B),
    syncing: Color(0xFF8FB2FF),
    offline: Color(0xFFA9B9C7),
    failed: Color(0xFFFF8A7A),
  );

  static ZbColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  /// Soft status background (banners). Flat fill, no gradient.
  Color tint(Color status) => Color.alphaBlend(status.withAlpha(36), surface);
}

/// 4pt spacing scale. Gutter 20, section gap 32, touch target >= 48.
class ZbSpace {
  static const double s4 = 4, s8 = 8, s12 = 12, s16 = 16, s20 = 20;
  static const double s24 = 24, s32 = 32, s40 = 40, s48 = 48, s64 = 64;
  static const double gutter = 20;
  static const double sectionGap = 32;
  static const double touch = 48;
}

class ZbRadius {
  static const double xs = 4, sm = 8, md = 12, sheet = 24;
}

/// Geist for words, Geist Mono for references. Tabular numerals everywhere.
class ZbType {
  static const _sans = 'Geist';
  static const _mono = 'GeistMono';
  static const _fallback = ['Inter'];
  static const _tnum = [FontFeature.tabularFigures()];

  static TextStyle _s(double size, double line, FontWeight w, Color c,
      {double track = 0, String family = _sans}) =>
      TextStyle(
        fontFamily: family,
        fontFamilyFallback: _fallback,
        fontFeatures: _tnum,
        fontSize: size,
        height: line / size,
        fontWeight: w,
        letterSpacing: size * track,
        color: c,
      );

  static TextStyle titleL(Color c) => _s(28, 32, FontWeight.w600, c, track: -0.02);
  static TextStyle titleM(Color c) => _s(20, 26, FontWeight.w600, c, track: -0.01);
  static TextStyle titleS(Color c) => _s(17, 22, FontWeight.w600, c);
  static TextStyle bodyL(Color c) => _s(17, 24, FontWeight.w400, c);
  static TextStyle bodyM(Color c) => _s(15, 22, FontWeight.w400, c);
  static TextStyle bodyS(Color c) => _s(13, 18, FontWeight.w400, c);
  static TextStyle label(Color c) => _s(13, 16, FontWeight.w500, c);
  static TextStyle ledgerHead(Color c) =>
      _s(11, 14, FontWeight.w600, c, track: 0.12, family: _mono);
  static TextStyle monoRef(Color c) =>
      _s(13, 18, FontWeight.w400, c, family: _mono);
}