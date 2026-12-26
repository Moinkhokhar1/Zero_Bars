import 'package:flutter/material.dart';
import '../services/app_lock_service.dart';
import '../theme/zb_tokens.dart';
import '../services/pin_security.dart';
import '../widgets/forgot_pin_flow.dart';
import '../widgets/pin_lockout.dart';
import '../widgets/zb_pin_pad.dart';

const _pinLength = 6;

class LockScreen extends StatefulWidget {
  final VoidCallback onUnlocked;
  const LockScreen({super.key, required this.onUnlocked});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> with PinLockoutMixin<LockScreen> {
  String _input = '';
  String? _error;
  bool _bioAvailable = false;
  bool _checking = false; // true while verifyPin is in flight

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkBiometrics());
    WidgetsBinding.instance.addPostFrameCallback((_) => loadPinLockout());
  }

  // ── Biometrics ────────────────────────────────────────────────────────────

  Future<void> _checkBiometrics() async {
    try {
      final enabled = await AppLockService.instance.isBiometricEnabled();
      final canUse = await AppLockService.instance.canUseBiometrics();
      if (!mounted) return;
      if (enabled && canUse) {
        setState(() => _bioAvailable = true);
        _tryBiometric();
      }
    } catch (_) {/* PIN keypad is always available */}
  }

  Future<void> _tryBiometric() async {
    if (_checking) return;
    try {
      final ok = await AppLockService.instance.authenticateWithBiometrics();
      if (ok && mounted) widget.onUnlocked();
    } catch (_) {/* cancelled or failed: stay on the PIN keypad */}
  }

  // ── PIN input ─────────────────────────────────────────────────────────────

  void _onDigit(String d) {
    if (_input.length >= _pinLength || _checking || isPinLocked) return;
    setState(() {
      _input += d;
      _error = null;
    });
    if (_input.length == _pinLength) {
      Future.delayed(const Duration(milliseconds: 120), _submit);
    }
  }

  void _onBackspace() {
    if (_input.isEmpty || _checking) return;
    setState(() {
      _input = _input.substring(0, _input.length - 1);
      _error = null;
    });
  }

  void _onClear() {
    if (_checking || _input.isEmpty) return;
    setState(() {
      _input = '';
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (!mounted || _checking || isPinLocked || _input.length != _pinLength) return;
    setState(() => _checking = true);

    PinCheck check;
    try {
      check = await AppLockService.instance.verifyPinChecked(_input);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'We couldn’t check your PIN. Your money isn’t affected. Try again.';
        _input = '';
        _checking = false;
      });
      return;
    }
    if (!mounted) return;

    if (check.ok) {
      widget.onUnlocked();
    } else if (check.lockedFor != null) {
      // Too many wrong PINs: pause entry (also when it was already paused).
      setState(() {
        _error = null;
        _input = '';
        _checking = false;
      });
      startPinLockout(check.lockedFor!);
    } else {
      setState(() {
        _error = check.status == PinCheckStatus.wrong
            ? wrongPinMessage(check, 'Your money isn’t affected.')
            : 'We couldn’t check your PIN. Your money isn’t affected. Try again.';
        _input = '';
        _checking = false;
      });
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);

    return Scaffold(
      backgroundColor: c.canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: ZbSpace.gutter),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: ZbSpace.s48),
                    Semantics(
                      header: true,
                      child: Text('Enter your PIN', style: ZbType.titleL(c.textPrimary)),
                    ),
                    const SizedBox(height: ZbSpace.s12),
                    Text(
                      'Enter your 6-digit PIN to unlock ZeroBars.',
                      style: ZbType.bodyL(c.textSecondary),
                    ),
                    const SizedBox(height: ZbSpace.s32),

                    // ↓↓↓ the three shared widgets go here ↓↓↓
                    ZbPinDots(filled: _input.length, length: _pinLength),
                    const SizedBox(height: ZbSpace.s16),
                    ZbPinStatus(error: lockoutMessage ?? _error, busyLabel: _checking ? 'Checking…' : null),
                    const Spacer(),
                    ZbPinKeypad(
                      onDigit: _onDigit,
                      onBackspace: _onBackspace,
                      onClear: _onClear,
                      onBio: _bioAvailable ? _tryBiometric : null,
                    ),
                    // ↑↑↑

                    const SizedBox(height: ZbSpace.s8),
                    Center(
                      child: TextButton(
                        onPressed: _checking ? null : () => showForgotPinFlow(context),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(ZbSpace.touch, ZbSpace.touch),
                          foregroundColor: c.textPrimary,
                          disabledForegroundColor: c.textMuted,
                          textStyle: ZbType.titleS(c.textPrimary)
                              .copyWith(decoration: TextDecoration.underline),
                        ),
                        child: const Text('Forgot PIN?'),
                      ),
                    ),
                    const SizedBox(height: ZbSpace.s16),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}