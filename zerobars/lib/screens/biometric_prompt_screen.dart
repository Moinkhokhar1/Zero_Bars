import 'package:flutter/material.dart';
import '../services/app_lock_service.dart';
import '../theme/zb_tokens.dart';

/// Shown after PIN is set. Asks the user if they want to enable biometrics.
/// Calls [onDone] either way: the biometric choice is optional.
class BiometricPromptScreen extends StatefulWidget {
  final VoidCallback onDone;
  const BiometricPromptScreen({super.key, required this.onDone});

  @override
  State<BiometricPromptScreen> createState() => _BiometricPromptScreenState();
}

class _BiometricPromptScreenState extends State<BiometricPromptScreen> {
  /// null = still checking the device, so we never flash the wrong copy.
  bool? _canUseBio;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _checkBio();
  }

  Future<void> _checkBio() async {
    bool ok;
    try {
      ok = await AppLockService.instance.canUseBiometrics();
    } catch (_) {
      ok = false;
    }
    if (mounted) setState(() => _canUseBio = ok);
  }

  Future<void> _enableBio() async {
    if (_loading) return; // duplicate-submit guard
    setState(() {
      _loading = true;
      _failed = false;
    });

    var ok = false;
    try {
      // Prompt once so the user confirms it works before we turn it on.
      ok = await AppLockService.instance.authenticateWithBiometrics();
      if (ok) await AppLockService.instance.setBiometricEnabled(true);
    } catch (_) {
      ok = false;
    }

    if (!mounted) return;
    if (ok) {
      widget.onDone();
    } else {
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<void> _skip() async {
    if (_loading) return;
    try {
      await AppLockService.instance.setBiometricEnabled(false);
    } catch (_) {/* PIN still protects the app; carry on */}
    if (mounted) widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final can = _canUseBio;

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
                    if (can != null) ...[
                      Semantics(
                        header: true,
                        child: Text(
                          can
                              ? 'Unlock with biometrics'
                              : 'Biometrics aren’t available',
                          style: ZbType.titleL(c.textPrimary),
                        ),
                      ),
                      const SizedBox(height: ZbSpace.s12),
                      Text(
                        can
                            ? 'Use Face ID or your fingerprint to open ZeroBars '
                            'instead of typing your PIN each time. '
                            'Your PIN still works as a backup.'
                            : 'This device doesn’t support Face ID or fingerprint, '
                            'or none is set up in your phone’s settings. '
                            'You’ll unlock ZeroBars with your PIN.',
                        style: ZbType.bodyL(c.textSecondary),
                      ),
                    ],
                    const Spacer(),
                    if (can != null) ...[
                      if (_failed) ...[
                        const _FailNotice(),
                        const SizedBox(height: ZbSpace.s12),
                      ],
                      if (can) ...[
                        _PrimaryButton(
                          label: 'Turn on biometrics',
                          loadingLabel: 'Checking',
                          loading: _loading,
                          onPressed: _enableBio,
                        ),
                        const SizedBox(height: ZbSpace.s8),
                        _TertiaryButton(
                          label: 'Skip for now',
                          onPressed: _loading ? null : _skip,
                        ),
                      ] else
                        _PrimaryButton(
                          label: 'Continue with PIN',
                          loadingLabel: 'Continuing',
                          loading: false,
                          onPressed: _skip,
                        ),
                    ],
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

// ── Error: what happened / is anything affected / what to do ───────────────

class _FailNotice extends StatelessWidget {
  const _FailNotice();

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(ZbSpace.s16),
        decoration: BoxDecoration(
          color: c.tint(c.failed),
          borderRadius: BorderRadius.circular(ZbRadius.md),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_rounded, size: 20, color: c.failed),
            const SizedBox(width: ZbSpace.s12),
            Expanded(
              child: Text.rich(
                TextSpan(
                  style: ZbType.bodyM(c.textSecondary),
                  children: [
                    TextSpan(
                      text: 'We couldn’t confirm it was you.',
                      style: ZbType.bodyM(c.failed)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    const TextSpan(
                      text: ' Biometrics are still off and your PIN works as '
                          'before. Try again, or skip for now.',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Buttons (ZB-DS 04): 52 lg, radius 12, loading keeps width ──────────────

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.loadingLabel,
    required this.loading,
    required this.onPressed,
  });
  final String label;
  final String loadingLabel;
  final bool loading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final fg = c.surface; // white on ink (light), ink on off-white (dark)
    return SizedBox(
      height: 52,
      child: FilledButton(
        // Blocks repeat taps until the engine responds.
        onPressed: loading ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: c.actionPrimary,
          foregroundColor: fg,
          disabledBackgroundColor: c.actionPrimary,
          disabledForegroundColor: fg,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ZbRadius.md)),
          textStyle: ZbType.titleS(fg),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading) ...[
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: fg),
              ),
              const SizedBox(width: ZbSpace.s8),
            ],
            Text(loading ? loadingLabel : label),
          ],
        ),
      ),
    );
  }
}

class _TertiaryButton extends StatelessWidget {
  const _TertiaryButton({required this.label, required this.onPressed});
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return SizedBox(
      height: 52,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: c.textPrimary,
          disabledForegroundColor: c.textMuted,
          overlayColor: c.sunken,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ZbRadius.md)),
          textStyle: ZbType.titleS(c.textPrimary),
        ),
        child: Text(label),
      ),
    );
  }
}