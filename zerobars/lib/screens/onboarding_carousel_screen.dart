import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/storage_service.dart';
import 'login_screen.dart';
import 'register_screen.dart';

// ── ZB-DS semantic tokens (light) ──────────────────────────────────
const _ink950 = Color(0xFF0E151C);
const _ink700 = Color(0xFF3A4653);
const _ink500 = Color(0xFF646C73);
const _ink400 = Color(0xFF8E979F);
const _volt = Color(0xFFC6F36B);
const _paper = Color(0xFFF5F6F2); // bg.canvas
const _surface = Colors.white; // bg.surface
const _sunken = Color(0xFFECEEE8); // bg.sunken
const _hairline = Color(0xFFE2E4DE); // border.hairline
const _strong = Color(0xFFC9CDC4); // border.strong
const _textOnSlab = Color(0xFFEEF1EC);

// Status colours (colour + bg)
const _settled = Color(0xFF1E7046);
const _pending = Color(0xFF9A5B00);
const _pendingBg = Color(0xFFFBEFD8);
const _failed = Color(0xFFB42318);
const _offline = Color(0xFF45596B);
const _offlineBg = Color(0xFFE5EBF0);

// Motion
const _easeStd = Cubic(0.2, 0, 0, 1);
const _durSlow = Duration(milliseconds: 320);

