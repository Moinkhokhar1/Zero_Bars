import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/zb_tokens.dart';
import '../widgets/zb_mark.dart';
import 'onboarding_carousel_screen.dart';

/// First screen a brand-new user sees: the ZeroBars mark and wordmark on ink,
/// then a hand-off to [OnboardingCarouselScreen] once the intro finishes.
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  static const _ease = Cubic(.2, 0, 0, 1); // ease.std

  late final AnimationController _controller =
  AnimationController(vsync: this);
  late final Animation<double> _fade =
  CurvedAnimation(parent: _controller, curve: _ease);

  Timer? _timer;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;

    // dur.slow 320. Reduced motion: a 120ms crossfade.
    final reduce = MediaQuery.of(context).disableAnimations;
    _controller.duration = Duration(milliseconds: reduce ? 120 : 320);
    _controller.forward();

    _timer = Timer(const Duration(milliseconds: 2000), _next);
  }

  void _next() {
    if (!mounted) return;
    final reduce = MediaQuery.of(context).disableAnimations;
    final dur = Duration(milliseconds: reduce ? 120 : 320);

    // IMPORTANT: push, never pushReplacement, here. This widget is
    // rendered inline by AppRoot (main.dart) as its *first* route, the
    // route AppRoot itself relies on staying put so it can pop back to
    // it (and react to auth state) once login/registration succeeds.
    // pushReplacement would remove that first route from the stack
    // entirely and silently break sign-in.
    Navigator.of(context).push(
      PageRouteBuilder(
        transitionDuration: dur,
        reverseTransitionDuration: dur,
        pageBuilder: (_, __, ___) => const OnboardingCarouselScreen(),
        transitionsBuilder: (_, anim, __, child) => FadeTransition(
          opacity: anim.drive(CurveTween(curve: _ease)),
          child: child,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: ZbColors.light.slab, // ink-950, in both themes
        body: FadeTransition(
          opacity: _fade,
          child: const Center(child: ZbLockup()),
        ),
      ),
    );
  }
}