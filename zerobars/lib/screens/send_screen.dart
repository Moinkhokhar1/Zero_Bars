import 'dart:async';
import 'dart:ui' as ui;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:zerobars/screens/payment_sheet_screen.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../services/api_service.dart';
import '../services/contact_cache_service.dart';
import 'scanner_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars tokens (ZB-DS v1.0). Same set as the other restyled screens.
// ─────────────────────────────────────────────────────────────────────────────
class _Zb {
  const _Zb(this.dark);
  final bool dark;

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
  Color get strong => dark ? const Color(0xFF3A4653) : const Color(0xFFC9CDC4);
  Color get actionPrimary =>
      dark ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);

  /// Continue button fill, and the ink text that sits on it (14.5:1 contrast
  /// in both themes).
  static const volt = Color(0xFFC6F36B);
  static const ink = Color(0xFF0E151C);

  Color get failed => dark ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get failedBg =>
      dark ? const Color(0x29FF8A7A) : const Color(0xFFFBE5E2);
  Color get offline => dark ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      dark ? const Color(0x24A9B9C7) : const Color(0xFFE5EBF0);
}

TextStyle _ts(double size, FontWeight w, Color color,
    {double? h, double ls = 0, bool mono = false}) =>
    TextStyle(
      fontFamily: mono ? 'GeistMono' : 'Geist',
      fontFamilyFallback: const ['Inter', 'Roboto'],
      fontSize: size,
      fontWeight: w,
      color: color,
      height: h != null ? h / size : null,
      letterSpacing: ls,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );

class SendScreen extends StatefulWidget {
  final String? receiverId;
  final String? receiverName;
  final String? scannedReceiverId;
  final String? scannedAmount;

  const SendScreen({
    super.key,
    this.receiverId,
    this.receiverName,
    this.scannedReceiverId,
    this.scannedAmount,
  });

  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen> {
  final TextEditingController _mobileController = TextEditingController();
  final FocusNode _mobileFocus = FocusNode();
  StreamSubscription<List<ConnectivityResult>>? _connSub;

  bool _online = true;
  bool _searching = false;

  // Inline field error, and a banner for everything else (P6).
  String? _fieldError;
  String? _bannerTitle;
  String? _bannerBody;

  @override
  void initState() {
    super.initState();
    if (widget.scannedReceiverId != null) {
      _mobileController.text = widget.scannedReceiverId!;
    }
    _mobileFocus.addListener(() {
      if (mounted) setState(() {});
    });
    Connectivity().checkConnectivity().then((r) {
      if (mounted) {
        setState(() => _online = r.any((x) => x != ConnectivityResult.none));
      }
    });
    _connSub = Connectivity().onConnectivityChanged.listen((r) {
      if (mounted) {
        setState(() => _online = r.any((x) => x != ConnectivityResult.none));
      }
    });
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _mobileController.dispose();
    _mobileFocus.dispose();
    super.dispose();
  }

  void _clearErrors() {
    _fieldError = null;
    _bannerTitle = null;
    _bannerBody = null;
  }

  void _banner(String title, String body) {
    if (!mounted) return;
    setState(() {
      _fieldError = null;
      _bannerTitle = title;
      _bannerBody = body;
    });
  }

  String _resolveUserId(AuthProvider auth) {
    final user = auth.user;
    if (user == null) return '';
    final walletUserId = user.wallet?.extra['user_id'];
    if (walletUserId != null) return walletUserId.toString();
    final userIdExtra = user.extra['user_id'];
    if (userIdExtra != null) return userIdExtra.toString();
    return user.id;
  }

  /// Back: refresh the wallet if we can, but never get stuck offline.
  /// FIX: fetchWallet() throwing (offline) used to stop the pop entirely.
  Future<void> _goBack() async {
    try {
      await context.read<AuthProvider>().fetchWallet();
    } catch (e) {
      debugPrint('FETCH WALLET ON BACK FAILED: $e');
    }
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _openContactProfile({
    required String userId,
    required String userName,
    required String userPhone,
  }) async {
    final paid = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentSheetScreen(
          receiverId: userId,
          receiverName: userName,
          receiverPhone: userPhone,
          // popOnPaymentSuccess: true,
        ),
      ),
    );
    if (paid == true && mounted) Navigator.pop(context, true);
  }

