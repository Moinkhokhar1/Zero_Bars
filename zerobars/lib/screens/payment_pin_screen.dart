import 'package:flutter/material.dart';
import '../services/app_lock_service.dart';
import '../theme/zb_tokens.dart';
import '../services/pin_security.dart';
import '../widgets/forgot_pin_flow.dart';
import '../widgets/pin_lockout.dart';
import '../widgets/zb_pin_pad.dart';

const _pinLength = 6;

/// ZeroBars payment PIN gate: reuses the same PIN / biometric the user set
/// during app onboarding. Returns `true` when verified, `false` on cancel.
class PaymentPinScreen extends StatefulWidget {
  final String title;
  final String subtitle;

  const PaymentPinScreen({
    super.key,
    this.title = 'Enter ZeroBars PIN',
    this.subtitle = 'Confirm your payment with your 6-digit PIN.',
  });

  /// Shows the PIN screen and returns whether verification succeeded.
  static Future<bool> confirm(BuildContext context) async {
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const PaymentPinScreen(),
      ),
    );
    return result == true;
  }

  @override
  State<PaymentPinScreen> createState() => _PaymentPinScreenState();
}

class _PaymentPinScreenState extends State<PaymentPinScreen> with PinLockoutMixin<PaymentPinScreen> {
  String _input = '';
  String? _error;
  bool _bioAvailable = false;
  bool _checking = false;

  /// Set once the screen has popped with a result. Stops a late biometric
  /// result and a PIN result from both popping (the second pop would close
  /// the screen underneath this one).
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkBiometrics());
    WidgetsBinding.instance.addPostFrameCallback((_) => loadPinLockout());
  }

  void _finish(bool ok) {
    if (_finished || !mounted) return;
    _finished = true;
    Navigator.pop(context, ok);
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
    } catch (_) {/* the PIN keypad is always available */}
  }

  Future<void> _tryBiometric() async {
    if (_checking || _finished) return;
    try {
      final ok = await AppLockService.instance.authenticateWithBiometrics();
      if (ok) _finish(true);
    } catch (_) {/* cancelled or failed: stay on the PIN keypad */}
  }

  // ── PIN input ─────────────────────────────────────────────────────────────

  void _onDigit(String d) {
    if (_input.length >= _pinLength || _checking || _finished || isPinLocked) return;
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
    if (_input.isEmpty || _checking) return;
    setState(() {
      _input = '';
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (!mounted || _checking || _finished || isPinLocked || _input.length != _pinLength) return;
    setState(() => _checking = true);

    PinCheck check;
    try {
      check = await AppLockService.instance.verifyPinChecked(_input);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'We couldn’t check your PIN. No payment has been sent. Try again.';
        _input = '';
        _checking = false;
      });
      return;
    }
    if (!mounted) return;

    if (check.ok) {
      _finish(true);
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
            ? wrongPinMessage(check, 'No payment has been sent.')
            : 'We couldn’t check your PIN. No payment has been sent. Try again.';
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
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Transform.translate(
                        offset: const Offset(-ZbSpace.s12, 0),
                        child: Padding(
                          padding: const EdgeInsets.only(top: ZbSpace.s8),
                          child: IconButton(
                            tooltip: 'Cancel',
                            constraints: const BoxConstraints(
                                minWidth: ZbSpace.touch, minHeight: ZbSpace.touch),
                            icon: Icon(Icons.close_rounded,
                                size: 24, color: c.textPrimary),
                            onPressed: () => _finish(false),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: ZbSpace.s16),
                    Semantics(
                      header: true,
                      child: Text(widget.title, style: ZbType.titleL(c.textPrimary)),
                    ),
                    const SizedBox(height: ZbSpace.s12),
                    Text(widget.subtitle, style: ZbType.bodyL(c.textSecondary)),
                    const SizedBox(height: ZbSpace.s32),
                    ZbPinDots(filled: _input.length, length: _pinLength),
                    const SizedBox(height: ZbSpace.s16),
                    ZbPinStatus(
                      error: lockoutMessage ?? _error,
                      busyLabel: _checking ? 'Checking…' : null,
                    ),
                    const Spacer(),
                    ZbPinKeypad(
                      onDigit: _onDigit,
                      onBackspace: _onBackspace,
                      onClear: _onClear,
                      onBio: _bioAvailable ? _tryBiometric : null,
                    ),
                    const SizedBox(height: ZbSpace.s8),
                    Center(
                      child: TextButton(
                        onPressed: _checking
                            ? null
                            : () => showForgotPinFlow(context, popToRoot: true),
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