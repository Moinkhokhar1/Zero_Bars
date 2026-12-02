import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/theme_provider.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars design tokens (same values as payment_sheet_screen.dart).
// Move to a shared tokens file when you restyle the remaining screens.
// ─────────────────────────────────────────────────────────────────────────────
class _Zb {
  const _Zb(this.dark);
  final bool dark;

  static const volt = Color(0xFFC6F36B);
  static const onVolt = Color(0xFF0E151C);
  static const ink = Color(0xFFF5F6F2);

  Color get canvas => dark ? const Color(0xFF0B1117) : const Color(0xFFF5F6F2);
  Color get surface => dark ? const Color(0xFF121A22) : const Color(0xFFFFFFFF);
  Color get sunken => dark ? const Color(0xFF070B0F) : const Color(0xFFECEEE8);
  Color get textPrimary =>
      dark ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);
  Color get textSecondary =>
      dark ? const Color(0xFFB7BFC6) : const Color(0xFF3A4653);
  Color get textMuted =>
      dark ? const Color(0xFF8E979F) : const Color(0xFF646C73);
  Color get hairline =>
      dark ? const Color(0xFF26323D) : const Color(0xFFE2E4DE);
  Color get actionPrimary =>
      dark ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);
  Color get onActionPrimary => dark ? const Color(0xFF0B1117) : ink;
  Color get pending => dark ? const Color(0xFFF2B84B) : const Color(0xFF9A5B00);
  Color get offline => dark ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      dark ? const Color(0x24A9B9C7) : const Color(0xFFE5EBF0);
}

// Diagonal hatch = "held, not spendable" (design rule P2).
class _HatchPainter extends CustomPainter {
  _HatchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.butt;
    canvas.clipRect(Offset.zero & size);
    for (double x = -size.height; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
  }

  @override
  bool shouldRepaint(covariant _HatchPainter old) => old.color != color;
}

// Draws the checkmark stroke progressively (progress 0..1).
class _CheckPainter extends CustomPainter {
  _CheckPainter(this.progress, this.color);
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width * 0.20, size.height * 0.54)
      ..lineTo(size.width * 0.42, size.height * 0.74)
      ..lineTo(size.width * 0.80, size.height * 0.30);

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    for (final m in path.computeMetrics()) {
      canvas.drawPath(m.extractPath(0, m.length * progress), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _CheckPainter old) =>
      old.progress != progress || old.color != color;
}

// Ripple rings + particle burst radiating out from the badge (t: 0..1).
class _BurstPainter extends CustomPainter {
  _BurstPainter(this.t, this.ink);
  final double t;
  final Color ink;
  static const _n = 18;

