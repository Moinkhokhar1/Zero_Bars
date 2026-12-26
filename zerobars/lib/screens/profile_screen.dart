import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:screenshot/screenshot.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:gal/gal.dart';
import '../services/offline_wallet_service.dart';
import '../services/app_lock_service.dart';
import '../services/storage_service.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../models/wallet.dart';
import 'home_screen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars tokens (ZB-DS v1.0). Same set as the other restyled screens; move
// into one shared zb_tokens.dart when convenient.
// ─────────────────────────────────────────────────────────────────────────────
class _Zb {
  const _Zb(this.dark);
  final bool dark;

  static const volt = Color(0xFFC6F36B);
  static const ink = Color(0xFF0E151C);

  Color get canvas => dark ? const Color(0xFF0B1117) : const Color(0xFFF5F6F2);
  Color get surface => dark ? const Color(0xFF121A22) : const Color(0xFFFFFFFF);
  Color get sunken => dark ? const Color(0xFF070B0F) : const Color(0xFFECEEE8);

  // FIX: was the same dark colour in both themes, so text vanished in dark mode.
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

  /// Text/icon colour that sits ON actionPrimary (ink on off-white in dark,
  /// white on ink in light).
  Color get onActionPrimary => dark ? ink : Colors.white;

  Color get failed => dark ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get toastBg => dark ? const Color(0xFF1A242E) : const Color(0xFF0E151C);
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

_Zb _zOf(BuildContext context) => _Zb(context.read<ThemeProvider>().isDark);

// Indian grouping; paise only when non-zero.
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

String _money(num v) {
  final d = v.toDouble();
  if ((d - d.truncateToDouble()).abs() < 0.005) {
    return '₹${_group(d.truncate().toString())}';
  }
  final s = d.toStringAsFixed(2).split('.');
  return '₹${_group(s[0])}.${s[1]}';
}

// ── Shared UI bits ───────────────────────────────────────────────────────────

void _toast(BuildContext context, String message) {
  final z = _zOf(context);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message,
          style: _ts(15, FontWeight.w500, const Color(0xFFEEF1EC), h: 22)),
      backgroundColor: z.toastBg,
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      duration: const Duration(seconds: 2),
    ));
}

enum _Kind { money, primary, secondary, tertiary, destructive }

class _Btn extends StatelessWidget {
  const _Btn({
    required this.z,
    required this.label,
    required this.kind,
    this.onPressed,
    this.loading = false,
  });
  final _Zb z;
  final String label;
  final _Kind kind;
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    Color? bg;
    Color fg;
    BorderSide? border;
    switch (kind) {
      case _Kind.money:
        bg = enabled || loading ? _Zb.volt : z.sunken;
        fg = enabled || loading ? _Zb.ink : z.textMuted;
      case _Kind.primary:
        bg = enabled || loading ? z.actionPrimary : z.sunken;
        // FIX: was a mistyped colour (0xECEEE8FF); now contrasts with the fill.
        fg = enabled || loading ? z.onActionPrimary : z.textMuted;
      case _Kind.secondary:
        fg = enabled ? z.textPrimary : z.textMuted;
        border = BorderSide(color: enabled ? z.actionPrimary : z.hairline);
      case _Kind.tertiary:
        fg = enabled ? z.textPrimary : z.textMuted;
      case _Kind.destructive:
        fg = z.failed;
        border = BorderSide(color: z.failed);
    }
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
            height: kind == _Kind.tertiary ? 48 : 52,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: border == null ? null : Border.fromBorderSide(border),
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

Future<T?> _showSheet<T>(BuildContext context, WidgetBuilder builder) {
  final z = _zOf(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: z.surface,
    barrierColor: const Color(0x7A0E151C),
    elevation: 0,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: builder,
  );
}

Widget _grabber(_Zb z) => Center(
  child: Container(
    width: 36,
    height: 4,
    margin: const EdgeInsets.only(top: 12, bottom: 8),
    decoration: BoxDecoration(
        color: z.strong, borderRadius: BorderRadius.circular(4)),
  ),
);

// Calm notice dialog that answers: what happened · my money · what to do.
Future<void> _showNotice(BuildContext context,
    {required String title, required String body}) {
  final z = _zOf(context);
  return showDialog<void>(
    context: context,
    barrierColor: const Color(0x7A0E151C),
    builder: (ctx) => Dialog(
      backgroundColor: z.surface,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: _ts(20, FontWeight.w600, z.textPrimary,
                    h: 26, ls: -0.2)),
            const SizedBox(height: 8),
            Text(body,
                style: _ts(15, FontWeight.w400, z.textSecondary, h: 22)),
            const SizedBox(height: 24),
            _Btn(
                z: z,
                label: 'Got it',
                kind: _Kind.primary,
                onPressed: () => Navigator.pop(ctx)),
          ],
        ),
      ),
    ),
  );
}

