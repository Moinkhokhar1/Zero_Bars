import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../offline/transaction_engine.dart';
import '../offline/wallet_engine.dart';
import '../services/api_service.dart';
import '../services/contact_cache_service.dart';
import '../sms_payment/sms_payment_service.dart';
import 'payment_pin_screen.dart';
import '../widgets/payment_success_screen.dart';
import '../widgets/app_feedback.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars design tokens (ZB-DS v1.0). Move to a shared tokens file when you
// restyle the other screens; kept private here so this file is drop-in.
// ─────────────────────────────────────────────────────────────────────────────
class _Zb {
  const _Zb(this.dark);
  final bool dark;

  static const volt = Color(0xFFC6F36B);
  static const ink = Color(0xFFF5F6F2);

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
  Color get onActionPrimary => ink;
  Color get failed => dark ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get failedBg =>
      dark ? const Color(0x29FF8A7A) : const Color(0xFFFBE5E2);
  Color get pending => dark ? const Color(0xFFF2B84B) : const Color(0xFF9A5B00);
  Color get offline => dark ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      dark ? const Color(0x24A9B9C7) : const Color(0xFFE5EBF0);
}

// Diagonal hatch = "held, not spendable" (design rule P2).
class _HatchPainter extends CustomPainter {
  _HatchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.butt;
    canvas.clipRect(Offset.zero & size);
    for (double x = -size.height; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
  }

  @override
  bool shouldRepaint(covariant _HatchPainter old) => old.color != color;
}

class PaymentSheetScreen extends StatefulWidget {
  final String receiverId;
  final String receiverName;
  final String receiverPhone;

  const PaymentSheetScreen({
    super.key,
    required this.receiverId,
    required this.receiverName,
    required this.receiverPhone,
  });

  @override
  State<PaymentSheetScreen> createState() => _PaymentSheetScreenState();
}

class _PaymentSheetScreenState extends State<PaymentSheetScreen> {
  static const double kMinTransferAmount = 1.0;
  static const int kMaxIntDigits = 9;

  final TextEditingController _noteController = TextEditingController();
  final FocusNode _noteFocus = FocusNode();
  StreamSubscription<List<ConnectivityResult>>? _connSub;

  String _amount = ''; // raw typed value, e.g. "450" or "450.5"
  bool _showNote = false;
  bool _reviewing = false;
  bool _isPaying = false;
  bool _savingOffline = false;
  bool _online = true;
  bool _uncertain = false;

  // Inline error (design rule P6: what happened · your money · next step).
  String? _errTitle;
  String? _errBody;

