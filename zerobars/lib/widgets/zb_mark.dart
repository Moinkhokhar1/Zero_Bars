import 'package:flutter/material.dart';
import '../theme/zb_tokens.dart';

/// The ZeroBars mark (ZB-DS 01): hollow bars (signal is absent) over a solid
/// volt Baseline (the money keeps moving). Below 24px the bars are dropped
/// and only the tile and Baseline remain.
class ZbMark extends StatelessWidget {
  const ZbMark({super.key, this.size = 64});
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'ZeroBars',
    image: true,
    excludeSemantics: true,
    child: CustomPaint(size: Size.square(size), painter: _MarkPainter()),
  );
}

/// Mark + wordmark, centred. Used on the splash.
class ZbLockup extends StatelessWidget {
  const ZbLockup({super.key, this.markSize = 84});
  final double markSize;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ZbMark(size: markSize),
        const SizedBox(height: ZbSpace.s20),
        ExcludeSemantics(
          child: Text(
            'zerobars',
            style: ZbType.titleL(ZbColors.dark.textPrimary).copyWith(
              fontSize: 44,
              height: 1,
              letterSpacing: -1.8,
            ),
          ),
        ),
      ],
    );
  }
}

class _MarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final tile = RRect.fromRectAndRadius(
        Offset.zero & size, Radius.circular(s * 0.28));
    canvas.drawRRect(tile, Paint()..color = ZbColors.dark.slab);

    final volt = Paint()..color = ZbColors.volt;

    if (s < 24) {
      // Tile and Baseline only.
      final w = s * 0.62, h = s * 0.18;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(s / 2, s / 2), width: w, height: h),
          Radius.circular(h / 2),
        ),
        volt,
      );
      return;
    }

    final barW = s * 0.115;
    final gap = s * 0.065;
    final total = barW * 4 + gap * 3;
    final startX = (s - total) / 2;
    final bottom = s * 0.70;
    final stroke = (s * 0.04).clamp(1.0, 4.0);
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = ZbColors.dark.textMuted;

    const heights = [0.20, 0.34, 0.48, 0.62];
    for (var i = 0; i < 4; i++) {
      final h = heights[i] * s;
      final r = Rect.fromLTWH(startX + i * (barW + gap), bottom - h, barW, h)
          .deflate(stroke / 2);
      canvas.drawRRect(
          RRect.fromRectAndRadius(r, Radius.circular(barW * 0.25)), outline);
    }

    final baseW = s * 0.62, baseH = s * 0.06;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH((s - baseW) / 2, s * 0.76, baseW, baseH),
        Radius.circular(baseH / 2),
      ),
      volt,
    );
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}