// ── Type ───────────────────────────────────────────────────────────
// Geist / Geist Mono if bundled, otherwise the fallback stack.
TextStyle _ts(double size,
    {double? lh,
      FontWeight w = FontWeight.w400,
      Color c = _ink950,
      double ls = 0}) =>
    TextStyle(
      fontFamily: 'Geist',
      fontFamilyFallback: const ['Inter', 'Roboto'],
      fontSize: size,
      height: lh != null ? lh / size : null,
      fontWeight: w,
      color: c,
      letterSpacing: size * ls,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

TextStyle _mono(double size, {Color c = _ink500, FontWeight w = FontWeight.w600}) =>
    TextStyle(
      fontFamily: 'GeistMono',
      fontFamilyFallback: const ['RobotoMono', 'monospace'],
      fontSize: size,
      height: 14 / 11,
      fontWeight: w,
      color: c,
      letterSpacing: size * 0.12,
    );

const _onboardingSeenKey = 'has_seen_onboarding';

Future<void> _markOnboardingSeen() =>
    StorageService.setItem(_onboardingSeenKey, '1');

// ══════════════════════════════════════════════════════════════════
//  Carousel
// ══════════════════════════════════════════════════════════════════
class OnboardingCarouselScreen extends StatefulWidget {
  const OnboardingCarouselScreen({super.key});

  @override
  State<OnboardingCarouselScreen> createState() =>
      _OnboardingCarouselScreenState();
}

class _OnboardingCarouselScreenState extends State<OnboardingCarouselScreen> {
  final _controller = PageController();
  int _page = 0;

  static const _slides = [
    _SlideData(
      title: 'Spendable first.\nHeld in hatch.',
      body:
      'Your balance shows only what you can spend right now. Money waiting on a payment is hatched, never mixed in.',
      illustration: _SlabIllustration(),
    ),
    _SlideData(
      title: 'Offline is a mode,\nnot an error.',
      body:
      'No signal? Payments are saved on your phone and sent when you’re back online.',
      illustration: _OfflineIllustration(),
    ),
    _SlideData(
      title: 'Only “Settled”\nmeans paid.',
      body:
      'Every payment says exactly where it is. We never call it paid until the server does.',
      illustration: _StatesIllustration(),
    ),
  ];

  void _goToFinal() {
    _markOnboardingSeen();
    // push (not pushReplacement) — keeps AppRoot's route at the bottom of
    // the stack so it can be popped back to on successful login/register.
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const _OnboardingFinalScreen()),
    );
  }

  void _next() {
    if (_page == _slides.length - 1) {
      _goToFinal();
      return;
    }
    // Reduced motion: no slide animation.
    if (MediaQuery.of(context).disableAnimations) {
      _controller.jumpToPage(_page + 1);
    } else {
      _controller.nextPage(duration: _durSlow, curve: _easeStd);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLast = _page == _slides.length - 1;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: _paper,
        body: SafeArea(
          child: Column(
            children: [
              // Header: ledger counter + Skip (tertiary)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 8, 0),
                child: Row(
                  children: [
                    Text(
                      '0${_page + 1} / 0${_slides.length}',
                      style: _mono(11),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _goToFinal,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(64, 48),
                        foregroundColor: _ink700,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: Text('Skip',
                          style: _ts(15, w: FontWeight.w600, c: _ink700)),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: PageView.builder(
                  controller: _controller,
                  itemCount: _slides.length,
                  onPageChanged: (i) => setState(() => _page = i),
                  itemBuilder: (context, i) => _SlideView(data: _slides[i]),
                ),
              ),
              // Footer: rule indicators + primary button
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Column(
                  children: [
                    Row(
                      children: List.generate(
                        _slides.length,
                            (i) => AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          curve: _easeStd,
                          margin: const EdgeInsets.only(right: 6),
                          width: i == _page ? 24 : 8,
                          height: 3,
                          decoration: BoxDecoration(
                            color: i == _page ? _ink950 : _strong,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    _ZbButton(
                      label: isLast ? 'Continue' : 'Next',
                      background: _ink950,
                      foreground: Colors.white,
                      onTap: _next,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SlideData {
  final String title;
  final String body;
  final Widget illustration;
  const _SlideData({
    required this.title,
    required this.body,
    required this.illustration,
  });
}

class _SlideView extends StatelessWidget {
  final _SlideData data;
  const _SlideView({required this.data});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(width: 335, child: data.illustration),
              ),
            ),
          ),
          Container(height: 1, color: _ink950), // ledger rule
          const SizedBox(height: 20),
          Text(data.title,
              style: _ts(28, lh: 32, w: FontWeight.w600, ls: -0.02)),
          const SizedBox(height: 12),
          Text(data.body, style: _ts(17, lh: 24, c: _ink700)),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Illustrations — built from real components
// ══════════════════════════════════════════════════════════════════

// 1 · Wallet Slab (state B: offline, 2 payments held)
class _SlabIllustration extends StatelessWidget {
  const _SlabIllustration();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _ink950,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('AVAILABLE TO SPEND', style: _mono(11, c: _ink400)),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('₹',
                    style: _ts(40 * 0.62,
                        w: FontWeight.w600, c: _textOnSlab)),
              ),
              const SizedBox(width: 2),
              Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text: '7,750',
                      style: _ts(40,
                          lh: 44, w: FontWeight.w600, c: _textOnSlab, ls: -0.035)),
                  TextSpan(
                      text: '.50',
                      style: _ts(40,
                          lh: 44, w: FontWeight.w600, c: _ink400, ls: -0.035)),
                ]),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Split bar: volt = available, hatch = held (24px floor)
          SizedBox(
            height: 6,
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: _volt,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                const SizedBox(width: 3),
                SizedBox(
                  width: 24,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: CustomPaint(
                      painter: _HatchPainter(const Color(0xFFB7BFC6)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(height: 1, color: const Color(0xFF26323D)),
          const SizedBox(height: 14),
          Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: CustomPaint(
                    painter: _HatchPainter(const Color(0xFFB7BFC6)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text('₹490 held for 2 payments',
                  style: _ts(15, lh: 22, c: _textOnSlab)),
              const Spacer(),
              Text('Why?', style: _ts(13, lh: 18, c: _ink400)),
            ],
          ),
        ],
      ),
    );
  }
}

// 2 · Hollow bars + Baseline, with the Offline band
class _OfflineIllustration extends StatelessWidget {
  const _OfflineIllustration();

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 120,
          height: 120,
          child: CustomPaint(
            painter: _MarkPainter(bars: _ink500, baseline: _volt),
          ),
        ),
        const SizedBox(height: 28),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _offlineBg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CustomPaint(
                  painter: _MarkPainter(bars: _offline, baseline: _offline),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: 'You’re offline. ',
                        style: _ts(15, lh: 22, w: FontWeight.w600, c: _ink950)),
                    TextSpan(
                        text:
                        'Payments still work. They’re saved on your phone and sync when you reconnect.',
                        style: _ts(15, lh: 22, c: _ink700)),
                  ]),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// 3 · Transaction rows with the money-state vocabulary
enum _Tx { settled, waiting, failed }

class _StatesIllustration extends StatelessWidget {
  const _StatesIllustration();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _hairline),
      ),
      child: const Column(
        children: [
          _TxRow(
              name: 'Kiran Tea Stall',
              meta: 'Sent · 14:32',
              amount: '−₹40',
              state: _Tx.settled),
          Divider(height: 1, color: _hairline),
          _TxRow(
              name: 'Sharma Medicals',
              meta: 'Sent offline · 09:48',
              amount: '−₹450',
              state: _Tx.waiting),
          Divider(height: 1, color: _hairline),
          _TxRow(
              name: 'zb.unknown.42',
              meta: 'Sent offline · Yesterday',
              amount: '₹2,000',
              state: _Tx.failed),
        ],
      ),
    );
  }
}

class _TxRow extends StatelessWidget {
  final String name;
  final String meta;
  final String amount;
  final _Tx state;
  const _TxRow({
    required this.name,
    required this.meta,
    required this.amount,
    required this.state,
  });

  @override
  Widget build(BuildContext context) {
    final (IconData icon, String word, Color color) = switch (state) {
      _Tx.settled => (Icons.check_circle_rounded, 'Settled', _settled),
      _Tx.waiting => (Icons.timelapse_rounded, 'Waiting to sync', _pending),
      _Tx.failed => (Icons.close_rounded, 'Failed · returned', _failed),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: _ts(17, lh: 22, w: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(meta, style: _ts(13, lh: 18, c: _ink500)),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                amount,
                style: _ts(17, lh: 22, w: FontWeight.w600,
                    c: state == _Tx.failed ? _ink500 : _ink950)
                    .copyWith(
                  decoration: state == _Tx.failed
                      ? TextDecoration.lineThrough
                      : TextDecoration.none,
                ),
              ),
              // Pending amounts carry the 3px hatched underline
              if (state == _Tx.waiting)
                Container(
                  margin: const EdgeInsets.only(top: 1),
                  width: 52,
                  height: 3,
                  child: CustomPaint(painter: _HatchPainter(_pending)),
                )
              else
                const SizedBox(height: 4),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 14, color: color),
                  const SizedBox(width: 4),
                  Text(word,
                      style: _ts(13, lh: 18, w: FontWeight.w600, c: color)),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Final screen — port of the dark "Welcome" screen
// ══════════════════════════════════════════════════════════════════
class _OnboardingFinalScreen extends StatelessWidget {
  const _OnboardingFinalScreen();

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _ink950,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('zerobars',
                    style: _ts(28, lh: 32, w: FontWeight.w600,
                        c: _textOnSlab, ls: -0.03)),
                const SizedBox(height: 56),
                Text(
                  'Payments that keep\nmoving, even when\nyour internet doesn’t.',
                  style: _ts(40, lh: 46, w: FontWeight.w600,
                      c: _textOnSlab, ls: -0.03),
                ),
                const SizedBox(height: 16),
                Text(
                  'Pay and get paid offline. We sync it the moment you’re back.',
                  style: _ts(17, lh: 24, c: const Color(0xFFB7BFC6)),
                ),
                const SizedBox(height: 40),
                SizedBox(
                  width: 64,
                  height: 64,
                  child: CustomPaint(
                    painter: _MarkPainter(
                        bars: const Color(0xFF8E979F),
                        baseline: const Color(0xFFB7BFC6)),
                  ),
                ),
                const Spacer(),
                _ZbButton(
                  label: 'Create account',
                  background: _volt,
                  foreground: _ink950,
                  onTap: () {
                    // push, not pushReplacement — see splash_screen.dart.
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const RegisterScreen()),
                    );
                  },
                ),
                const SizedBox(height: 12),
                _ZbButton(
                  label: 'Log in',
                  background: Colors.transparent,
                  foreground: _textOnSlab,
                  border: _textOnSlab,
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const LoginScreen()),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Shared button (52 · radius 12 · flat)
// ══════════════════════════════════════════════════════════════════
class _ZbButton extends StatelessWidget {
  final String label;
  final Color background;
  final Color foreground;
  final Color? border;
  final VoidCallback onTap;
  const _ZbButton({
    required this.label,
    required this.background,
    required this.foreground,
    required this.onTap,
    this.border,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: border != null
              ? BorderSide(color: border!, width: 1)
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: Center(
              child: Text(label,
                  style: _ts(17, w: FontWeight.w600, c: foreground)),
            ),
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Painters
// ══════════════════════════════════════════════════════════════════

/// The hatch: "held, not spendable". 135° · 1.5px lines · 7px apart.
class _HatchPainter extends CustomPainter {
  final Color color;
  const _HatchPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    const step = 7.0 * 1.4142; // 7px perpendicular spacing
    for (double x = -size.height; x < size.width + size.height; x += step) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter old) => old.color != color;
}

/// The mark: hollow bars (signal absent) over a solid Baseline.
class _MarkPainter extends CustomPainter {
  final Color bars;
  final Color baseline;
  const _MarkPainter({required this.bars, required this.baseline});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final small = s < 24; // below 24px: baseline only, no outlines
    final stroke = (s * 0.045).clamp(1.2, 4.0);

    if (!small) {
      final stroke0 = Paint()
        ..color = bars
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke;
      final barW = s * 0.14;
      final gap = s * 0.08;
      final total = barW * 4 + gap * 3;
      final left = (s - total) / 2;
      final bottom = s * 0.72;
      const heights = [0.22, 0.42, 0.62, 0.82];
      for (var i = 0; i < 4; i++) {
        final h = s * heights[i] * 0.72;
        final r = RRect.fromRectAndRadius(
          Rect.fromLTWH(left + i * (barW + gap), bottom - h, barW, h),
          Radius.circular(barW * 0.25),
        );
        canvas.drawRRect(r, stroke0);
      }
    }

    final bl = Paint()..color = baseline;
    final blH = (s * 0.07).clamp(2.0, 6.0);
    final blW = small ? s * 0.7 : s * 0.78;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH((s - blW) / 2, s * 0.80, blW, blH),
        Radius.circular(blH / 2),
      ),
      bl,
    );
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.bars != bars || old.baseline != baseline;
}