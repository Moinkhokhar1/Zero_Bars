import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/zb_tokens.dart';

// ---------------------------------------------------------------------------
// Amount formatting: Indian grouping, paise only when non-zero.
// ---------------------------------------------------------------------------

/// 1245800 -> "12,45,800"
String zbGroupIndian(int n) {
  final s = n.abs().toString();
  if (s.length <= 3) return s;
  final last3 = s.substring(s.length - 3);
  var rest = s.substring(0, s.length - 3);
  final parts = <String>[];
  while (rest.length > 2) {
    parts.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) parts.insert(0, rest);
  return '${parts.join(',')},$last3';
}

/// Accepts num or strings like "₹1,500.50". Returns integer paise.
int? zbParsePaise(dynamic v) {
  num? n;
  if (v is num) {
    n = v;
  } else if (v is String) {
    n = num.tryParse(v.replaceAll(RegExp(r'[₹,\s]'), ''));
  }
  if (n == null || n.isNaN || n.isInfinite) return null;
  return (n * 100).round();
}

/// Plain-text amount: "₹8,240" or "₹8,240.50".
String zbFormatRupees(int paise) {
  final p = paise.abs();
  final r = p ~/ 100;
  final x = p % 100;
  return '₹${zbGroupIndian(r)}${x != 0 ? '.${x.toString().padLeft(2, '0')}' : ''}';
}

// ---------------------------------------------------------------------------
// Money states (ZB-DS 03). Map backend states to these six and nothing else.
// ---------------------------------------------------------------------------

enum ZbStatus { savedOnPhone, waitingToSync, syncing, processing, settled, failed }

/// Only COMPLETED/SETTLED becomes settled. Anything unrecognised is shown as
/// Processing, never as success (P1: money states are never rounded up).
ZbStatus zbStatusFrom(dynamic raw) {
  final s = (raw ?? '').toString().trim().toUpperCase().replaceAll(RegExp(r'[\s-]+'), '_');
  switch (s) {
    case 'LOCAL_CREATED':
    case 'SAVED_ON_PHONE':
      return ZbStatus.savedOnPhone;
    case 'PENDING_SYNC':
    case 'PENDING':
    case 'WAITING_TO_SYNC':
      return ZbStatus.waitingToSync;
    case 'SYNCING':
      return ZbStatus.syncing;
    case 'SERVER_ACCEPTED':
    case 'PROCESSING':
      return ZbStatus.processing;
    case 'COMPLETED':
    case 'SETTLED':
      return ZbStatus.settled;
    case 'FAILED':
    case 'REJECTED':
      return ZbStatus.failed;
    default:
      return ZbStatus.processing;
  }
}

extension ZbStatusX on ZbStatus {
  String get label => switch (this) {
    ZbStatus.savedOnPhone => 'Saved on phone',
    ZbStatus.waitingToSync => 'Waiting to sync',
    ZbStatus.syncing => 'Syncing',
    ZbStatus.processing => 'Processing',
    ZbStatus.settled => 'Settled',
    ZbStatus.failed => 'Failed',
  };

  bool get isSettled => this == ZbStatus.settled;

  /// Held / unsettled amounts always carry the hatch (P2).
  bool get isHeld => this != ZbStatus.settled && this != ZbStatus.failed;

  Color color(ZbColors c) => switch (this) {
    ZbStatus.savedOnPhone || ZbStatus.waitingToSync => c.pending,
    ZbStatus.syncing || ZbStatus.processing => c.syncing,
    ZbStatus.settled => c.settled,
    ZbStatus.failed => c.failed,
  };

  double get _ringFraction => switch (this) {
    ZbStatus.savedOnPhone => 0.25,
    ZbStatus.waitingToSync => 0.5,
    ZbStatus.syncing => 0.25,
    ZbStatus.processing => 0.75,
    _ => 1,
  };
}

// ---------------------------------------------------------------------------
// Glyph + word. Status never relies on colour alone.
// ---------------------------------------------------------------------------

class ZbStatusGlyph extends StatelessWidget {
  const ZbStatusGlyph(this.status, {super.key, this.size = 14});
  final ZbStatus status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final col = status.color(c);
    return ExcludeSemantics(
      child: switch (status) {
        ZbStatus.settled => Icon(Icons.check_circle_rounded, size: size, color: col),
        ZbStatus.failed => Icon(Icons.cancel_rounded, size: size, color: col),
        _ => SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _RingPainter(
              color: col,
              track: c.strong,
              fraction: status._ringFraction,
              dashedTrack: status == ZbStatus.savedOnPhone,
            ),
          ),
        ),
      },
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.color,
    required this.track,
    required this.fraction,
    required this.dashedTrack,
  });
  final Color color, track;
  final double fraction;
  final bool dashedTrack;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width / 7;
    final rect = Rect.fromLTWH(
        stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track;
    if (dashedTrack) {
      const n = 12;
      const sweep = 2 * math.pi / n;
      for (var i = 0; i < n; i++) {
        canvas.drawArc(rect, -math.pi / 2 + i * sweep, sweep * 0.55, false, trackPaint);
      }
    } else {
      canvas.drawArc(rect, 0, 2 * math.pi, false, trackPaint);
    }
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.color != color || o.track != track || o.fraction != fraction || o.dashedTrack != dashedTrack;
}

