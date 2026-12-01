import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import 'register_screen.dart';
import 'otp_input_field.dart';

// ══════════════════════════════════════════════════════════════════
//  ZB-DS tokens (light → dark)
// ══════════════════════════════════════════════════════════════════
class _Z {
  final bool d;
  const _Z(this.d);

  Color get canvas => d ? const Color(0xFF0B1117) : const Color(0xFFF5F6F2);
  Color get surface => d ? const Color(0xFF121A22) : Colors.white;
  Color get sunken => d ? const Color(0xFF070B0F) : const Color(0xFFECEEE8);
  Color get primary => d ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);
  Color get secondary => d ? const Color(0xFFB7BFC6) : const Color(0xFF3A4653);
  Color get muted => d ? const Color(0xFF8E979F) : const Color(0xFF646C73);
  Color get hairline => d ? const Color(0xFF26323D) : const Color(0xFFE2E4DE);
  Color get strong => d ? const Color(0xFF3A4653) : const Color(0xFFC9CDC4);
  Color get onPrimary => d ? const Color(0xFF0E151C) : Colors.white;
  Color get failed => d ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get failedBg =>
      d ? const Color(0xFFFF8A7A).withOpacity(0.14) : const Color(0xFFFBE5E2);
}

TextStyle _ts(double size,
    {double? lh,
      FontWeight w = FontWeight.w400,
      required Color c,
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

TextStyle _mono(double size, Color c) => TextStyle(
  fontFamily: 'GeistMono',
  fontFamilyFallback: const ['RobotoMono', 'monospace'],
  fontSize: size,
  fontWeight: FontWeight.w400,
  color: c,
);

const _otpLength = 6;
const _resendSeconds = 30;

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _phoneController = TextEditingController();
  final _phoneFocus = FocusNode();

  final OtpInputController _otp = OtpInputController();
  String _otpValue = '';

  bool _otpSent = false;
  bool _isLoading = false;

  // Inline feedback (P6: what happened · your money · next step)
  String? _phoneError; // field-level
  String? _otpError; // under the code boxes
  String? _banner; // server / network failures

  Timer? _resendTimer;
  int _secondsLeft = 0;

  @override
  void initState() {
    super.initState();
    // Validate on blur; re-validate on input once an error shows.
    _phoneFocus.addListener(() {
      if (!_phoneFocus.hasFocus && _phoneController.text.isNotEmpty) {
        setState(() => _phoneError = _validatePhone());
      }
    });
    _phoneController.addListener(() {
      if (_phoneError != null) setState(() => _phoneError = _validatePhone());
      setState(() {}); // keeps the button's enabled state fresh
    });
  }

  @override
  void dispose() {
    _phoneController.dispose();
    _phoneFocus.dispose();
    _resendTimer?.cancel();
    super.dispose();
  }

  // ── Helpers ─────────────────────────────────────────────────────
  String _normalizePhone(String phone) {
    final trimmed = phone.trim();
    return trimmed.startsWith('+') ? trimmed : '+91$trimmed';
  }

  String? _validatePhone() {
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return 'Enter your mobile number.';
    if (digits.length < 10) {
      return 'Enter a 10-digit mobile number. You have ${digits.length}.';
    }
    return null;
  }

  String _masked(String p) => p.length == 10
      ? '${p.substring(0, 2)}••• ••${p.substring(7)}'
      : p;

  String _clock(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  String _sentence(String s) {
    final t = s.trim();
    return t.endsWith('.') ? t : '$t.';
  }

  void _startResendTimer() {
    _resendTimer?.cancel();
    setState(() => _secondsLeft = _resendSeconds);
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_secondsLeft <= 1) {
        timer.cancel();
        if (mounted) setState(() => _secondsLeft = 0);
      } else if (mounted) {
        setState(() => _secondsLeft -= 1);
      }
    });
  }

  void _toast(String message) {
    final z = _Z(context.read<ThemeProvider>().isDark);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: z.d ? const Color(0xFF1A242E) : const Color(0xFF0E151C),
        elevation: 0,
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Text(message,
            style: _ts(15, lh: 22, c: const Color(0xFFEEF1EC))),
      ));
  }

  // ── Actions ─────────────────────────────────────────────────────
  Future<void> _handleSendOtp() async {
    if (_isLoading) return; // duplicate-submit guard

    final err = _validatePhone();
    if (err != null) {
      setState(() => _phoneError = err);
      return;
    }

    setState(() {
      _isLoading = true;
      _banner = null;
    });

    final auth = context.read<AuthProvider>();
    final result =
    await auth.sendOtp(_normalizePhone(_phoneController.text.trim()));

    if (!mounted) return;
    setState(() => _isLoading = false);

    if (result["success"] == true) {
      _otp.clear();
      setState(() {
        _otpSent = true;
        _otpValue = '';
        _otpError = null;
      });
      _startResendTimer();

      final devOtp = result["devOtp"];
      if (devOtp != null) _toast("Dev mode · your code is $devOtp");
    } else {
      final reason = result["message"] ?? "Something went wrong";
      setState(() => _banner =
      "We couldn’t send your code. ${_sentence(reason)} Your number is still here.");
    }
  }

  Future<void> _handleVerifyOtp({String? otpOverride}) async {
    if (_isLoading) return; // field auto-submits on fill and the button both call this

    final phone = _phoneController.text.trim();
    final otp = otpOverride ?? _otpValue;
    if (phone.isEmpty || otp.length < _otpLength) {
      setState(() => _otpError =
      'Enter all $_otpLength digits. You have ${otp.length}.');
      return;
    }

    setState(() {
      _isLoading = true;
      _banner = null;
      _otpError = null;
    });

    final auth = context.read<AuthProvider>();
    final result = await auth.loginWithOtp(
      _normalizePhone(phone),
      otp,
      // Correct code: mark the boxes before the provider commits the
      // session (committing flips the auth gate and disposes this screen).
      beforeCommit: () async => _otp.showSuccess(),
    );

    if (!mounted) return;
    setState(() => _isLoading = false);

    if (result["success"] != true) {
      await _otp.shakeError();
      if (!mounted) return;
      final reason = result["message"] ?? "That code isn’t right";
      setState(() {
        _otpValue = '';
        _otpError = _sentence(reason);
        _banner =
        "We couldn’t log you in. You haven’t been charged or changed anything. Try the code again or request a new one.";
      });
      return;
    }

    // Success: session already committed; pop back to AppRoot's route.
    if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _handleChangeNumber() {
    _resendTimer?.cancel();
    setState(() {
      _otpSent = false;
      _secondsLeft = 0;
      _otpValue = '';
      _otpError = null;
      _banner = null;
    });
    _otp.clear();
  }

  // ── Build ───────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isDark = context.watch<ThemeProvider>().isDark;
    final z = _Z(isDark);
    final reduce = MediaQuery.of(context).disableAnimations;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: z.canvas,
        body: SafeArea(
          child: AnimatedSwitcher(
            duration: Duration(milliseconds: reduce ? 120 : 200),
            child: _otpSent ? _otpStep(z) : _phoneStep(z),
          ),
        ),
      ),
    );
  }

  Widget _backButton(_Z z, VoidCallback? onTap) => Align(
    alignment: Alignment.centerLeft,
    child: Semantics(
      button: true,
      label: 'Back',
      child: InkResponse(
        radius: 28,
        onTap: onTap,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(Icons.arrow_back_ios_new_rounded,
              size: 20, color: z.primary),
        ),
      ),
    ),
  );

  // ── STEP 1: Mobile number ───────────────────────────────────────
  Widget _phoneStep(_Z z) {
    final hasError = _phoneError != null;
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');
    final canNavBack = Navigator.of(context).canPop();

    return CustomScrollView(
      key: const ValueKey('phone-step'),
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (canNavBack)
                  _backButton(z, () => Navigator.of(context).maybePop())
                else
                  const SizedBox(height: 48),
                const SizedBox(height: 8),
                Text('Welcome back',
                    style: _ts(28,
                        lh: 32, w: FontWeight.w600, c: z.primary, ls: -0.02)),
                const SizedBox(height: 8),
                Text('Log in with your mobile number. We’ll text you a code.',
                    style: _ts(17, lh: 24, c: z.secondary)),
                const SizedBox(height: 24),

                // Label always visible
                Text('Mobile number',
                    style: _ts(13, lh: 16, w: FontWeight.w500, c: z.secondary)),
                const SizedBox(height: 6),
                Container(
                  height: 56,
                  decoration: BoxDecoration(
                    color: z.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: hasError ? z.failed : z.hairline,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Row(
                    children: [
                      Container(
                        width: 64,
                        alignment: Alignment.center,
                        color: z.sunken,
                        child: Text('+91',
                            style: _ts(17, w: FontWeight.w500, c: z.secondary)),
                      ),
                      Container(width: 1, color: z.hairline),
                      Expanded(
                        child: TextField(
                          controller: _phoneController,
                          focusNode: _phoneFocus,
                          keyboardType: TextInputType.phone, // phone-pad
                          autocorrect: false,
                          enabled: !_isLoading,
                          cursorColor: z.primary,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(10),
                          ],
                          style: _ts(17, c: z.primary),
                          decoration: InputDecoration(
                            hintText: '98250 41210',
                            hintStyle: _ts(17, c: z.muted),
                            border: InputBorder.none,
                            contentPadding:
                            const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          onSubmitted: (_) => _handleSendOtp(),
                        ),
                      ),
                    ],
                  ),
                ),
                if (hasError) _fieldError(z, _phoneError!),

                const SizedBox(height: 16),
                Text.rich(
                  TextSpan(
                    style: _ts(13, lh: 18, c: z.muted),
                    children: [
                      const TextSpan(text: 'By continuing you agree to the '),
                      TextSpan(
                          text: 'Terms',
                          style: _ts(13,
                              lh: 18, w: FontWeight.w600, c: z.primary)
                              .copyWith(decoration: TextDecoration.underline)),
                      const TextSpan(text: ' and '),
                      TextSpan(
                          text: 'Privacy Policy',
                          style: _ts(13,
                              lh: 18, w: FontWeight.w600, c: z.primary)
                              .copyWith(decoration: TextDecoration.underline)),
                      const TextSpan(text: '.'),
                    ],
                  ),
                ),

                const Spacer(),
                if (_banner != null) ...[
                  _ErrorBanner(z: z, text: _banner!),
                  const SizedBox(height: 8),
                ],
                _PrimaryButton(
                  z: z,
                  label: 'Get code',
                  loadingLabel: 'Sending code',
                  loading: _isLoading,
                  enabled: digits.isNotEmpty,
                  onTap: _handleSendOtp,
                ),
                const SizedBox(height: 4),
                _LinkButton(
                  z: z,
                  label: 'New here? Create account',
                  onTap: _isLoading
                      ? null
                      : () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const RegisterScreen()),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ── STEP 2: Enter the code ──────────────────────────────────────
  Widget _otpStep(_Z z) {
    final phone = _phoneController.text.trim();
    final complete = _otpValue.length == _otpLength;

    return CustomScrollView(
      key: const ValueKey('otp-step'),
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _backButton(z, _isLoading ? null : _handleChangeNumber),
                const SizedBox(height: 8),
                Text('Enter the code',
                    style: _ts(28,
                        lh: 32, w: FontWeight.w600, c: z.primary, ls: -0.02)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Flexible(
                      child: Text('Sent to +91 ${_masked(phone)}',
                          style: _ts(17, lh: 24, c: z.secondary)),
                    ),
                    const SizedBox(width: 4),
                    _LinkButton(
                      z: z,
                      label: 'Change',
                      onTap: _isLoading ? null : _handleChangeNumber,
                      compact: true,
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // NOTE: styling of the boxes comes from OtpInputField
                // (otp_input_field.dart). See notes below.
                OtpInputField(
                  length: _otpLength,
                  controller: _otp,
                  enabled: !_isLoading,
                  accent: z.primary,
                  onCompleted: (otp) {
                    setState(() {
                      _otpValue = otp;
                      _otpError = null;
                    });
                    _handleVerifyOtp(otpOverride: otp);
                  },
                ),
                if (_otpError != null) _fieldError(z, _otpError!),

                const SizedBox(height: 16),
                if (_secondsLeft > 0)
                  Text('Resend in ${_clock(_secondsLeft)}',
                      style: _ts(15, lh: 22, c: z.muted))
                else
                  _LinkButton(
                    z: z,
                    label: 'Resend code',
                    onTap: _isLoading ? null : _handleSendOtp,
                    compact: true,
                  ),

                const Spacer(),
                if (_banner != null) ...[
                  _ErrorBanner(z: z, text: _banner!),
                  const SizedBox(height: 8),
                ],
                _PrimaryButton(
                  z: z,
                  label: 'Log in',
                  loadingLabel: 'Checking',
                  loading: _isLoading,
                  enabled: complete,
                  onTap: () => _handleVerifyOtp(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ✕ glyph + words — status never relies on colour alone.
  Widget _fieldError(_Z z, String text) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(Icons.close_rounded, size: 16, color: z.failed),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: _ts(15, lh: 22, c: z.failed)),
        ),
      ],
    ),
  );
}

// ══════════════════════════════════════════════════════════════════
//  Components
// ══════════════════════════════════════════════════════════════════
class _ErrorBanner extends StatelessWidget {
  final _Z z;
  final String text;
  const _ErrorBanner({required this.z, required this.text});

  @override
  Widget build(BuildContext context) {
    // Bold lead sentence, plain remainder (matches pages 13 & 15).
    final i = text.indexOf('. ');
    final lead = i == -1 ? text : text.substring(0, i + 1);
    final rest = i == -1 ? '' : text.substring(i + 1);

    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: z.failedBg, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(Icons.error_rounded, size: 20, color: z.failed),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text.rich(TextSpan(children: [
                TextSpan(
                    text: lead,
                    style: _ts(15, lh: 22, w: FontWeight.w600, c: z.failed)),
                TextSpan(text: rest, style: _ts(15, lh: 22, c: z.secondary)),
              ])),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final _Z z;
  final String label;
  final String loadingLabel;
  final bool loading;
  final bool enabled;
  final VoidCallback onTap;
  const _PrimaryButton({
    required this.z,
    required this.label,
    required this.loadingLabel,
    required this.onTap,
    this.loading = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final active = enabled && !loading;
    // Loading keeps its width, swaps to a verb in progress and blocks taps.
    final bg = (active || loading) ? z.primary : z.sunken;
    final fg = (active || loading) ? z.onPrimary : z.muted;

    return Semantics(
      button: true,
      enabled: active,
      label: loading ? loadingLabel : label,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: active ? onTap : null,
          child: SizedBox(
            height: 52,
            width: double.infinity,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (loading) ...[
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: fg,
                        backgroundColor: fg.withOpacity(0.25)),
                  ),
                  const SizedBox(width: 10),
                ],
                Text(loading ? loadingLabel : label,
                    style: _ts(17, w: FontWeight.w600, c: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tertiary: underlined, ink, 48px touch target.
class _LinkButton extends StatelessWidget {
  final _Z z;
  final String label;
  final VoidCallback? onTap;
  final bool compact;
  const _LinkButton(
      {required this.z,
        required this.label,
        required this.onTap,
        this.compact = false});

  @override
  Widget build(BuildContext context) {
    final text = Container(
      padding: const EdgeInsets.only(bottom: 1),
      decoration: BoxDecoration(
          border: Border(
              bottom: BorderSide(
                  color: onTap == null ? z.hairline : z.strong))),
      child: Text(label,
          style: _ts(15,
              w: FontWeight.w600,
              c: onTap == null ? z.muted : z.primary)),
    );

    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          alignment: compact ? Alignment.centerLeft : Alignment.center,
          padding: compact
              ? const EdgeInsets.symmetric(horizontal: 4)
              : EdgeInsets.zero,
          width: compact ? null : double.infinity,
          child: text,
        ),
      ),
    );
  }
}