Widget _sectionLabel(_Zb z, String text) => Text(text,
    style: _ts(11, FontWeight.w600, z.textMuted, h: 14, ls: 1.3, mono: true));

Widget _ledgerRow(_Zb z, String label, String value,
    {bool mono = false, bool last = false}) {
  return Container(
    constraints: const BoxConstraints(minHeight: 56),
    padding: const EdgeInsets.symmetric(vertical: 14),
    decoration: BoxDecoration(
      border: last ? null : Border(bottom: BorderSide(color: z.hairline)),
    ),
    child: Row(
      children: [
        Text(label, style: _ts(15, FontWeight.w400, z.textMuted, h: 22)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(value,
              textAlign: TextAlign.right,
              style: mono
                  ? _ts(15, FontWeight.w400, z.textPrimary, h: 20, mono: true)
                  : _ts(17, FontWeight.w600, z.textPrimary, h: 22)),
        ),
      ],
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Profile
// ─────────────────────────────────────────────────────────────────────────────

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final ScreenshotController _screenshotController = ScreenshotController();
  // Always-mounted, painted (NOT Offstage) share target. It is covered by an
  // opaque layer in build() so it is never visible, but it still paints so
  // RepaintBoundary.toImage works.
  final GlobalKey _shareCaptureKey = GlobalKey();
  final ImagePicker _imagePicker = ImagePicker();
  File? _profileImage;

  bool _biometricEnabled = false;
  bool _bioSupported = false;
  bool _bioBusy = false;

  // Per-user pref key + filename (must match HomeScreen's key format).
  String _profileImageKey(String userId) => 'profile_image_path_$userId';

  String? _resolveUserId() {
    final id = context.read<AuthProvider>().user?.id;
    return (id != null && id.isNotEmpty) ? id : null;
  }

  @override
  void initState() {
    super.initState();
    _loadSavedImage();
    _loadBiometricState();
  }

  // ── Biometric lock ─────────────────────────────────────────────────────────

  Future<void> _loadBiometricState() async {
    final enabled = await AppLockService.instance.isBiometricEnabled();
    final supported = await AppLockService.instance.canUseBiometrics();
    if (mounted) {
      setState(() {
        _biometricEnabled = enabled;
        _bioSupported = supported;
      });
    }
  }

  Future<void> _toggleBiometric(bool turnOn) async {
    if (_bioBusy) return;
    setState(() => _bioBusy = true);

    if (turnOn) {
      if (!_bioSupported) {
        setState(() => _bioBusy = false);
        if (mounted) {
          _showNotice(context,
              title: 'Biometrics aren’t available',
              body:
              'This device doesn’t support biometrics, or none are set up. Your app lock is unchanged. Add a fingerprint or face in your phone’s settings, then try again.');
        }
        return;
      }
      final ok = await AppLockService.instance.authenticateWithBiometrics();
      if (!mounted) return;
      if (ok) {
        await AppLockService.instance.setBiometricEnabled(true);
        if (mounted) {
          setState(() {
            _biometricEnabled = true;
            _bioBusy = false;
          });
        }
      } else {
        setState(() => _bioBusy = false);
        _toast(context, 'Couldn’t verify. Biometric lock is still off.');
      }
    } else {
      final z = _zOf(context);
      final confirmed = await showDialog<bool>(
        context: context,
        barrierColor: const Color(0x7A0E151C),
        builder: (ctx) => Dialog(
          backgroundColor: z.surface,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20),
          shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Turn off biometric unlock?',
                    style: _ts(20, FontWeight.w600, z.textPrimary,
                        h: 26, ls: -0.2)),
                const SizedBox(height: 8),
                Text('You’ll use your PIN to unlock the app instead.',
                    style:
                    _ts(15, FontWeight.w400, z.textSecondary, h: 22)),
                const SizedBox(height: 24),
                _Btn(
                    z: z,
                    label: 'Turn off',
                    kind: _Kind.primary,
                    onPressed: () => Navigator.pop(ctx, true)),
                const SizedBox(height: 8),
                _Btn(
                    z: z,
                    label: 'Cancel',
                    kind: _Kind.tertiary,
                    onPressed: () => Navigator.pop(ctx, false)),
              ],
            ),
          ),
        ),
      );
      if (confirmed == true) {
        await AppLockService.instance.setBiometricEnabled(false);
        if (mounted) setState(() => _biometricEnabled = false);
      }
      if (mounted) setState(() => _bioBusy = false);
    }
  }

  // ── Photo persistence ──────────────────────────────────────────────────────

  Future<void> _loadSavedImage() async {
    final userId = _resolveUserId();
    if (userId == null) {
      if (mounted) setState(() => _profileImage = null);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final path = prefs.getString(_profileImageKey(userId));
    if (path != null) {
      final file = File(path);
      if (await file.exists()) {
        if (mounted) setState(() => _profileImage = file);
      } else {
        await prefs.remove(_profileImageKey(userId));
        if (mounted) setState(() => _profileImage = null);
      }
    } else {
      if (mounted) setState(() => _profileImage = null);
    }
  }

  Future<void> _saveImagePath(String userId, String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileImageKey(userId), path);
  }

  Future<void> _clearImagePath(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_profileImageKey(userId));
  }

  Future<File> _persistImage(String userId, File tempFile) async {
    final appDir = await getApplicationDocumentsDirectory();
    final permanent = File('${appDir.path}/profile_photo_$userId.jpg');
    return tempFile.copy(permanent.path);
  }

  Future<void> _pickImage(ImageSource source) async {
    final userId = _resolveUserId();
    if (userId == null) {
      _showNotice(context,
          title: 'Log in again to set a photo',
          body:
          'We couldn’t find your session. Your photo and money are untouched. Log in again, then retry.');
      return;
    }
    try {
      final XFile? picked = await _imagePicker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 512,
        maxHeight: 512,
      );
      if (picked == null) return;
      final permanent = await _persistImage(userId, File(picked.path));
      await _saveImagePath(userId, permanent.path);
      if (mounted) setState(() => _profileImage = permanent);
    } catch (e) {
      debugPrint("Image pick error: $e");
      if (mounted) _toast(context, 'Couldn’t set that photo. Try another.');
    }
  }

  Future<void> _removeImage() async {
    final userId = _resolveUserId();
    if (_profileImage != null) {
      try {
        if (await _profileImage!.exists()) await _profileImage!.delete();
      } catch (_) {}
    }
    if (userId != null) await _clearImagePath(userId);
    if (mounted) setState(() => _profileImage = null);
  }

  // ── Share QR (captures the always-mounted target) ──────────────────────────

  Future<void> _handleShare() async {
    String stage = 'initialization';

    try {
      stage = 'finding QR capture boundary';

      final boundaryContext = _shareCaptureKey.currentContext;

      if (boundaryContext == null) {
        throw Exception('QR capture context is null');
      }

      final renderObject = boundaryContext.findRenderObject();

      if (renderObject is! RenderRepaintBoundary) {
        throw Exception('QR capture boundary not found');
      }

      final boundary = renderObject;

      stage = 'waiting for frame rendering';

      await WidgetsBinding.instance.endOfFrame;

      if (!boundary.attached || boundary.size.isEmpty) {
        throw Exception('QR capture boundary is not ready');
      }

      if (boundary.debugNeedsPaint) {
        await Future<void>.delayed(
          const Duration(milliseconds: 100),
        );

        await WidgetsBinding.instance.endOfFrame;
      }

      stage = 'capturing QR image';

      final image = await boundary.toImage(pixelRatio: 3.0);

      ByteData? byteData;

      try {
        byteData = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
      } finally {
        image.dispose();
      }

      if (byteData == null) {
        throw Exception('PNG conversion failed');
      }

      stage = 'creating temporary image file';

      final dir = await getTemporaryDirectory();

      final file = File(
        '${dir.path}/zerobars_qr_share_${DateTime.now().millisecondsSinceEpoch}.png',
      );

      await file.writeAsBytes(
        byteData.buffer.asUint8List(),
        flush: true,
      );

      if (!await file.exists() || await file.length() == 0) {
        throw Exception('QR image file is missing or empty');
      }

      if (!mounted) return;

      stage = 'opening iOS share sheet';

      final size = MediaQuery.of(context).size;

      final result = await Share.shareXFiles(
        [
          XFile(
            file.path,
            mimeType: 'image/png',
            name: 'zerobars_qr.png',
          ),
        ],
        text: 'Scan to pay me on ZeroBars',
        sharePositionOrigin: Rect.fromCenter(
          center: Offset(
            size.width / 2,
            size.height / 2,
          ),
          width: 1,
          height: 1,
        ),
      );

      if (result.status == ShareResultStatus.dismissed) {
        debugPrint('QR share sheet dismissed');
      } else {
        debugPrint('QR sharing completed: ${result.status}');
      }
    } catch (e, stackTrace) {
      debugPrint('QR SHARE FAILED AT: $stage');
      debugPrint('ERROR: $e');
      debugPrintStack(stackTrace: stackTrace);

      if (mounted) {
        _toast(
          context,
          'Couldn’t share your QR code. Try again.',
        );
      }
    }
  }

  // ── Sign out ───────────────────────────────────────────────────────────────

  Future<void> _handleLogout() async {
    final auth = context.read<AuthProvider>();
    final user = auth.user;
    final hasLockedBalance = (user?.wallet?.lockedBalance ?? 0) > 0;

    // Read the queue the same way PendingScreen does so the two always agree.
    final senderId = user?.wallet?.extra['user_id']?.toString() ?? user?.id;
    var pendingCount = 0;
    if (senderId != null) {
      try {
        final data =
        await StorageService.getItem("pending_transactions_$senderId");
        if (data != null) pendingCount = (jsonDecode(data) as List).length;
      } catch (e) {
        debugPrint('PENDING READ ERROR: $e');
      }
    }

    if (hasLockedBalance || pendingCount > 0) {
      if (!mounted) return;
      await _showNotice(
        context,
        title: 'Sync your payments first',
        body:
        'Some offline payments haven’t synced yet, so signing out now could leave them unsent. Your money is safe and still held. Connect to the internet, let them sync, then sign out.',
      );
      return;
    }

    await auth.logout();
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  // ── Offline wallet recharge ────────────────────────────────────────────────

  Future<void> _showOfflineWalletSheet() async {
    final auth = context.read<AuthProvider>();
    final wallet = auth.user?.wallet;
    if (wallet == null) return;

    final z = _zOf(context);
    // The sheet owns (and disposes) its own TextEditingController, so it is
    // never touched while the sheet's close animation is still rebuilding.
    final added = await _showSheet<num>(
      context,
          (_) => _RechargeSheet(
        z: z,
        wallet: wallet,
        onWalletUpdated: auth.setUserWallet,
      ),
    );

    if (added != null && mounted) {
      _toast(context, '${_money(added)} added to your offline wallet.');
    }
  }

  // ── Sheets ─────────────────────────────────────────────────────────────────

  void _openPhotoViewer() {
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.black,
        pageBuilder: (_, __, ___) => _PhotoViewerScreen(image: _profileImage!),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  void _copyToClipboard(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    _toast(context, '$label copied');
  }

  void _showPhotoSheet() {
    final z = _zOf(context);
    _showSheet<void>(context, (sheetContext) {
      Widget option(String label, VoidCallback onTap, {Color? color}) =>
          InkWell(
            onTap: () {
              Navigator.pop(sheetContext);
              onTap();
            },
            child: Container(
              height: 56,
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              alignment: Alignment.centerLeft,
              child: Text(label,
                  style: _ts(17, FontWeight.w500, color ?? z.textPrimary,
                      h: 22)),
            ),
          );

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _grabber(z),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: Text('Profile photo',
                  style: _ts(20, FontWeight.w600, z.textPrimary,
                      h: 26, ls: -0.2)),
            ),
            if (_profileImage != null) option('View photo', _openPhotoViewer),
            option('Choose from gallery',
                    () => _pickImage(ImageSource.gallery)),
            option('Take a photo', () => _pickImage(ImageSource.camera)),
            if (_profileImage != null)
              option('Remove photo', _removeImage, color: z.failed),
            const SizedBox(height: 8),
          ],
        ),
      );
    });
  }

  void _showAccountInfoSheet(String userName, String userEmail, String userId,
      String memberSince) {
    final z = _zOf(context);
    _showSheet<void>(context, (_) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _grabber(z),
              const SizedBox(height: 8),
              Text('Account details',
                  style: _ts(20, FontWeight.w600, z.textPrimary,
                      h: 26, ls: -0.2)),
              const SizedBox(height: 8),
              _ledgerRow(z, 'Name', userName),
              _ledgerRow(z, 'Email', userEmail.isNotEmpty ? userEmail : '—'),
              _ledgerRow(z, 'Wallet ID', userId.isNotEmpty ? userId : '—',
                  mono: true),
              _ledgerRow(z, 'Member since', memberSince, last: true),
            ],
          ),
        ),
      );
    });
  }

  void _openQrScreen(
      String qrValue, String userName, String userId, String initials) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _QrCodeScreen(
          screenshotController: _screenshotController,
          userName: userName,
          userId: userId,
          qrValue: qrValue,
          onShare: _handleShare,
        ),
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  Widget _avatar(_Zb z, String initials, {double size = 72}) {
    return Container(
      width: size,
      height: size,
      decoration:
      BoxDecoration(color: z.actionPrimary, shape: BoxShape.circle),
      clipBehavior: Clip.antiAlias,
      child: _profileImage != null
          ? Image.file(_profileImage!,
          fit: BoxFit.cover, width: size, height: size)
          : Center(
        child: Text(initials,
            // FIX: was always ink, which vanished on the ink avatar
            // in light mode.
            style: _ts(size * 0.32, FontWeight.w600, z.onActionPrimary,
                h: size * 0.4)),
      ),
    );
  }

  Widget _row(_Zb z,
      {required String title,
        String? subtitle,
        VoidCallback? onTap,
        Widget? trailing,
        bool last = false}) {
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          border: last ? null : Border(bottom: BorderSide(color: z.hairline)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: _ts(17, FontWeight.w500, z.textPrimary, h: 22)),
                  if (subtitle != null)
                    Text(subtitle,
                        style: _ts(13, FontWeight.w400, z.textMuted, h: 18)),
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else if (onTap != null)
              Icon(Icons.chevron_right_rounded, color: z.textMuted, size: 24),
          ],
        ),
      ),
    );
  }

  Widget _group_(_Zb z, List<Widget> rows) => Container(
    decoration: BoxDecoration(
      color: z.surface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: z.hairline),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(children: rows),
  );

  Widget _switch(_Zb z, {required bool value, ValueChanged<bool>? onChanged}) =>
      Switch(
        value: value,
        onChanged: onChanged,
        activeColor: z.canvas,
        activeTrackColor: z.actionPrimary,
        inactiveThumbColor: z.textMuted,
        inactiveTrackColor: z.sunken,
        trackOutlineColor: WidgetStatePropertyAll(z.strong),
      );

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final z = _Zb(context.watch<ThemeProvider>().isDark);

    if (!auth.hydrated) {
      return Scaffold(
        backgroundColor: z.canvas,
        body: Center(child: CircularProgressIndicator(color: z.textPrimary)),
      );
    }

    final user = auth.user;
    final userId = user?.id ?? "";
    final userName = user?.name.isNotEmpty == true ? user!.name : "User";
    final userEmail = user?.email ?? "";

    final initials = userName
        .split(" ")
        .where((n) => n.isNotEmpty)
        .map((n) => n[0])
        .join("")
        .toUpperCase();
    final initialsShort =
    initials.length > 2 ? initials.substring(0, 2) : initials;

    final qrValue = jsonEncode({"userId": userId, "receiverName": userName});
    final offlineBalance = user?.wallet?.offlineBalance ?? 0;

    String memberSince = "—";
    final createdAt = user?.extra['created_at'];
    if (createdAt != null) {
      try {
        final date = DateTime.parse(createdAt.toString());
        const months = [
          "Jan", "Feb", "Mar", "Apr", "May", "Jun",
          "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
        ];
        memberSince = "${months[date.month - 1]} ${date.year}";
      } catch (_) {}
    }

    return Scaffold(
      backgroundColor: z.canvas,
      body: Stack(
        children: [
          // Hidden share target. FIX: no Opacity wrapper (a white card at 1%
          // opacity was still visible on the dark canvas). It paints fully,
          // but the opaque cover below hides it.
          Positioned(
            left: 0,
            top: 0,
            child: ExcludeSemantics(
              child: IgnorePointer(
                child: RepaintBoundary(
                  key: _shareCaptureKey,
                  child: Material(
                    color: Colors.white,
                    child: SizedBox(
                      width: 320,
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        color: Colors.white,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: const BoxDecoration(
                                    color: _Zb.ink, shape: BoxShape.circle),
                                clipBehavior: Clip.antiAlias,
                                child: _profileImage != null
                                    ? Image.file(_profileImage!,
                                    fit: BoxFit.cover)
                                    : Center(
                                  child: Text(initialsShort,
                                      style: _ts(14, FontWeight.w600,
                                          Colors.white)),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(userName,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                    _ts(17, FontWeight.w600, _Zb.ink)),
                              ),
                            ]),
                            const SizedBox(height: 16),
                            QrImageView(
                              data: qrValue.isNotEmpty ? qrValue : "empty",
                              size: 220,
                              backgroundColor: Colors.white,
                              eyeStyle: const QrEyeStyle(color: _Zb.ink),
                              dataModuleStyle:
                              const QrDataModuleStyle(color: _Zb.ink),
                            ),
                            const SizedBox(height: 12),
                            Text('Scan to pay me on ZeroBars',
                                style: _ts(13, FontWeight.w400,
                                    const Color(0xFF646C73))),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Opaque cover for the whole screen (including under the status
          // bar). Everything the user sees lives inside it.
          Positioned.fill(
            child: ColoredBox(
              color: z.canvas,
              child: SafeArea(
                child: Column(
                  children: [
                    // Header
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 20, 8),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: 'Back',
                            icon: Icon(Icons.arrow_back_ios_new_rounded,
                                size: 18, color: z.textPrimary),
                            onPressed: () => Navigator.pushReplacement(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => const HomeScreen()),
                            ),
                          ),
                          Expanded(
                            child: Text('Profile',
                                style: _ts(28, FontWeight.w600, z.textPrimary,
                                    h: 32, ls: -0.56)),
                          ),
                        ],
                      ),
                    ),

                    Expanded(
                      child: ListView(
                        // Bottom padding clears the floating bottom nav so
                        // "Account" and "Sign out" can scroll fully into view.
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 120),
                        children: [
                          // Identity
                          Row(
                            children: [
                              Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  Semantics(
                                    button: true,
                                    label: 'Profile photo',
                                    child: GestureDetector(
                                      onTap: _profileImage != null
                                          ? _openPhotoViewer
                                          : _showPhotoSheet,
                                      child: _avatar(z, initialsShort),
                                    ),
                                  ),
                                  Positioned(
                                    right: -4,
                                    bottom: -4,
                                    child: GestureDetector(
                                      onTap: _showPhotoSheet,
                                      child: Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          color: z.surface,
                                          shape: BoxShape.circle,
                                          border: Border.all(color: z.strong),
                                        ),
                                        child: Icon(Icons.edit_outlined,
                                            size: 14, color: z.textPrimary),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(userName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: _ts(20, FontWeight.w600,
                                            z.textPrimary,
                                            h: 26, ls: -0.2)),
                                    if (userEmail.isNotEmpty)
                                      Text(userEmail,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: _ts(15, FontWeight.w400,
                                              z.textSecondary,
                                              h: 22)),
                                    Text('Member since $memberSince',
                                        style: _ts(13, FontWeight.w400,
                                            z.textMuted,
                                            h: 18)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 24),

                          // Wallet ID
                          Container(
                            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                            decoration: BoxDecoration(
                              color: z.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: z.hairline),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                    children: [
                                      Text('Wallet ID',
                                          style: _ts(13, FontWeight.w500,
                                              z.textMuted,
                                              h: 16)),
                                      const SizedBox(height: 2),
                                      Text(userId.isNotEmpty ? userId : '—',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: _ts(15, FontWeight.w400,
                                              z.textPrimary,
                                              h: 20, mono: true)),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Copy wallet ID',
                                  constraints: const BoxConstraints(
                                      minWidth: 48, minHeight: 48),
                                  icon: Icon(Icons.copy_rounded,
                                      size: 20, color: z.textPrimary),
                                  onPressed: userId.isNotEmpty
                                      ? () => _copyToClipboard(
                                      userId, 'Wallet ID')
                                      : null,
                                ),
                                TextButton(
                                  onPressed: userId.isNotEmpty
                                      ? () => _openQrScreen(qrValue, userName,
                                      userId, initialsShort)
                                      : null,
                                  style: TextButton.styleFrom(
                                      minimumSize: const Size(48, 48),
                                      foregroundColor: z.textPrimary),
                                  child: Text('My QR',
                                      style: _ts(15, FontWeight.w600,
                                          z.textPrimary,
                                          h: 20)
                                          .copyWith(
                                          decoration:
                                          TextDecoration.underline)),
                                ),
                              ],
                            ),
                          ),

                          // WALLET
                          const SizedBox(height: 32),
                          _sectionLabel(z, 'WALLET'),
                          const SizedBox(height: 12),
                          _group_(z, [
                            _row(
                              z,
                              title: 'Offline wallet',
                              subtitle: 'Recharge to spend without internet',
                              onTap: _showOfflineWalletSheet,
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(_money(offlineBalance),
                                      style: _ts(15, FontWeight.w500,
                                          z.textSecondary,
                                          h: 20)),
                                  Icon(Icons.chevron_right_rounded,
                                      color: z.textMuted, size: 24),
                                ],
                              ),
                              last: true,
                            ),
                          ]),

                          // SECURITY (FIX: the biometric row was sitting under
                          // APPEARANCE and SECURITY was an empty heading)
                          const SizedBox(height: 32),
                          _sectionLabel(z, 'SECURITY'),
                          const SizedBox(height: 12),
                          _group_(z, [
                            _row(
                              z,
                              title: 'Biometric lock',
                              subtitle: _bioSupported
                                  ? 'Use fingerprint or face to unlock'
                                  : 'Not available on this device',
                              last: true,
                              trailing: _bioBusy
                                  ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: z.textPrimary))
                                  : _switch(
                                z,
                                value: _biometricEnabled,
                                onChanged: _bioSupported
                                    ? _toggleBiometric
                                    : null,
                              ),
                            ),
                          ]),

                          // APPEARANCE
                          const SizedBox(height: 32),
                          _sectionLabel(z, 'APPEARANCE'),
                          const SizedBox(height: 12),
                          _group_(z, [
                            _row(
                              z,
                              title: 'Dark mode',
                              subtitle: z.dark
                                  ? 'Dark appearance is enabled'
                                  : 'Light appearance is enabled',
                              last: true,
                              trailing: _switch(
                                z,
                                value: z.dark,
                                onChanged: (_) =>
                                    context.read<ThemeProvider>().toggle(),
                              ),
                            ),
                          ]),

                          // ACCOUNT
                          const SizedBox(height: 32),
                          _sectionLabel(z, 'ACCOUNT'),
                          const SizedBox(height: 12),
                          _group_(z, [
                            _row(
                              z,
                              title: 'Account details',
                              subtitle: 'Name, email, wallet ID',
                              onTap: () => _showAccountInfoSheet(
                                  userName, userEmail, userId, memberSince),
                              last: true,
                            ),
                          ]),

                          const SizedBox(height: 32),
                          _Btn(
                              z: z,
                              label: 'Sign out',
                              kind: _Kind.destructive,
                              onPressed: _handleLogout),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Offline wallet recharge sheet (owns its controller) ─────────────────────

class _RechargeSheet extends StatefulWidget {
  const _RechargeSheet({
    required this.z,
    required this.wallet,
    required this.onWalletUpdated,
  });
  final _Zb z;
  final Wallet wallet;
  final void Function(Wallet) onWalletUpdated;

  @override
  State<_RechargeSheet> createState() => _RechargeSheetState();
}

class _RechargeSheetState extends State<_RechargeSheet> {
  final TextEditingController _controller = TextEditingController();
  bool _isSubmitting = false;
  String? _error;

  // Recharging moves ONLINE balance into the offline pool. Payments held in
  // the offline queue are already inside the offline pool, so they must not
  // reduce what can be recharged.
  num get _available => widget.wallet.balance < 0 ? 0 : widget.wallet.balance;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = num.tryParse(_controller.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter an amount like 100.');
      return;
    }
    if (amount > _available) {
      setState(() => _error =
      'You only have ${_money(_available)} in your main balance. Enter a smaller amount.');
      return;
    }
    setState(() {
      _isSubmitting = true;
      _error = null;
    });

    // Real server call: main balance debited, offline balance credited
    // atomically, while online.
    final result = await OfflineWalletService.recharge(amount);
    if (!mounted) return;

    if (result["success"] == true) {
      widget.onWalletUpdated(result["wallet"] as Wallet);
      Navigator.pop(context, amount);
    } else {
      setState(() {
        _isSubmitting = false;
        _error =
        '${result["message"]?.toString() ?? 'The recharge didn’t go through.'} Check your balance, then try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final z = widget.z;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, MediaQuery.of(context).viewInsets.bottom + 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _grabber(z),
            const SizedBox(height: 8),
            Text('Offline wallet',
                style: _ts(20, FontWeight.w600, z.textPrimary,
                    h: 26, ls: -0.2)),
            const SizedBox(height: 8),
            Text(
              'Move money from your main balance to spend without internet. It’s taken from your balance right now, so it’s safe even if this phone is lost before you sync.',
              style: _ts(15, FontWeight.w400, z.textSecondary, h: 22),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                  color: z.sunken, borderRadius: BorderRadius.circular(12)),
              child: Column(children: [
                _ledgerRow(z, 'Offline wallet',
                    _money(widget.wallet.offlineBalance)),
                _ledgerRow(z, 'Main balance', _money(_available), last: true),
              ]),
            ),
            const SizedBox(height: 16),
            Text('Amount to recharge',
                style: _ts(13, FontWeight.w500, z.textSecondary, h: 16)),
            const SizedBox(height: 6),
            TextField(
              controller: _controller,
              keyboardType:
              const TextInputType.numberWithOptions(decimal: false),
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              style: _ts(17, FontWeight.w400, z.textPrimary, h: 24),
              cursorColor: z.textPrimary,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                prefixText: '₹ ',
                prefixStyle: _ts(17, FontWeight.w400, z.textMuted, h: 24),
                filled: true,
                fillColor: z.surface,
                contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide:
                  BorderSide(color: _error != null ? z.failed : z.strong),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                      color: _error != null ? z.failed : z.textPrimary,
                      width: 1.5),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.close_rounded, size: 16, color: z.failed),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(_error!,
                        style: _ts(13, FontWeight.w400, z.failed, h: 18)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            // The one money button in this sheet: it moves money.
            _Btn(
              z: z,
              label: _isSubmitting ? 'Recharging' : 'Recharge',
              kind: _Kind.money,
              loading: _isSubmitting,
              onPressed: _isSubmitting ? null : _submit,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Full-screen photo viewer (photo content stays on black) ──────────────────

class _PhotoViewerScreen extends StatelessWidget {
  final File image;
  const _PhotoViewerScreen({required this.image});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Center(
            child: InteractiveViewer(
              minScale: 0.5,
              maxScale: 4.0,
              child: Image.file(image, fit: BoxFit.contain),
            ),
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 4,
            left: 4,
            child: IconButton(
              tooltip: 'Close',
              iconSize: 24,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Receive money (QR)
// ─────────────────────────────────────────────────────────────────────────────

class _QrCodeScreen extends StatelessWidget {
  final ScreenshotController screenshotController;
  final String userName;
  final String userId;
  final String qrValue;
  final VoidCallback onShare;

  const _QrCodeScreen({
    required this.screenshotController,
    required this.userName,
    required this.userId,
    required this.qrValue,
    required this.onShare,
  });

  Future<void> _handleDownload(BuildContext context) async {
    try {
      final imageBytes = await screenshotController.capture();
      if (imageBytes == null) {
        if (context.mounted) _toast(context, 'Couldn’t capture the QR code.');
        return;
      }

      // Must go to the public media store, not the app sandbox.
      final hasAccess = await Gal.hasAccess();
      if (!hasAccess) {
        final granted = await Gal.requestAccess();
        if (!granted) {
          if (context.mounted) {
            _toast(context, 'Allow Photos access to save your QR code.');
          }
          return;
        }
      }

      final tempDir = await getTemporaryDirectory();
      final tempFile = File(
          '${tempDir.path}/zerobars_qr_${DateTime.now().millisecondsSinceEpoch}.png');
      await tempFile.writeAsBytes(imageBytes);
      await Gal.putImage(tempFile.path, album: "ZeroBars");

      if (context.mounted) _toast(context, 'QR code saved to Photos');
    } on GalException catch (e) {
      debugPrint("Gal save error: ${e.type} ${e.platformException}");
      if (context.mounted) {
        _toast(context, 'Couldn’t save to Photos. Try again.');
      }
    } catch (e) {
      debugPrint("Download error: $e");
      if (context.mounted) {
        _toast(context, 'Couldn’t save the QR code. Try again.');
      }
    }
  }

  void _copyId(BuildContext context) {
    Clipboard.setData(ClipboardData(text: userId));
    _toast(context, 'Wallet ID copied');
  }

  @override
  Widget build(BuildContext context) {
    final z = _Zb(context.watch<ThemeProvider>().isDark);

    return Scaffold(
      backgroundColor: z.canvas,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 20, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: Icon(Icons.arrow_back_ios_new_rounded,
                        size: 18, color: z.textPrimary),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Text('Receive money',
                        style: _ts(20, FontWeight.w600, z.textPrimary,
                            h: 26, ls: -0.2)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  children: [
                    Text(userName,
                        textAlign: TextAlign.center,
                        style: _ts(20, FontWeight.w600, z.textPrimary,
                            h: 26, ls: -0.2)),
                    const SizedBox(height: 4),
                    InkWell(
                      onTap: userId.isNotEmpty ? () => _copyId(context) : null,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(userId,
                                  overflow: TextOverflow.ellipsis,
                                  style: _ts(15, FontWeight.w400,
                                      z.textSecondary,
                                      h: 20, mono: true)),
                            ),
                            if (userId.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Icon(Icons.copy_rounded,
                                  size: 16, color: z.textPrimary),
                            ],
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Real data only: no logo overlay on the code. The QR
                    // card stays white in both themes so it scans reliably.
                    Screenshot(
                      controller: screenshotController,
                      child: Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: z.hairline),
                        ),
                        child: QrImageView(
                          data: qrValue.isNotEmpty ? qrValue : "empty",
                          size: 240,
                          backgroundColor: Colors.white,
                          eyeStyle: const QrEyeStyle(color: _Zb.ink),
                          dataModuleStyle:
                          const QrDataModuleStyle(color: _Zb.ink),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Ask the sender to scan this in ZeroBars. Works offline too.',
                      textAlign: TextAlign.center,
                      style: _ts(15, FontWeight.w400, z.textMuted, h: 22),
                    ),
                    const SizedBox(height: 32),
                    _Btn(
                        z: z,
                        label: 'Share QR',
                        kind: _Kind.secondary,
                        onPressed: onShare),
                    const SizedBox(height: 8),
                    _Btn(
                        z: z,
                        label: 'Copy wallet ID',
                        kind: _Kind.primary,
                        onPressed:
                        userId.isNotEmpty ? () => _copyId(context) : null),
                    const SizedBox(height: 8),
                    _Btn(
                        z: z,
                        label: 'Save to Photos',
                        kind: _Kind.tertiary,
                        onPressed: () => _handleDownload(context)),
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