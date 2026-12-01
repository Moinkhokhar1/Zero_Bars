import 'package:flutter/material.dart';
import '../services/app_lock_service.dart';
import '../theme/zb_tokens.dart';
import '../widgets/forgot_pin_flow.dart';

const _pinLength = 6;

class LockScreen extends StatefulWidget {
  final VoidCallback onUnlocked;
  const LockScreen({super.key, required this.onUnlocked});

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String _input = '';
  String? _error;
  bool _bioAvailable = false;
  bool _checking = false; // true while verifyPin is in flight

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkBiometrics());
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
    if (_input.length >= _pinLength || _checking) return;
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
    if (!mounted || _checking || _input.length != _pinLength) return;
    setState(() => _checking = true);

    bool ok;
    try {
      ok = await AppLockService.instance.verifyPin(_input);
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

    if (ok) {
      widget.onUnlocked();
    } else {
      setState(() {
        _error = 'That PIN isn’t right. Your money isn’t affected. Try again.';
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
                    _Dots(filled: _input.length),
                    const SizedBox(height: ZbSpace.s16),
                    _StatusLine(error: _error, checking: _checking),
                    const Spacer(),
                    _Keypad(
                      bioAvailable: _bioAvailable,
                      onDigit: _onDigit,
                      onBackspace: _onBackspace,
                      onClear: _onClear,
                      onBio: _tryBiometric,
                    ),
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

// ── PIN dots ─────────────────────────────────────────────────────────────────
// Flat fill when entered, 1.5 hairline-strong outline when empty. 120ms.

class _Dots extends StatelessWidget {
  const _Dots({required this.filled});
  final int filled;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final dur = MediaQuery.of(context).disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 120);

    return Semantics(
      liveRegion: true,
      label: '$filled of $_pinLength digits entered',
      excludeSemantics: true,
      child: Row(
        children: List.generate(_pinLength, (i) {
          final on = i < filled;
          return Padding(
            padding: EdgeInsets.only(right: i == _pinLength - 1 ? 0 : ZbSpace.s16),
            child: AnimatedContainer(
              duration: dur,
              curve: const Cubic(.4, 0, 1, 1),
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? c.textPrimary : Colors.transparent,
                border: Border.all(color: on ? c.textPrimary : c.strong, width: 1.5),
              ),
            ),
          );
        }),
      ),
    );
  }
}

// ── Status: error (inline, red glyph + words) or checking ────────────────────

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.error, required this.checking});
  final String? error;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final Widget child;
    if (checking) {
      child = Row(
        key: const ValueKey('checking'),
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: c.textMuted),
          ),
          const SizedBox(width: ZbSpace.s8),
          Text('Checking…', style: ZbType.bodyM(c.textMuted)),
        ],
      );
    } else if (error != null) {
      child = Row(
        key: const ValueKey('error'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(Icons.close_rounded, size: 16, color: c.failed),
          ),
          const SizedBox(width: ZbSpace.s8),
          Expanded(child: Text(error!, style: ZbType.bodyM(c.failed))),
        ],
      );
    } else {
      child = const SizedBox.shrink(key: ValueKey('none'));
    }

    // Reserve two lines so the keypad never jumps when a message appears.
    return Semantics(
      liveRegion: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Align(
          alignment: Alignment.topLeft,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 120),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ── Keypad (ZB-DS 05 keys: no borders, radius sm, pressed = bg.sunken) ──────

class _Keypad extends StatelessWidget {
  const _Keypad({
    required this.bioAvailable,
    required this.onDigit,
    required this.onBackspace,
    required this.onClear,
    required this.onBio,
  });
  final bool bioAvailable;
  final void Function(String) onDigit;
  final VoidCallback onBackspace;
  final VoidCallback onClear;
  final VoidCallback onBio;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    Widget row(List<Widget> keys) => Padding(
          padding: const EdgeInsets.only(bottom: ZbSpace.s8),
          child: Row(children: keys.map((k) => Expanded(child: k)).toList()),
        );
    Widget digit(String d) => _Key(
          label: d,
          semanticLabel: d,
          onTap: () => onDigit(d),
          child: Text(d, style: _digitStyle(c)),
        );

    return Column(
      children: [
        row([digit('1'), digit('2'), digit('3')]),
        row([digit('4'), digit('5'), digit('6')]),
        row([digit('7'), digit('8'), digit('9')]),
        row([
          bioAvailable
              ? _Key(
                  label: 'bio',
                  semanticLabel: 'Unlock with biometrics',
                  onTap: onBio,
                  child: Icon(Icons.fingerprint, size: 28, color: c.textPrimary),
                )
              : const SizedBox(height: 64),
          digit('0'),
          _Key(
            label: 'delete',
            semanticLabel: 'Delete',
            onTap: onBackspace,
            onLongPress: onClear,
            child: Icon(Icons.backspace_outlined, size: 24, color: c.textPrimary),
          ),
        ]),
      ],
    );
  }

  TextStyle _digitStyle(ZbColors c) =>
      ZbType.titleL(c.textPrimary).copyWith(fontSize: 28, height: 1, fontWeight: FontWeight.w500, letterSpacing: 0);
}

class _Key extends StatefulWidget {
  const _Key({
    required this.label,
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.onLongPress,
  });
  final String label;
  final String semanticLabel;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final reduce = MediaQuery.of(context).disableAnimations;

    return Semantics(
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        // Press: scale .98, 120ms.
        scale: _pressed && !reduce ? 0.98 : 1,
        duration: const Duration(milliseconds: 120),
        curve: const Cubic(.4, 0, 1, 1),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            onHighlightChanged: (v) => setState(() => _pressed = v),
            borderRadius: BorderRadius.circular(ZbRadius.sm),
            splashFactory: NoSplash.splashFactory,
            highlightColor: c.sunken,
            child: SizedBox(
              height: 64,
              child: Center(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}