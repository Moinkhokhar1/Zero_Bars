import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/app_lock_service.dart';
import '../theme/zb_tokens.dart';
import '../widgets/zb_mark.dart';
import 'set_pin_screen.dart';
import 'biometric_prompt_screen.dart';
import 'lock_screen.dart';

/// Drop this widget around the signed-in part of the app (e.g. wrap
/// `HomeScreen` once `AuthProvider` has a user). It decides what to show
/// each time someone is signed in:
///
///   No PIN set yet  →  SetPinScreen → BiometricPromptScreen → [child]
///   PIN set         →  LockScreen → [child]
///
/// It should NOT wrap the login/register screens: PIN setup only makes
/// sense once someone actually has an account to protect.
///
/// ```dart
/// if (auth.user != null) return OnboardingGate(child: const HomeScreen());
/// ```
class OnboardingGate extends StatefulWidget {
  final Widget child;
  const OnboardingGate({super.key, required this.child});

  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

enum _GateStep { checking, error, setPin, biometric, lock, ready }

class _OnboardingGateState extends State<OnboardingGate> {
  _GateStep _step = _GateStep.checking;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final pinSet = await AppLockService.instance.isPinSet();
      if (!mounted) return;
      setState(() => _step = pinSet ? _GateStep.lock : _GateStep.setPin);
    } catch (_) {
      // Never fall through to the app when we can't tell whether it's locked.
      if (!mounted) return;
      setState(() => _step = _GateStep.error);
    }
  }

  void _retry() {
    setState(() => _step = _GateStep.checking);
    _init();
  }

  void _onPinSet() => setState(() => _step = _GateStep.biometric);
  void _onBiometricDone() => setState(() => _step = _GateStep.ready);
  void _onUnlocked() => setState(() => _step = _GateStep.ready);

  @override
  Widget build(BuildContext context) {
    return switch (_step) {
      _GateStep.ready => widget.child,
      _GateStep.checking => const _Splash(),
      _GateStep.error => _GateError(onRetry: _retry),
      _GateStep.setPin => SetPinScreen(onPinSet: _onPinSet),
      _GateStep.biometric => BiometricPromptScreen(onDone: _onBiometricDone),
      _GateStep.lock => LockScreen(onUnlocked: _onUnlocked),
    };
  }
}

// ── Splash (ZB-DS page 10): ink-950, mark + wordmark, nothing else ──────────

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: ZbColors.light.slab, // ink-950, in both themes
        body: Semantics(
          label: 'Loading ZeroBars',
          child: const Center(child: ZbLockup()),
        ),
      ),
    );
  }
}

// ── Error: what happened / is my money affected / what do I do ─────────────

class _GateError extends StatelessWidget {
  const _GateError({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Scaffold(
      backgroundColor: c.canvas,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: ZbSpace.gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: ZbSpace.s48),
              Semantics(
                header: true,
                child: Text('We couldn’t open ZeroBars',
                    style: ZbType.titleL(c.textPrimary)),
              ),
              const SizedBox(height: ZbSpace.s12),
              Text(
                'We couldn’t check your app lock on this phone. '
                    'Your money isn’t affected. Try again.',
                style: ZbType.bodyL(c.textSecondary),
              ),
              const Spacer(),
              SizedBox(
                height: 52,
                child: FilledButton(
                  onPressed: onRetry,
                  style: FilledButton.styleFrom(
                    backgroundColor: c.actionPrimary,
                    foregroundColor: c.surface,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(ZbRadius.md)),
                    textStyle: ZbType.titleS(c.surface),
                  ),
                  child: const Text('Try again'),
                ),
              ),
              const SizedBox(height: ZbSpace.s16),
            ],
          ),
        ),
      ),
    );
  }
}