  @override
  void initState() {
    super.initState();
    _noteFocus.addListener(() => setState(() {}));
    Connectivity().checkConnectivity().then(
            (r) => _setOnline(r.any((x) => x != ConnectivityResult.none)));
    _connSub = Connectivity().onConnectivityChanged.listen(
            (r) => _setOnline(r.any((x) => x != ConnectivityResult.none)));
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _noteController.dispose();
    _noteFocus.dispose();
    super.dispose();
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  Future<bool> _isOnline() async {
    final c = await Connectivity().checkConnectivity();
    return c.any((r) => r != ConnectivityResult.none);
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

  double get _amountValue => double.tryParse(_amount) ?? 0;

  double _available(AuthProvider auth, {bool? online}) {
    final w = auth.user?.wallet;
    final isOnline = online ?? _online;
    // Offline holds come out of the OFFLINE pool, so they must not reduce what
    // can be spent online. Offline spending is checked against the queue by
    // WalletEngine.checkOfflineFunds; this figure is only what the UI shows.
    final v = isOnline
        ? (w?.balance ?? 0).toDouble()
        : ((w?.offlineBalance ?? 0) - (w?.lockedBalance ?? 0)).toDouble();
    return v < 0 ? 0 : v;
  }

  // Indian grouping: 1,00,000 not 100,000.
  String _group(String digits) {
    if (digits.length <= 3) return digits;
    final last3 = digits.substring(digits.length - 3);
    var rest = digits.substring(0, digits.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    return '${parts.join(',')},$last3';
  }

  // Paise shown only when non-zero.
  String _fmt(double v) {
    final isWhole = (v - v.truncateToDouble()).abs() < 0.005;
    if (isWhole) return '₹${_group(v.truncate().toString())}';
    final s = v.toStringAsFixed(2).split('.');
    return '₹${_group(s[0])}.${s[1]}';
  }

  // ── Keypad ─────────────────────────────────────────────────────────────────

  void _tapKey(String k) {
    setState(() {
      _clearErrors();
      if (k == '.') {
        if (_amount.contains('.')) return;
        _amount = _amount.isEmpty ? '0.' : '$_amount.';
        return;
      }
      final dot = _amount.indexOf('.');
      if (dot != -1) {
        if (_amount.length - dot - 1 >= 2) return; // max 2 decimals
      } else if (_amount.length >= kMaxIntDigits) {
        return;
      }
      if (_amount == '0') {
        _amount = k == '0' ? '0' : k;
      } else {
        _amount += k;
      }
    });
  }

  void _backspace() {
    if (_amount.isEmpty) return;
    setState(() {
      _clearErrors();
      _amount = _amount.substring(0, _amount.length - 1);
    });
  }

  void _addChip(int n) {
    final total = _amountValue + n;
    if (total.truncate().toString().length > kMaxIntDigits) return;
    setState(() {
      _clearErrors();
      _amount = total == total.truncateToDouble()
          ? total.truncate().toString()
          : total.toStringAsFixed(2);
    });
  }

  void _clearErrors() {
    _errTitle = null;
    _errBody = null;
  }

  void _setOnline(bool online) {
    if (!mounted) return;
    final auth = context.read<AuthProvider>();
    setState(() {
      _online = online;
      // The amount may no longer fit the new mode's balance: go back and show why.
      if (_reviewing && !_isPaying && !_uncertain &&
          _amountValue > _available(auth)) {
        _reviewing = false;
      }
    });
  }
  // ── Payment (logic preserved from original, with safer failure handling) ───

  Future<void> _pay() async {
    if (_isPaying || _uncertain) return;

    final amount = _amountValue;
    final auth = context.read<AuthProvider>();
    final ownerUserId = _resolveUserId(auth);
    final onlineNow = await _isOnline();
    if (!mounted) return;
    final spendable = _available(auth, online: onlineNow);

    if (amount < kMinTransferAmount) {
      _setError('Amount is too low.',
          'The minimum is ${_fmt(kMinTransferAmount)}. Your money is untouched. Enter a higher amount.');
      return;
    }
    if (ownerUserId.isEmpty) {
      _setError('We couldn’t find your session.',
          'Your money is untouched. Log in again to continue.');
      return;
    }
    if (amount > spendable) {
      _setError(
        'That’s more than you can spend.',
        onlineNow
            ? 'Your money is untouched. Go back and enter a smaller amount.'
            : 'Your offline balance is ${_fmt(spendable)}. Your money is untouched. Go back and enter a smaller amount.',
      );
      return;
    }

    FocusScope.of(context).unfocus();

    final pinOk = await PaymentPinScreen.confirm(context);
    if (pinOk != true || !mounted) return;

    HapticFeedback.mediumImpact(); // confirm payment (design: medium)

    final online = await _isOnline();
    setState(() {
      _isPaying = true;
      _savingOffline = !online;
      _clearErrors();
    });

    if (online) {
      try {
        final response = await ApiService.instance.post(
          '/wallet/transfer',
          data: {
            'receiverId': widget.receiverId,
            'amount': amount,
            'note': _noteController.text.trim(),
          },
        );
        if (!mounted) return;

        await ContactCacheService.instance.save(
          ownerUserId: ownerUserId,
          userId: widget.receiverId,
          name: widget.receiverName,
          phone: widget.receiverPhone,
        );

        final txnId = response.data['transactionId']?.toString() ??
            response.data['id']?.toString() ??
            'TXN${DateTime.now().millisecondsSinceEpoch}';

        await _showSuccess(_amount, txnId);
        return;
      } on DioException catch (e) {
        debugPrint('ONLINE PAYMENT DioException (${e.type}): $e');
        if (!mounted) return;

        final neverSent = e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout;
        final status = e.response?.statusCode ?? 0;

        if (neverSent) {
          // Request never reached the server → safe to save offline.
          setState(() => _savingOffline = true);
          AppSnack.show(
            context,
            'Connection dropped. Saving on your phone instead.',
            type: AppSnackType.info,
          );
        } else if (status >= 400 && status < 500) {
          // Server clearly rejected it → money not moved.
          final data = e.response?.data;
          final reason = (data is Map && data['message'] is String)
              ? data['message'] as String
              : 'The server couldn’t accept it.';
          setState(() {
            _isPaying = false;
            _errTitle = 'Payment didn’t go through.';
            _errBody = '$reason Your money is still in your balance. Check the details and try again.';
          });
          return;
        } else {
          // Timeout after send / 5xx: outcome unknown. Never invite a retry.
          setState(() {
            _isPaying = false;
            _uncertain = true;
            _errTitle = 'We’re checking this payment.';
            _errBody =
            'We haven’t heard back yet. Don’t pay again yet. We’ll update it in Pending.';
          });
          return;
        }
      } catch (e) {
        debugPrint('ONLINE PAYMENT ERROR: $e');
        if (!mounted) return;
        setState(() {
          _isPaying = false;
          _uncertain = true;
          _errTitle = 'We’re checking this payment.';
          _errBody =
          'Something went wrong and we’re not sure if it was sent. Don’t pay again yet. Check Pending for updates.';
        });
        return;
      }
    }

    await _doOfflinePay(auth, amount);
  }

  void _setError(String title, String body) {
    setState(() {
      _errTitle = title;
      _errBody = body;
    });
  }

  Future<void> _doOfflinePay(AuthProvider auth, double amount) async {
    try {
      final walletEngine = WalletEngine(auth);
      final txEngine = TransactionEngine(auth, walletEngine);
      final senderId = auth.user?.wallet?.extra['user_id']?.toString() ??
          auth.user?.id ??
          '';

      if (senderId.isEmpty) {
        if (!mounted) return;
        setState(() => _isPaying = false);
        _setError('We couldn’t find your session.',
            'Your money is untouched. Log in again to continue.');
        return;
      }

      final result = await txEngine.createOfflineTransaction(
        senderId: senderId,
        receiverId: widget.receiverId,
        amount: amount,
        senderName: auth.user?.name,
      );

      if (result['success'] != true) {
        if (!mounted) return;
        setState(() => _isPaying = false);
        _setError(
          'Couldn’t save this payment.',
          '${result['message']?.toString() ?? 'Something went wrong.'} Your money is untouched. Try again.',
        );
        return;
      }

      final smsResult = await SmsPaymentService.instance.sendPayment(
        // Same id as the queued offline transaction: notify SMS and later
        // sync share it; only sync credits the receiver.
        txId: result['transaction'].txId.toString(),
        senderId: senderId,
        receiverId: widget.receiverId,
        amount: amount,
      );
      debugPrint(smsResult.success
          ? 'SMS SENT: ${smsResult.payload}'
          : 'SMS FAILED: ${smsResult.message}');
      if (!smsResult.success && mounted) {
        AppSnack.show(
          context,
          '${smsResult.message} The receiver was not notified. It will credit when you are back online.',
          type: AppSnackType.info,
        );
      }

      await ContactCacheService.instance.save(
        ownerUserId: senderId,
        userId: widget.receiverId,
        name: widget.receiverName,
        phone: widget.receiverPhone,
      );

      final tx = result['transaction'];
      final txnId = tx?.txId?.toString() ??
          result['transactionId']?.toString() ??
          'OFF${DateTime.now().millisecondsSinceEpoch}';

      if (!mounted) return;
      await _showSuccess(_amount, txnId);
    } catch (e) {
      debugPrint('OFFLINE PAYMENT ERROR: $e');
      if (!mounted) return;
      setState(() => _isPaying = false);
      _setError('Couldn’t save this payment.',
          'Something went wrong. Your money is untouched. Try again.');
    }
  }

  Future<void> _showSuccess(String amountText, String txnId) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PaymentSuccessScreen(
          amount: amountText,
          receiverName: widget.receiverName,
          transactionId: txnId,
        ),
      ),
    );
    if (mounted) Navigator.of(context).pop(true);
  }