  @override
  void paint(Canvas canvas, Size size) {
    if (t <= 0 || t >= 1) return;
    final c = size.center(Offset.zero);

    // Two ripple rings, the second slightly delayed.
    for (var i = 0; i < 2; i++) {
      final rt = ((t - i * 0.18) / 0.82).clamp(0.0, 1.0);
      if (rt <= 0 || rt >= 1) continue;
      final e = Curves.easeOutCubic.transform(rt);
      canvas.drawCircle(
        c,
        44 + 56 * e,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5 + 2.5 * (1 - e)
          ..color = _Zb.volt.withValues(alpha: 0.9 * (1 - e)),
      );
    }

    // Particles: big volt dots (with ink outline) + small ink dots.
    final e = Curves.easeOutCubic.transform(t);
    final alpha = (1 - Curves.easeIn.transform(t)).clamp(0.0, 1.0);
    for (var i = 0; i < _n; i++) {
      final a = (i / _n) * 2 * math.pi + (i.isEven ? 0.12 : -0.12);
      final d = 50 + (34 + (i % 3) * 12.0) * e;
      final pos = c + Offset(math.cos(a), math.sin(a)) * d;
      final r = (i.isEven ? 5.0 : 2.5) * (1 - t * 0.6);
      if (i.isEven) {
        canvas.drawCircle(
            pos, r, Paint()..color = _Zb.volt.withValues(alpha: alpha));
        canvas.drawCircle(
          pos,
          r,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = ink.withValues(alpha: 0.5 * alpha),
        );
      } else {
        canvas.drawCircle(pos, r, Paint()..color = ink.withValues(alpha: alpha));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BurstPainter old) =>
      old.t != t || old.ink != ink;
}

class PaymentSuccessAnimation extends StatefulWidget {
  /// Amount as typed, e.g. "450" or "450.5".
  final String amount;
  final String receiverName;
  final String transactionId;

  /// true = saved on the phone, will send when back online.
  final bool offline;
  final DateTime time;
  final VoidCallback onDone;

  const PaymentSuccessAnimation({
    super.key,
    required this.amount,
    required this.receiverName,
    required this.transactionId,
    required this.time,
    required this.onDone,
    this.offline = false,
  });

  @override
  State<PaymentSuccessAnimation> createState() =>
      _PaymentSuccessAnimationState();
}

class _PaymentSuccessAnimationState extends State<PaymentSuccessAnimation>
    with SingleTickerProviderStateMixin {
  final AudioPlayer _player = AudioPlayer();
  late final AnimationController _ctrl;
  late final Animation<double> _badge;
  late final Animation<double> _check;
  late final Animation<double> _burst;
  late final Animation<double> _count;
  bool _copied = false;

  @override
  void initState() {
    super.initState();
    // One master timeline (2s). Everything below is an interval of it.
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2000));
    _badge = CurvedAnimation(
        parent: _ctrl, curve: const Interval(0.0, 0.2, curve: Curves.easeOutBack));
    _check = CurvedAnimation(
        parent: _ctrl, curve: const Interval(0.14, 0.34, curve: Curves.easeOut));
    _burst = CurvedAnimation(
        parent: _ctrl, curve: const Interval(0.12, 0.8));
    _count = CurvedAnimation(
        parent: _ctrl, curve: const Interval(0.28, 0.6, curve: Curves.easeOutCubic));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      _player.play(AssetSource('sounds/success.mp3')).catchError((_) {});
      if (MediaQuery.of(context).disableAnimations) {
        _ctrl.value = 1; // reduced motion: show final state immediately
      } else {
        _ctrl.forward();
      }
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _player.dispose();
    super.dispose();
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  // Indian grouping: 1,00,000 not 100,000.
  String _group(String digits) {
    if (digits.length <= 3) return digits;
    final last3 = digits.substring(digits.length - 3);
    var rest = digits.substring(0, digits.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    return '${parts.join(',')},$last3';
  }

  // Returns [intPart, fracPart] — paise only when non-zero.
  List<String> _split(double v) {
    final isWhole = (v - v.truncateToDouble()).abs() < 0.005;
    if (isWhole) return [_group(v.truncate().toString()), ''];
    final s = v.toStringAsFixed(2).split('.');
    return [_group(s[0]), '.${s[1]}'];
  }

  String _formatTime(DateTime t) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final mm = t.minute.toString().padLeft(2, '0');
    final ampm = t.hour >= 12 ? 'PM' : 'AM';
    return '${t.day} ${months[t.month - 1]} ${t.year} · $h12:$mm $ampm';
  }

  TextStyle _t(
      double size,
      FontWeight weight,
      Color color, {
        double? height,
        double letterSpacing = 0,
        bool mono = false,
      }) =>
      TextStyle(
        fontFamily: mono ? 'GeistMono' : 'Geist',
        fontFamilyFallback: const ['Inter', 'Roboto'],
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height != null ? height / size : null,
        letterSpacing: letterSpacing,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  Future<void> _copyId() async {
    await Clipboard.setData(ClipboardData(text: widget.transactionId));
    HapticFeedback.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final z = _Zb(context.watch<ThemeProvider>().isDark);

    return Scaffold(
      backgroundColor: z.canvas,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      const SizedBox(height: 32),
                      _badgeWidget(z),
                      const SizedBox(height: 16),
                      _details(z),
                    ],
                  ),
                ),
              ),
              _stagger(0.8, _doneButton(z)),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badgeWidget(_Zb z) {
    return SizedBox(
      height: 132,
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _burst,
                builder: (_, __) => CustomPaint(
                    painter: _BurstPainter(_burst.value, z.textPrimary)),
              ),
            ),
          ),
          _badgeCore(z),
        ],
      ),
    );
  }

  Widget _badgeCore(_Zb z) {
    return Semantics(
      label: widget.offline ? 'Payment saved' : 'Payment successful',
      child: ScaleTransition(
        scale: _badge,
        child: Container(
          width: 88,
          height: 88,
          decoration: const BoxDecoration(
            color: _Zb.volt,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: AnimatedBuilder(
              animation: _check,
              builder: (_, __) => CustomPaint(
                size: const Size(40, 40),
                painter: _CheckPainter(
                    math.min(1.0, _check.value), _Zb.onVolt),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Fade + rise into place; [start]/[len] are fractions of the master timeline.
  Widget _stagger(double start, Widget child, {double len = 0.2}) {
    final a = CurveTween(
      curve: Interval(start, math.min(1.0, start + len),
          curve: Curves.easeOutCubic),
    ).animate(_ctrl);
    return FadeTransition(
      opacity: a,
      child: SlideTransition(
        position:
        Tween<Offset>(begin: const Offset(0, 0.25), end: Offset.zero)
            .animate(a),
        child: child,
      ),
    );
  }

  Widget _details(_Zb z) {
    final amount = double.tryParse(widget.amount) ?? 0;
    final isWhole = (amount - amount.truncateToDouble()).abs() < 0.005;

    return Column(
      children: [
        _stagger(
          0.18,
          Text(
            widget.offline ? 'Saved on your phone' : 'Payment successful',
            style: _t(20, FontWeight.w600, z.textPrimary,
                height: 26, letterSpacing: -0.2),
          ),
        ),
        const SizedBox(height: 16),
        _stagger(
          0.2,
          AnimatedBuilder(
            animation: _count,
            builder: (_, __) {
              final t = _count.value;
              // Count up from 0. Whole amounts tick in whole rupees.
              final cur = t >= 1
                  ? amount
                  : (isWhole ? (amount * t).roundToDouble() : amount * t);
              final parts = _split(cur);
              return _bigAmount(z, parts[0], parts[1]);
            },
          ),
        ),
        const SizedBox(height: 8),
        _stagger(
          0.4,
          Text(
            widget.offline
                ? 'to ${widget.receiverName} · sends when you reconnect'
                : 'to ${widget.receiverName}',
            textAlign: TextAlign.center,
            style: _t(17, FontWeight.w400, z.textSecondary, height: 24),
          ),
        ),
        const SizedBox(height: 24),
        _stagger(
          0.46,
          _ledgerRow(
            z,
            'To',
            Text(widget.receiverName,
                textAlign: TextAlign.right,
                style: _t(17, FontWeight.w600, z.textPrimary, height: 22)),
          ),
        ),
        _stagger(
          0.52,
          _ledgerRow(
            z,
            'Date',
            Text(_formatTime(widget.time),
                textAlign: TextAlign.right,
                style: _t(15, FontWeight.w400, z.textPrimary, height: 20)),
          ),
        ),
        _stagger(
          0.58,
          _ledgerRow(
            z,
            'Mode',
            Text(
              widget.offline ? 'Offline · held until it sends' : 'Online',
              textAlign: TextAlign.right,
              style: _t(17, FontWeight.w600, z.textPrimary, height: 22),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _stagger(0.66, _txnBlock(z)),
        if (widget.offline) ...[
          const SizedBox(height: 12),
          _stagger(0.72, _offlineBanner(z)),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  // amount.xl: ₹ at 0.62em, top-aligned; paise muted. Hatch underline = held.
  Widget _bigAmount(_Zb z, String intPart, String frac) {
    const size = 56.0;
    Widget row = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6, right: 2),
          child: Text('₹',
              style: _t(size * 0.62, FontWeight.w600, z.textPrimary,
                  height: size)),
        ),
        Text.rich(TextSpan(children: [
          TextSpan(
              text: intPart,
              style: _t(size, FontWeight.w600, z.textPrimary,
                  height: size, letterSpacing: size * -0.04)),
          if (frac.isNotEmpty)
            TextSpan(
                text: frac,
                style: _t(size, FontWeight.w600, z.textMuted,
                    height: size, letterSpacing: size * -0.04)),
        ])),
      ],
    );

    if (widget.offline) {
      row = IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            row,
            const SizedBox(height: 4),
            SizedBox(
              height: 3,
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: _count.value.clamp(0.0, 1.0),
                child: CustomPaint(painter: _HatchPainter(z.pending)),
              ),
            ),
          ],
        ),
      );
    }

    return Semantics(
      label: 'Amount ₹$intPart$frac',
      child: FittedBox(fit: BoxFit.scaleDown, child: row),
    );
  }

  Widget _ledgerRow(_Zb z, String label, Widget value) {
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: z.hairline)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(label, style: _t(15, FontWeight.w400, z.textMuted, height: 22)),
          const SizedBox(width: 16),
          Expanded(
              child: Align(alignment: Alignment.centerRight, child: value)),
        ],
      ),
    );
  }

  // Transaction ID: mono, tap to copy.
  Widget _txnBlock(_Zb z) {
    return Semantics(
      button: true,
      label: 'Transaction ID ${widget.transactionId}. Tap to copy.',
      child: Material(
        color: z.sunken,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: _copyId,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('TRANSACTION ID',
                          style: _t(11, FontWeight.w600, z.textMuted,
                              height: 14, letterSpacing: 1.3, mono: true)),
                      const SizedBox(height: 6),
                      Text(widget.transactionId,
                          style: _t(13, FontWeight.w400, z.textPrimary,
                              height: 18, mono: true)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_copied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 16, color: z.textSecondary),
                    const SizedBox(width: 4),
                    Text(_copied ? 'Copied' : 'Copy',
                        style: _t(13, FontWeight.w500, z.textSecondary,
                            height: 16)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _offlineBanner(_Zb z) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: z.offlineBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.signal_cellular_0_bar_rounded, size: 20, color: z.offline),
          const SizedBox(width: 12),
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(
                  text: 'Not sent yet. ',
                  style: _t(15, FontWeight.w600, z.textPrimary, height: 22)),
              TextSpan(
                  text:
                  'We’ll send it when you reconnect. Track it in Pending.',
                  style: _t(15, FontWeight.w400, z.textSecondary, height: 22)),
            ])),
          ),
        ],
      ),
    );
  }

  // Done = primary (ink) button. The volt "money" button is only for Pay.
  Widget _doneButton(_Zb z) {
    return Semantics(
      button: true,
      label: 'Done',
      child: Material(
        color: z.actionPrimary,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: widget.onDone,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: Center(
              child: Text('Done',
                  style: _t(17, FontWeight.w600, z.onActionPrimary,
                      height: 22)),
            ),
          ),
        ),
      ),
    );
  }
}