class ZbStatusLabel extends StatelessWidget {
  const ZbStatusLabel(this.status, {super.key, this.text});
  final ZbStatus status;

  /// Override the word, e.g. "Failed · not received".
  final String? text;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ZbStatusGlyph(status),
        const SizedBox(width: ZbSpace.s4),
        Flexible(
          child: Text(
            text ?? status.label,
            style: ZbType.label(status.color(c)).copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// The hatch: "held, not spendable". 135 degrees, 1.5 stroke / 7px period.
// ---------------------------------------------------------------------------

class ZbHatch extends StatelessWidget {
  const ZbHatch({super.key, required this.color, this.height = 3});
  final Color color;
  final double height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: height,
      child: CustomPaint(painter: _HatchPainter(color)),
    ),
  );
}

class _HatchPainter extends CustomPainter {
  _HatchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    for (double x = -size.height; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter o) => o.color != color;
}

// ---------------------------------------------------------------------------
// Amount text: sign, rupee, grouped digits, paise muted.
// ---------------------------------------------------------------------------

class ZbAmountText extends StatelessWidget {
  const ZbAmountText({
    super.key,
    required this.paise,
    required this.sign,
    required this.color,
    this.strike = false,
  });
  final int? paise;
  final String sign;
  final Color color;
  final bool strike;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final deco = strike ? TextDecoration.lineThrough : TextDecoration.none;
    final base = ZbType.titleS(color).copyWith(decoration: deco);
    if (paise == null) return Text('$sign₹—', style: base);
    final p = paise!.abs();
    final x = p % 100;
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          TextSpan(text: '$sign₹${zbGroupIndian(p ~/ 100)}'),
          if (x != 0)
            TextSpan(
              text: '.${x.toString().padLeft(2, '0')}',
              style: base.copyWith(color: c.textMuted),
            ),
        ],
      ),
      textAlign: TextAlign.end,
    );
  }
}

// ---------------------------------------------------------------------------
// Transaction row (ZB-DS 04): no avatar, direction in words + sign,
// 64 min height, 16 vertical padding, hatched underline when held,
// failed amounts struck through.
// ---------------------------------------------------------------------------

class ZbTransactionRow extends StatelessWidget {
  const ZbTransactionRow({
    super.key,
    required this.name,
    required this.meta,
    required this.paise,
    required this.incoming,
    required this.status,
    this.onTap,
  });

  final String name;
  final String meta;
  final int? paise;
  final bool incoming;
  final ZbStatus status;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final failed = status == ZbStatus.failed;
    final amountColor = failed
        ? c.textMuted
        : (status.isSettled && incoming ? c.settled : c.textPrimary);
    final statusText = failed
        ? (incoming ? 'Failed · not received' : 'Failed · money returned')
        : status.label;
    final spoken = paise == null ? 'amount unavailable' : '${zbFormatRupees(paise!).substring(1)} rupees';

    return Semantics(
      container: true,
      button: onTap != null,
      excludeSemantics: true,
      onTap: onTap,
      label: '$name. ${incoming ? 'Incoming' : 'Outgoing'} $spoken. $statusText. $meta',
      child: InkWell(
        onTap: onTap,
        splashFactory: NoSplash.splashFactory,
        highlightColor: c.sunken,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: ZbSpace.s16, vertical: ZbSpace.s16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ZbType.titleS(c.textPrimary)),
                      const SizedBox(height: ZbSpace.s4),
                      Text(meta, style: ZbType.bodyS(c.textMuted)),
                    ],
                  ),
                ),
                const SizedBox(width: ZbSpace.s12),
                // Amounts cap at 130% text scale; labels wrap instead.
                MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IntrinsicWidth(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ZbAmountText(
                              paise: paise,
                              sign: incoming ? '+' : '−',
                              color: amountColor,
                              strike: failed,
                            ),
                            if (status.isHeld) ...[
                              const SizedBox(height: 2),
                              ZbHatch(color: c.pending),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: ZbSpace.s4),
                      ZbStatusLabel(status, text: statusText),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}