  // ── Styles ─────────────────────────────────────────────────────────────────

  TextStyle _t(
      double size,
      FontWeight weight,
      Color color, {
        double? height,
        double letterSpacing = 0,
        bool mono = false,
      }) =>
      TextStyle(
        fontFamily: mono ? 'GeistMono' : 'Geist',
        fontFamilyFallback: const ['Inter', 'Roboto'],
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height != null ? height / size : null,
        letterSpacing: letterSpacing,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final z = _Zb(context.watch<ThemeProvider>().isDark);
    final auth = context.watch<AuthProvider>();

    return PopScope(
      canPop: !_reviewing || _isPaying,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _reviewing = false);
      },
      child: Scaffold(
        backgroundColor: z.canvas,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: GestureDetector(
            onTap: () => FocusScope.of(context).unfocus(),
            behavior: HitTestBehavior.opaque,
            child: Column(
              children: [
                _header(z),
                Expanded(
                  child: _reviewing ? _reviewStep(z, auth) : _amountStep(z, auth),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(_Zb z) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 20, 0),
      child: SizedBox(
        height: 56,
        child: Row(
          children: [
            IconButton(
              tooltip: 'Back',
              icon: Icon(Icons.arrow_back_ios_new_rounded,
                  color: z.textPrimary, size: 18),
              onPressed: _isPaying
                  ? null
                  : () {
                if (_reviewing) {
                  setState(() {
                    _reviewing = false;
                    _uncertain = false;
                    _clearErrors();
                  });
                } else {
                  Navigator.pop(context);
                }
              },
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                _reviewing ? 'Review payment' : 'Send money',
                style: _t(20, FontWeight.w600, z.textPrimary,
                    height: 26, letterSpacing: -0.2),
              ),
            ),
            _connectivityPill(z),
          ],
        ),
      ),
    );
  }

  // Connectivity: always glyph + word. Offline is a calm mode, not an error.
  Widget _connectivityPill(_Zb z) {
    final offline = !_online;
    final color = offline ? z.offline : z.textPrimary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: offline ? z.offlineBg : z.surface,
        borderRadius: BorderRadius.circular(999),
        border: offline ? null : Border.all(color: z.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            offline
                ? Icons.signal_cellular_0_bar_rounded
                : Icons.signal_cellular_alt_rounded,
            size: 16,
            color: color,
          ),
          const SizedBox(width: 6),
          Text(offline ? 'Offline' : 'Online',
              style: _t(13, FontWeight.w500, color, height: 16)),
        ],
      ),
    );
  }

  // ── Step 1: amount entry ───────────────────────────────────────────────────

  Widget _amountStep(_Zb z, AuthProvider auth) {
    final available = _available(auth);
    final amount = _amountValue;
    final over = amount > available;
    final tooLow = _amount.isNotEmpty && amount > 0 && amount < kMinTransferAmount;
    final canReview = amount >= kMinTransferAmount && !over;
    final keypadVisible = !_noteFocus.hasFocus;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        children: [
          const SizedBox(height: 8),
          _recipientRow(z),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _bigAmount(z, over: over),
                    const SizedBox(height: 8),
                    Text(
                      over
                          ? (_online
                          ? '${_fmt(amount - available)} more than you can spend'
                          : '${_fmt(amount - available)} more than your offline balance')
                          : tooLow
                          ? 'Minimum is ${_fmt(kMinTransferAmount)}'
                          : (_online
                          ? '${_fmt(available)} available'
                          : '${_fmt(available)} available offline'),
                      style: _t(15, FontWeight.w400,
                          over ? z.failed : z.textMuted, height: 22),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      children: [100, 500, 1000]
                          .map((n) => _chip(z, '+₹${_group(n.toString())}',
                              () => _addChip(n)))
                          .toList(),
                    ),
                    const SizedBox(height: 16),
                    _noteArea(z),
                  ],
                ),
              ),
            ),
          ),
          if (!_online) ...[
            _offlineBanner(z, amount),
            const SizedBox(height: 12),
          ],
          if (keypadVisible) _keypad(z),
          const SizedBox(height: 8),
          _button(
            z,
            label: amount > 0 && !over ? 'Review ${_fmt(amount)}' : 'Review',
            kind: _BtnKind.money,
            onPressed: canReview
                ? () {
              FocusScope.of(context).unfocus();
              setState(() {
                _reviewing = true;
                _clearErrors();
              });
            }
                : null,
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  // No avatar circles (design rule): name + mono ref, hairline-bordered row.
  Widget _recipientRow(_Zb z) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: z.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: z.hairline),
      ),
      child: Row(
        children: [
          Text('TO',
              style: _t(11, FontWeight.w600, z.textMuted,
                  height: 14, letterSpacing: 1.3, mono: true)),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.receiverName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _t(17, FontWeight.w600, z.textPrimary, height: 22)),
                Text(widget.receiverPhone,
                    style: _t(13, FontWeight.w400, z.textMuted,
                        height: 18, mono: true)),
              ],
            ),
          ),
          TextButton(
            onPressed: _isPaying ? null : () => Navigator.pop(context),
            style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                foregroundColor: z.textPrimary),
            child: Text('Change',
                style: _t(15, FontWeight.w600, z.textPrimary, height: 20)),
          ),
        ],
      ),
    );
  }

  // amount.xl: ₹ at 0.62em, top-aligned; paise muted; steps down, never truncates.
  Widget _bigAmount(_Zb z, {required bool over}) {
    const size = 56.0;
    final color = over ? z.failed : z.textPrimary;
    final parts = _amount.split('.');
    final intPart = parts[0].isEmpty ? '0' : parts[0];
    final hasDot = _amount.contains('.');
    final frac = hasDot ? '.${parts.length > 1 ? parts[1] : ''}' : '';
    final empty = _amount.isEmpty;

    return Semantics(
      label: empty ? 'Amount, zero rupees' : 'Amount ${_fmt(_amountValue)}',
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 2),
              child: Text('₹',
                  style: _t(size * 0.62, FontWeight.w600,
                      empty ? z.textMuted : color, height: size)),
            ),
            Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: _group(intPart),
                  style: _t(size, FontWeight.w600, empty ? z.textMuted : color,
                      height: size, letterSpacing: size * -0.04),
                ),
                if (frac.isNotEmpty)
                  TextSpan(
                    text: frac,
                    style: _t(size, FontWeight.w600, z.textMuted,
                        height: size, letterSpacing: size * -0.04),
                  ),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(_Zb z, String label, VoidCallback onTap) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Center(
          widthFactor: 1,
          child: Text(label,
              style: _t(13, FontWeight.w500, z.textSecondary, height: 16)),
        ),
      ),
    );
  }

  Widget _noteArea(_Zb z) {
    if (!_showNote) {
      return TextButton(
        onPressed: () {
          setState(() => _showNote = true);
          WidgetsBinding.instance
              .addPostFrameCallback((_) => _noteFocus.requestFocus());
        },
        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
        child: Text('+ Add a note',
            style: _t(15, FontWeight.w600, z.textSecondary, height: 20)),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Note', style: _t(13, FontWeight.w500, z.textSecondary, height: 16)),
        const SizedBox(height: 6),
        TextField(
          controller: _noteController,
          focusNode: _noteFocus,
          maxLines: 1,
          maxLength: 80,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => FocusScope.of(context).unfocus(),
          style: _t(17, FontWeight.w400, z.textPrimary, height: 24),
          cursorColor: z.textPrimary,
          decoration: InputDecoration(
            counterText: '',
            filled: true,
            fillColor: z.surface,
            contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: z.strong),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: z.textPrimary, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }

  Widget _offlineBanner(_Zb z, double amount) {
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
          Icon(Icons.signal_cellular_0_bar_rounded, size: 20, color: z.offline),
          const SizedBox(width: 12),
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                    text: 'Offline payment. ',
                    style: _t(15, FontWeight.w600, z.textPrimary, height: 22)),
                TextSpan(
                  text: amount > 0
                      ? 'The receiver can be notified by SMS. ${_fmt(amount)} is held on this phone until you reconnect and the payment syncs.'
                      : 'The receiver can be notified by SMS. Money moves when you reconnect.',
                  style: _t(15, FontWeight.w400, z.textSecondary, height: 22),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _keypad(_Zb z) {
    Widget key(String label, {VoidCallback? onTap, Widget? child}) {
      return Expanded(
        child: Semantics(
          button: true,
          label: label == '⌫' ? 'Delete' : label,
          child: InkWell(
            onTap: onTap ?? () => _tapKey(label),
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 56,
              child: Center(
                child: child ??
                    Text(label,
                        style: _t(28, FontWeight.w400, z.textPrimary,
                            height: 32)),
              ),
            ),
          ),
        ),
      );
    }

    Widget row(List<String> keys) =>
        Row(children: keys.map((k) => key(k)).toList());

    return Column(
      children: [
        row(['1', '2', '3']),
        row(['4', '5', '6']),
        row(['7', '8', '9']),
        Row(children: [
          key('.'),
          key('0'),
          key('⌫',
              onTap: _backspace,
              child: Icon(Icons.backspace_outlined,
                  color: z.textPrimary, size: 24)),
        ]),
      ],
    );
  }

  // ── Step 2: review ─────────────────────────────────────────────────────────

  Widget _reviewStep(_Zb z, AuthProvider auth) {
    final amount = _amountValue;
    final offline = !_online;
    final available = _available(auth);
    final over = amount > available;
    final availableAfter = available - amount;
    final receiverPhone = widget.receiverPhone.trim();
    final canPay = !_isPaying && !_uncertain && amount > 0 && !over;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  const SizedBox(height: 24),
                  // Not hatched here: nothing is held until it is saved.
                  _bigAmountStatic(z, amount, held: false),
                  const SizedBox(height: 8),
                  Text('to ${widget.receiverName}',
                      textAlign: TextAlign.center,
                      style: _t(17, FontWeight.w400, z.textSecondary,
                          height: 24)),
                  const SizedBox(height: 24),
                  _ledgerRow(
                    z,
                    'To',
                    Text(widget.receiverName,
                        textAlign: TextAlign.right,
                        style: _t(17, FontWeight.w600, z.textPrimary,
                            height: 22)),
                  ),
                  if (receiverPhone.isNotEmpty)
                    _ledgerRow(
                      z,
                      'Mobile',
                      Text(receiverPhone,
                          style: _t(15, FontWeight.w400, z.textPrimary,
                              height: 20, mono: true)),
                    ),
                  _ledgerRow(
                    z,
                    'Mode',
                    Text(
                      offline ? 'Offline · sends when you reconnect' : 'Online',
                      textAlign: TextAlign.right,
                      style: _t(17, FontWeight.w600, z.textPrimary, height: 22),
                    ),
                  ),
                  if (_noteController.text.trim().isNotEmpty)
                    _ledgerRow(
                      z,
                      'Note',
                      Text(_noteController.text.trim(),
                          textAlign: TextAlign.right,
                          style: _t(15, FontWeight.w400, z.textPrimary,
                              height: 20)),
                    ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Make sure this is the right person. Payments can’t be reversed once settled.',
                      style: _t(13, FontWeight.w400, z.textMuted, height: 18),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: z.sunken,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                                over
                                    ? 'Available to spend'
                                    : 'Available after this',
                                style: _t(15, FontWeight.w400, z.textSecondary,
                                    height: 22)),
                            Text(_fmt(over ? available : availableAfter),
                                style: _t(15, FontWeight.w600, z.textPrimary,
                                    height: 22)),
                          ],
                        ),
                        if (offline && !over) ...[
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('Held until it sends',
                                  style: _t(15, FontWeight.w400,
                                      z.textSecondary, height: 22)),
                              _heldText(z, _fmt(amount), 15),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (over) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.close_rounded, size: 16, color: z.failed),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '${_fmt(amount - available)} more than you can spend. Go back and enter a smaller amount.',
                              style: _t(13, FontWeight.w400, z.failed,
                                  height: 18),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (offline) ...[
                    const SizedBox(height: 12),
                    _offlineBanner(z, 0),
                  ],
                  if (_errTitle != null) ...[
                    const SizedBox(height: 12),
                    _errorBanner(z),
                  ],
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
          if (_uncertain)
            _button(z,
                label: 'Back to Home',
                kind: _BtnKind.primary,
                onPressed: () => Navigator.of(context).pop(false))
          else
            _button(
              z,
              label: _isPaying
                  ? (_savingOffline ? 'Saving' : 'Sending')
                  : 'Pay ${_fmt(amount)}',
              kind: _BtnKind.money, // the one volt button on this screen
              loading: _isPaying,
              onPressed: canPay
                  ? () {
                HapticFeedback.mediumImpact(); // confirm payment
                _pay();
              }
                  : null,
            ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _bigAmountStatic(_Zb z, double amount, {required bool held}) {
    const size = 56.0;
    final text = _fmt(amount).substring(1); // strip ₹
    final dot = text.indexOf('.');
    final intPart = dot == -1 ? text : text.substring(0, dot);
    final frac = dot == -1 ? '' : text.substring(dot);

    Widget amountRow = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6, right: 2),
          child: Text('₹',
              style: _t(size * 0.62, FontWeight.w600, z.textPrimary,
                  height: size)),
        ),
        Text.rich(TextSpan(children: [
          TextSpan(
              text: intPart,
              style: _t(size, FontWeight.w600, z.textPrimary,
                  height: size, letterSpacing: size * -0.04)),
          if (frac.isNotEmpty)
            TextSpan(
                text: frac,
                style: _t(size, FontWeight.w600, z.textMuted,
                    height: size, letterSpacing: size * -0.04)),
        ])),
      ],
    );

    if (held) {
      amountRow = IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            amountRow,
            const SizedBox(height: 4),
            SizedBox(
              height: 3,
              child: CustomPaint(painter: _HatchPainter(z.pending)),
            ),
          ],
        ),
      );
    }
    return FittedBox(fit: BoxFit.scaleDown, child: amountRow);
  }

  Widget _heldText(_Zb z, String text, double size) {
    return IntrinsicWidth(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(text,
              textAlign: TextAlign.right,
              style: _t(size, FontWeight.w600, z.textPrimary, height: 20)),
          const SizedBox(height: 2),
          SizedBox(
              height: 3,
              child: CustomPaint(painter: _HatchPainter(z.pending))),
        ],
      ),
    );
  }

  Widget _ledgerRow(_Zb z, String label, Widget value) {
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: z.hairline)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(label,
              style: _t(15, FontWeight.w400, z.textMuted, height: 22)),
          const SizedBox(width: 16),
          Expanded(
              child: Align(alignment: Alignment.centerRight, child: value)),
        ],
      ),
    );
  }

  // Three questions: what happened · is my money affected · what do I do now.
  Widget _errorBanner(_Zb z) {
    final isUncertain = _uncertain;
    final accent = isUncertain ? z.offline : z.failed;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isUncertain ? z.offlineBg : z.failedBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(isUncertain ? Icons.info_rounded : Icons.error_rounded,
              size: 20, color: accent),
          const SizedBox(width: 12),
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(
                  text: '${_errTitle ?? ''} ',
                  style: _t(15, FontWeight.w600, accent, height: 22)),
              TextSpan(
                  text: _errBody ?? '',
                  style: _t(15, FontWeight.w400, z.textSecondary, height: 22)),
            ])),
          ),
        ],
      ),
    );
  }

  // ── Buttons (52 high, radius 12; one money button per screen) ──────────────

  Widget _button(
      _Zb z, {
        required String label,
        required _BtnKind kind,
        VoidCallback? onPressed,
        bool loading = false,
      }) {
    final enabled = onPressed != null;
    Color bg;
    Color fg;
    if (!enabled && !loading) {
      bg = z.sunken;
      fg = z.textMuted;
    } else if (kind == _BtnKind.money) {
      bg = _Zb.volt;
      fg = const Color(0xFF0B1117);
    } else {
      bg = z.actionPrimary;
      fg = z.onActionPrimary;
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: enabled ? onPressed : null,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (loading) ...[
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: fg),
                  ),
                  const SizedBox(width: 10),
                ] else if (kind == _BtnKind.money) ...[
                  Icon(Icons.north_east_rounded, size: 20, color: fg),
                  const SizedBox(width: 8),
                ],
                Text(label,
                    style: _t(17, FontWeight.w600, fg, height: 22)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _BtnKind { money, primary }