  Future<void> _findUserByMobile() async {
    if (_searching) return;
    FocusScope.of(context).unfocus();

    final input = _mobileController.text.trim();
    final auth = context.read<AuthProvider>();
    final ownerUserId = _resolveUserId(auth);

    if (ownerUserId.isEmpty) {
      _banner('We couldn’t find your session.',
          'No money has moved. Log in again to continue.');
      return;
    }
    if (input.isEmpty) {
      setState(() {
        _clearErrors();
        _fieldError = _online
            ? 'Enter their mobile number.'
            : 'Enter a saved mobile number or a wallet ID.';
      });
      return;
    }

    final connectivity = await Connectivity().checkConnectivity();
    final isOnline = connectivity.any((r) => r != ConnectivityResult.none);

    setState(() {
      _searching = true;
      _clearErrors();
    });

    try {
      if (isOnline) {
        // FIX: encode the input so characters like "/" or "?" can't change
        // which endpoint is called.
        final response = await ApiService.instance
            .get('/auth/users/by-phone/${Uri.encodeComponent(input)}');

        final user = Map<String, dynamic>.from(response.data);
        final userId = user['id']?.toString() ?? '';
        final userName = user['name']?.toString() ?? 'Unknown';
        final userPhone = user['phone']?.toString() ?? input;

        await ContactCacheService.instance.save(
          ownerUserId: ownerUserId,
          userId: userId,
          name: userName,
          phone: userPhone,
        );

        if (!mounted) return;
        await _openContactProfile(
            userId: userId, userName: userName, userPhone: userPhone);
        return;
      }

      // Offline: look up a previously saved contact by phone.
      final cached = await ContactCacheService.instance.findByPhone(
        ownerUserId: ownerUserId,
        phone: input,
      );
      if (cached != null && cached['userId']?.isNotEmpty == true) {
        if (!mounted) return;
        await _openContactProfile(
          userId: cached['userId']!,
          userName:
          cached['name']?.isNotEmpty == true ? cached['name']! : 'Contact',
          userPhone:
          cached['phone']?.isNotEmpty == true ? cached['phone']! : input,
        );
        return;
      }

      // Legacy offline path: input is the receiver's wallet / user ID.
      final digitsOnly = input.replaceAll(RegExp(r'\D'), '');
      final looksLikePhone = digitsOnly.length >= 10 && digitsOnly.length <= 13;
      if (looksLikePhone) {
        _banner('That contact isn’t saved on this phone.',
            'No money has moved. Connect once while online to save them, or enter their wallet ID instead.');
        return;
      }

      if (!mounted) return;
      await _openContactProfile(
        userId: input,
        userName: 'Offline Receiver',
        userPhone: '',
      );
    } on DioException catch (e) {
      debugPrint('FIND USER DioException (${e.type}): $e');
      if (!mounted) return;
      final status = e.response?.statusCode ?? 0;
      if (status == 404) {
        setState(() {
          _clearErrors();
          _fieldError =
          'We couldn’t find anyone with that number. No money has moved. Check the number and try again.';
        });
      } else if (e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout) {
        _banner('We couldn’t reach ZeroBars.',
            'No money has moved. Check your connection and try again, or use a saved contact.');
      } else {
        _banner('Something went wrong.',
            'No money has moved. Try again in a moment.');
      }
    } catch (e) {
      debugPrint('FIND USER ERROR: $e');
      _banner('Something went wrong.',
          'No money has moved. Try again in a moment.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final z = _Zb(context.watch<ThemeProvider>().isDark);

    return Scaffold(
      backgroundColor: z.canvas,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => FocusScope.of(context).unfocus(),
          child: Column(
            children: [
              _header(z),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Who are you paying?',
                        style: _ts(28, FontWeight.w600, z.textPrimary,
                            h: 32, ls: -0.56),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _online
                            ? 'Enter their mobile number. You’ll choose the amount next.'
                            : 'Enter a saved mobile number or their wallet ID. You’ll choose the amount next.',
                        style:
                        _ts(15, FontWeight.w400, z.textSecondary, h: 22),
                      ),
                      const SizedBox(height: 24),
                      _field(z),
                      if (!_online) ...[
                        const SizedBox(height: 16),
                        _offlineBand(z),
                      ],
                      if (_bannerTitle != null) ...[
                        const SizedBox(height: 16),
                        _errorBanner(z),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _button(
                      z,
                      label: _searching ? 'Searching' : 'Continue',
                      primary: true,
                      loading: _searching,
                      onPressed: _searching ? null : _findUserByMobile,
                    ),
                    const SizedBox(height: 8),
                    _button(
                      z,
                      label: 'Scan QR',
                      primary: false,
                      onPressed: _searching
                          ? null
                          : () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const ScannerScreen()),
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

  Widget _header(_Zb z) {
    final off = !_online;
    final pillColor = off ? z.offline : z.textPrimary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 20, 8),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            icon: Icon(Icons.arrow_back_ios_new_rounded,
                size: 18, color: z.textPrimary),
            onPressed: _goBack,
          ),
          Expanded(
            child: Text('Send money',
                style: _ts(20, FontWeight.w600, z.textPrimary,
                    h: 26, ls: -0.2)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: off ? z.offlineBg : z.surface,
              borderRadius: BorderRadius.circular(999),
              border: off ? null : Border.all(color: z.hairline),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(
                  off
                      ? Icons.signal_cellular_0_bar_rounded
                      : Icons.signal_cellular_alt_rounded,
                  size: 16,
                  color: pillColor),
              const SizedBox(width: 6),
              Text(off ? 'Offline' : 'Online',
                  style: _ts(13, FontWeight.w500, pillColor, h: 16)),
            ]),
          ),
        ],
      ),
    );
  }

