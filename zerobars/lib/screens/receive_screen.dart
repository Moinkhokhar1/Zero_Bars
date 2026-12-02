import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars design tokens (ZB-DS v1.0), same values as the other screens.
// ─────────────────────────────────────────────────────────────────────────────
class _Zb {
  const _Zb(this.dark);
  final bool dark;

  static const ink = Color(0xFF0E151C);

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
  Color get failed => dark ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get failedBg =>
      dark ? const Color(0x29FF8A7A) : const Color(0xFFFBE5E2);
  Color get offline => dark ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      dark ? const Color(0x24A9B9C7) : const Color(0xFFE5EBF0);
}

class ReceiveScreen extends StatefulWidget {
  const ReceiveScreen({super.key});

  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  bool _online = true;
  bool _copied = false;
  StreamSubscription<List<ConnectivityResult>>? _connSub;

  @override
  void initState() {
    super.initState();
    Connectivity().checkConnectivity().then(
            (r) => _setOnline(r.any((x) => x != ConnectivityResult.none)));
    _connSub = Connectivity().onConnectivityChanged.listen(
            (r) => _setOnline(r.any((x) => x != ConnectivityResult.none)));
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }

  void _setOnline(bool online) {
    if (mounted) setState(() => _online = online);
  }

  // ── Data ───────────────────────────────────────────────────────────────────

  // Same id the rest of the app uses as the wallet user id.
  String _walletId(AuthProvider auth) {
    final user = auth.user;
    if (user == null) return '';
    final walletUserId = user.wallet?.extra['user_id'];
    if (walletUserId != null) return walletUserId.toString();
    return user.id;
  }

  // ⚠️ This is the ONE place that decides what the QR contains. It must match
  // what your Scan QR screen (ScannerScreen) reads and then passes to the
  // payment sheet (receiverId / receiverName). Change the keys here if needed.
  String _qrData(String walletId, String name) => jsonEncode({
    'type': 'ZB_PAY',
    'userId': walletId,
    'name': name,
  });

  // IDs truncate in the middle.
  String _mid(String id) => id.length <= 14
      ? id
      : '${id.substring(0, 6)}…${id.substring(id.length - 6)}';

  Future<void> _copy(String id) async {
    await Clipboard.setData(ClipboardData(text: id));
    HapticFeedback.lightImpact();
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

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
    final walletId = _walletId(auth);
    final name = auth.user?.name ?? '';

    return Scaffold(
      backgroundColor: z.canvas,
      body: SafeArea(
        child: Column(
          children: [
            _header(z),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: walletId.isEmpty
                    ? _noSession(z)
                    : Column(
                  children: [
                    _qrCard(z, walletId, name),
                    const SizedBox(height: 16),
                    _idBlock(z, walletId),
                    const SizedBox(height: 16),
                    Text(
                      'Show this to the person paying you. They scan it with Scan QR in their app.',
                      textAlign: TextAlign.center,
                      style: _t(15, FontWeight.w400, z.textMuted,
                          height: 22),
                    ),
                    if (!_online) ...[
                      const SizedBox(height: 12),
                      _offlineNote(z),
                    ],
                  ],
                ),
              ),
            ),
          ],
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
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text('Receive money',
                  style: _t(20, FontWeight.w600, z.textPrimary,
                      height: 26, letterSpacing: -0.2)),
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

  // The QR always sits on white with dark modules so any camera can read it,
  // in light and dark mode.
  Widget _qrCard(_Zb z, String walletId, String name) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: z.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: z.hairline),
      ),
      child: Column(
        children: [
          Text('YOUR PAYMENT QR',
              style: _t(11, FontWeight.w600, z.textMuted,
                  height: 14, letterSpacing: 1.3, mono: true)),
          const SizedBox(height: 16),
          Semantics(
            label: 'Your payment QR code. Show it to the person paying you.',
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: z.hairline),
              ),
              child: QrImageView(
                data: _qrData(walletId, name),
                version: QrVersions.auto,
                size: 220,
                backgroundColor: Colors.white,
                eyeStyle: const QrEyeStyle(
                  eyeShape: QrEyeShape.square,
                  color: _Zb.ink,
                ),
                dataModuleStyle: const QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.square,
                  color: _Zb.ink,
                ),
              ),
            ),
          ),
          if (name.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _t(20, FontWeight.w600, z.textPrimary,
                    height: 26, letterSpacing: -0.2)),
          ],
        ],
      ),
    );
  }

  // Wallet ID: mono, middle-truncated, tap to copy the full value.
  Widget _idBlock(_Zb z, String walletId) {
    return Semantics(
      button: true,
      label: 'Wallet ID $walletId. Tap to copy.',
      child: Material(
        color: z.sunken,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: () => _copy(walletId),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('WALLET ID',
                          style: _t(11, FontWeight.w600, z.textMuted,
                              height: 14, letterSpacing: 1.3, mono: true)),
                      const SizedBox(height: 6),
                      Text(_mid(walletId),
                          style: _t(15, FontWeight.w400, z.textPrimary,
                              height: 20, mono: true)),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_copied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 16, color: z.textSecondary),
                    const SizedBox(width: 4),
                    Text(_copied ? 'Copied' : 'Copy',
                        style: _t(13, FontWeight.w500, z.textSecondary,
                            height: 16)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _offlineNote(_Zb z) {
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
                  text: 'You’re offline. ',
                  style: _t(15, FontWeight.w600, z.textPrimary, height: 22)),
              TextSpan(
                  text: 'Your QR still works. It’s made on your phone.',
                  style: _t(15, FontWeight.w400, z.textSecondary, height: 22)),
            ])),
          ),
        ],
      ),
    );
  }

  Widget _noSession(_Zb z) {
    return Container(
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
                  text: 'We couldn’t find your session. ',
                  style: _t(15, FontWeight.w600, z.failed, height: 22)),
              TextSpan(
                  text: 'Your money is untouched. Log in again to get your QR.',
                  style: _t(15, FontWeight.w400, z.textSecondary, height: 22)),
            ])),
          ),
        ],
      ),
    );
  }
}