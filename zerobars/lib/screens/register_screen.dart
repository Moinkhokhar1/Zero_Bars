import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../sms_payment/sms_key_sync_service.dart';
import 'login_screen.dart';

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
  Color get focus => d ? const Color(0xFFC6F36B) : const Color(0xFF2152B8);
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

final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _password = TextEditingController();

  final _nameF = FocusNode();
  final _emailF = FocusNode();
  final _phoneF = FocusNode();
  final _passwordF = FocusNode();

  bool _showPassword = false;
  bool _isLoading = false;

  // Per-field errors + a banner for server failures (P6)
  final Map<String, String?> _errors = {};
  String? _banner;

  @override
  void initState() {
    super.initState();
    // Validate on blur; re-validate on input once an error shows.
    void wire(String key, TextEditingController c, FocusNode f) {
      f.addListener(() {
        if (!f.hasFocus && c.text.isNotEmpty) {
          setState(() => _errors[key] = _validate(key));
        } else {
          setState(() {});
        }
      });
      c.addListener(() {
        setState(() {
          if (_errors[key] != null) _errors[key] = _validate(key);
        });
      });
    }

    wire('name', _name, _nameF);
    wire('email', _email, _emailF);
    wire('phone', _phone, _phoneF);
    wire('password', _password, _passwordF);
  }

  @override
  void dispose() {
    for (final c in [_name, _email, _phone, _password]) {
      c.dispose();
    }
    for (final f in [_nameF, _emailF, _phoneF, _passwordF]) {
      f.dispose();
    }
    super.dispose();
  }

  // ── Validation: say what to change, not what's wrong with the user ──
  String? _validate(String key) {
    switch (key) {
      case 'name':
        return _name.text.trim().isEmpty ? 'Enter your full name.' : null;
      case 'email':
        final v = _email.text.trim();
        if (v.isEmpty) return 'Enter your email.';
        return _emailRe.hasMatch(v) ? null : 'Enter an email like name@example.com';
      case 'phone':
        final digits = _phone.text.replaceAll(RegExp(r'\D'), '');
        if (digits.isEmpty) return 'Enter your mobile number.';
        return digits.length < 10
            ? 'Enter a 10-digit mobile number. You have ${digits.length}.'
            : null;
      case 'password':
        final n = _password.text.length;
        if (n == 0) return 'Enter a password.';
        return n < 8 ? 'Use at least 8 characters. You have $n.' : null;
    }
    return null;
  }

  bool get _allFilled =>
      _name.text.trim().isNotEmpty &&
          _email.text.trim().isNotEmpty &&
          _phone.text.isNotEmpty &&
          _password.text.isNotEmpty;

  String _sentence(String s) {
    final t = s.trim();
    return t.endsWith('.') ? t : '$t.';
  }

  // ── Submit ──────────────────────────────────────────────────────
  Future<void> _handleRegister() async {
    if (_isLoading) return; // duplicate-submit guard

    final next = {
      for (final k in ['name', 'email', 'phone', 'password']) k: _validate(k)
    };
    setState(() {
      _errors
        ..clear()
        ..addAll(next);
      _banner = null;
    });
    if (next.values.any((e) => e != null)) return;

    setState(() => _isLoading = true);

    try {
      final auth = context.read<AuthProvider>();
      final phone = _phone.text.trim();
      final normalized = phone.startsWith('+') ? phone : '+91$phone';

      final result = await auth.register(
        _name.text.trim(),
        _email.text.trim(),
        _password.text,
        normalized,
      );

      if (!mounted) return;

      if (result["success"] != true) {
        final reason = result["message"] ?? "Something went wrong";
        setState(() => _banner =
        "We couldn’t create your account. ${_sentence(reason)} Your details are still here.");
        return;
      }

      await SmsKeySyncService.syncIfNeeded();
      if (!mounted) return;

      // AppRoot now shows the PIN setup flow first (new account, no PIN
      // yet), then HomeScreen once that's done.
      Navigator.of(context).popUntil((route) => route.isFirst);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ── Build ───────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final isDark = context.watch<ThemeProvider>().isDark;
    final z = _Z(isDark);
    final pwLen = _password.text.length;
    final canSubmit = _allFilled && !_isLoading;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: z.canvas,
        body: SafeArea(
          child: Column(
            children: [
              // Header: back + title
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 20, 0),
                child: Row(
                  children: [
                    Semantics(
                      button: true,
                      label: 'Back',
                      child: InkResponse(
                        radius: 28,
                        onTap: _isLoading
                            ? null
                            : () => Navigator.of(context).maybePop(),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Icon(Icons.arrow_back_ios_new_rounded,
                              size: 20, color: z.primary),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text('Create account',
                        style: _ts(20,
                            lh: 26,
                            w: FontWeight.w600,
                            c: z.primary,
                            ls: -0.01)),
                  ],
                ),
              ),

              Expanded(
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                  ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('It takes a minute.',
                          style: _ts(17, lh: 24, c: z.secondary)),
                      const SizedBox(height: 20),

                      _ZField(
                        z: z,
                        label: 'Full name',
                        controller: _name,
                        focusNode: _nameF,
                        error: _errors['name'],
                        enabled: !_isLoading,
                        keyboardType: TextInputType.name,
                        textCapitalization: TextCapitalization.words,
                        action: TextInputAction.next,
                        onSubmitted: (_) => _emailF.requestFocus(),
                      ),
                      const SizedBox(height: 16),

                      _ZField(
                        z: z,
                        label: 'Email',
                        controller: _email,
                        focusNode: _emailF,
                        error: _errors['email'],
                        enabled: !_isLoading,
                        keyboardType: TextInputType.emailAddress,
                        action: TextInputAction.next,
                        onSubmitted: (_) => _phoneF.requestFocus(),
                      ),
                      const SizedBox(height: 16),

                      _ZField(
                        z: z,
                        label: 'Phone number',
                        controller: _phone,
                        focusNode: _phoneF,
                        error: _errors['phone'],
                        enabled: !_isLoading,
                        keyboardType: TextInputType.phone, // phone-pad
                        prefix: '+91',
                        formatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(10),
                        ],
                        action: TextInputAction.next,
                        onSubmitted: (_) => _passwordF.requestFocus(),
                      ),
                      const SizedBox(height: 16),

                      _ZField(
                        z: z,
                        label: 'Password',
                        controller: _password,
                        focusNode: _passwordF,
                        error: _errors['password'],
                        enabled: !_isLoading,
                        obscure: !_showPassword,
                        action: TextInputAction.done,
                        onSubmitted: (_) => _handleRegister(),
                        suffix: Semantics(
                          button: true,
                          label: _showPassword ? 'Hide password' : 'Show password',
                          child: InkResponse(
                            radius: 24,
                            onTap: () =>
                                setState(() => _showPassword = !_showPassword),
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: Icon(
                                  _showPassword
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                  size: 20,
                                  color: z.secondary),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      // Rule checklist (only the rule your form enforces)
                      Row(
                        children: [
                          Icon(
                              pwLen >= 8
                                  ? Icons.check_rounded
                                  : Icons.circle_outlined,
                              size: 16,
                              color: pwLen >= 8 ? z.primary : z.muted),
                          const SizedBox(width: 8),
                          Text('At least 8 characters',
                              style: _ts(15,
                                  lh: 22, c: pwLen >= 8 ? z.primary : z.muted)),
                        ],
                      ),

                      const SizedBox(height: 20),
                      Text.rich(
                        TextSpan(
                          style: _ts(13, lh: 18, c: z.muted),
                          children: [
                            const TextSpan(
                                text: 'By continuing you agree to the '),
                            TextSpan(
                                text: 'Terms',
                                style: _ts(13,
                                    lh: 18, w: FontWeight.w600, c: z.primary)
                                    .copyWith(
                                    decoration: TextDecoration.underline)),
                            const TextSpan(text: ' and '),
                            TextSpan(
                                text: 'Privacy Policy',
                                style: _ts(13,
                                    lh: 18, w: FontWeight.w600, c: z.primary)
                                    .copyWith(
                                    decoration: TextDecoration.underline)),
                            const TextSpan(text: '.'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Footer: banner + button + login link
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Column(
                  children: [
                    if (_banner != null) ...[
                      _ErrorBanner(z: z, text: _banner!),
                      const SizedBox(height: 8),
                    ],
                    _PrimaryButton(
                      z: z,
                      label: 'Create account',
                      loadingLabel: 'Creating account',
                      loading: _isLoading,
                      enabled: canSubmit || _isLoading,
                      onTap: _handleRegister,
                    ),
                    const SizedBox(height: 4),
                    _LinkButton(
                      z: z,
                      label: 'Already have an account? Log in',
                      onTap: _isLoading
                          ? null
                          : () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const LoginScreen()),
                      ),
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

// ══════════════════════════════════════════════════════════════════
//  Text field · 56 · label always visible · glyph + words on error
// ══════════════════════════════════════════════════════════════════
class _ZField extends StatelessWidget {
  final _Z z;
  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String? error;
  final bool enabled;
  final bool obscure;
  final String? prefix;
  final Widget? suffix;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final TextInputAction? action;
  final List<TextInputFormatter>? formatters;
  final ValueChanged<String>? onSubmitted;

  const _ZField({
    required this.z,
    required this.label,
    required this.controller,
    required this.focusNode,
    this.error,
    this.enabled = true,
    this.obscure = false,
    this.prefix,
    this.suffix,
    this.keyboardType,
    this.textCapitalization = TextCapitalization.none,
    this.action,
    this.formatters,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    final hasError = error != null;
    final focused = focusNode.hasFocus;
    final borderColor = hasError
        ? z.failed
        : (focused ? z.primary : z.hairline);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: _ts(13, lh: 16, w: FontWeight.w500, c: z.secondary)),
        const SizedBox(height: 6),
        Container(
          // soft ring when focused
          padding: EdgeInsets.all(focused && !hasError ? 3 : 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            color: focused && !hasError
                ? z.primary.withOpacity(0.08)
                : Colors.transparent,
          ),
          child: Container(
            height: 56,
            decoration: BoxDecoration(
              color: z.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: borderColor, width: focused || hasError ? 1.5 : 1),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: [
                if (prefix != null) ...[
                  Container(
                    width: 64,
                    alignment: Alignment.center,
                    color: z.sunken,
                    child: Text(prefix!,
                        style: _ts(17, w: FontWeight.w500, c: z.secondary)),
                  ),
                  Container(width: 1, color: z.hairline),
                ],
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    enabled: enabled,
                    obscureText: obscure,
                    keyboardType: keyboardType,
                    textCapitalization: textCapitalization,
                    textInputAction: action,
                    inputFormatters: formatters,
                    autocorrect: false,
                    enableSuggestions: !obscure,
                    cursorColor: z.primary,
                    style: _ts(17, c: z.primary),
                    onSubmitted: onSubmitted,
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(horizontal: 16),
                    ),
                  ),
                ),
                if (suffix != null) suffix!,
              ],
            ),
          ),
        ),
        if (hasError)
          Padding(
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
                    child: Text(error!, style: _ts(15, lh: 22, c: z.failed))),
              ],
            ),
          ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Shared components
// ══════════════════════════════════════════════════════════════════
class _ErrorBanner extends StatelessWidget {
  final _Z z;
  final String text;
  const _ErrorBanner({required this.z, required this.text});

  @override
  Widget build(BuildContext context) {
    // Bold lead sentence, plain remainder (page 13).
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
    final on = active || loading;
    final bg = on ? z.primary : z.sunken;
    final fg = on ? z.onPrimary : z.muted;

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
  const _LinkButton({required this.z, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          width: double.infinity,
          alignment: Alignment.center,
          child: Container(
            padding: const EdgeInsets.only(bottom: 1),
            decoration: BoxDecoration(
                border: Border(
                    bottom: BorderSide(
                        color: onTap == null ? z.hairline : z.strong))),
            child: Text(label,
                style: _ts(15,
                    w: FontWeight.w600,
                    c: onTap == null ? z.muted : z.primary)),
          ),
        ),
      ),
    );
  }
}