  // 56px field, label always visible, error says what to change.
  Widget _field(_Zb z) {
    final hasError = _fieldError != null;
    final borderColor = hasError
        ? z.failed
        : (_mobileFocus.hasFocus ? z.textPrimary : z.strong);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_online ? 'Mobile number' : 'Mobile number or wallet ID',
            style: _ts(13, FontWeight.w500, z.textSecondary, h: 16)),
        const SizedBox(height: 6),
        SizedBox(
          height: 56,
          child: TextField(
            controller: _mobileController,
            focusNode: _mobileFocus,
            keyboardType: _online ? TextInputType.phone : TextInputType.text,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _findUserByMobile(),
            onChanged: (_) {
              if (_fieldError != null || _bannerTitle != null) {
                setState(_clearErrors);
              }
            },
            cursorColor: z.textPrimary,
            style: _ts(17, FontWeight.w400, z.textPrimary, h: 24),
            decoration: InputDecoration(
              filled: true,
              fillColor: z.surface,
              contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: borderColor),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: borderColor, width: 1.5),
              ),
            ),
          ),
        ),
        if (hasError) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.close_rounded, size: 16, color: z.failed),
              const SizedBox(width: 6),
              Expanded(
                child: Text(_fieldError!,
                    style: _ts(13, FontWeight.w400, z.failed, h: 18)),
              ),
            ],
          ),
        ],
      ],
    );
  }

  // Offline is a calm mode, not an error.
  Widget _offlineBand(_Zb z) {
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
          Icon(Icons.signal_cellular_0_bar_rounded,
              size: 20, color: z.offline),
          const SizedBox(width: 12),
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(
                  text: 'You’re offline. Payments still work. ',
                  style: _ts(15, FontWeight.w600, z.textPrimary, h: 22)),
              TextSpan(
                  text:
                  'They’re saved on your phone and sent when you reconnect.',
                  style: _ts(15, FontWeight.w400, z.textSecondary, h: 22)),
            ])),
          ),
        ],
      ),
    );
  }

  Widget _errorBanner(_Zb z) {
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: z.failedBg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_rounded, size: 20, color: z.failed),
            const SizedBox(width: 12),
            Expanded(
              child: Text.rich(TextSpan(children: [
                TextSpan(
                    text: '${_bannerTitle ?? ''} ',
                    style: _ts(15, FontWeight.w600, z.failed, h: 22)),
                TextSpan(
                    text: _bannerBody ?? '',
                    style: _ts(15, FontWeight.w400, z.textSecondary, h: 22)),
              ])),
            ),
          ],
        ),
      ),
    );
  }

  // 52 high, radius 12. The primary button is volt (C6F36B) with ink text.
  Widget _button(
      _Zb z, {
        required String label,
        required bool primary,
        VoidCallback? onPressed,
        bool loading = false,
      }) {
    final enabled = onPressed != null;
    final Color? bg =
    primary ? (enabled || loading ? _Zb.volt : z.sunken) : null;
    final Color fg = primary
        ? (enabled || loading ? _Zb.ink : z.textMuted)
        : (enabled ? z.textPrimary : z.textMuted);

    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Material(
        color: bg ?? Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            height: 52,
            decoration: primary
                ? null
                : BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: enabled ? z.actionPrimary : z.hairline),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (loading) ...[
                  SizedBox(
                      width: 18,
                      height: 18,
                      child:
                      CircularProgressIndicator(strokeWidth: 2, color: fg)),
                  const SizedBox(width: 10),
                ],
                Text(label, style: _ts(17, FontWeight.w600, fg, h: 22)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}