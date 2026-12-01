import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart'; // for openAppSettings()
import 'payment_sheet_screen.dart';

// ── ZB-DS tokens (the scanner is always dark, like pages 27-30) ──
const _ink950 = Color(0xFF0E151C);
const _slabDark = Color(0xFF1A242E);
const _textOnDark = Color(0xFFEEF1EC);
const _mutedOnDark = Color(0xFFB7BFC6);
const _hairlineDark = Color(0xFF26323D);
const _failedDark = Color(0xFFFF8A7A);
const _easeStd = Cubic(0.2, 0, 0, 1);

TextStyle _ts(double size,
    {double? lh,
      FontWeight w = FontWeight.w400,
      Color c = _textOnDark,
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

enum _Phase { scanning, finding, invalid }

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen>
    with SingleTickerProviderStateMixin {
  final MobileScannerController _controller = MobileScannerController();
  final ImagePicker _imagePicker = ImagePicker();
  late final AnimationController _line;

  _Phase _phase = _Phase.scanning;
  bool _torchOn = false;
  bool _handling = false;
  bool _isReadingImage = false;

  @override
  void initState() {
    super.initState();
    _line = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2400))
      ..repeat(reverse: true);
  }

  @override
  void dispose() {
    _line.dispose();
    _controller.dispose();
    super.dispose();
  }

  // A ZeroBars code is either JSON with a userId, or a bare wallet/user ID.
  // Anything with spaces or a URL is not ours.
  bool _looksLikeId(String s) =>
      s.isNotEmpty && s.length <= 64 && !s.contains(RegExp(r'\s')) && !s.contains('://');

  Future<void> _handleBarcodeScanned(BarcodeCapture capture) async {
    if (_handling) return;
    final barcodes = capture.barcodes;
    if (barcodes.isEmpty) return;
    final data = barcodes.first.rawValue;
    if (data == null || data.trim().isEmpty) return;

    _handling = true;
    setState(() => _phase = _Phase.finding);

    String? receiverId;
    String? receiverName;
    String? receiverPhone;

    try {
      final parsed = Map<String, dynamic>.from(jsonDecode(data));
      receiverId = parsed["userId"]?.toString();
      receiverName = parsed["receiverName"]?.toString();
      receiverPhone = parsed["receiverPhone"]?.toString();
    } catch (_) {
      final raw = data.trim();
      receiverId = _looksLikeId(raw) ? raw : null;
    }

    if (receiverId == null || receiverId.isEmpty) {
      if (!mounted) return;
      setState(() => _phase = _Phase.invalid);
      HapticFeedback.heavyImpact(); // failed → error haptic
      // Keep scanning: allow the next code after a short beat.
      await Future.delayed(const Duration(milliseconds: 1200));
      _handling = false;
      return;
    }

    // QR already contains the receiver identity. No internet needed.
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentSheetScreen(
          receiverId: receiverId!,
          receiverName: receiverName ?? "ZeroBars User",
          receiverPhone: receiverPhone ?? "",
        ),
      ),
    );
  }

  Future<void> _pickFromGallery() async {
    try {
      final XFile? picked =
      await _imagePicker.pickImage(source: ImageSource.gallery);
      if (picked == null) return;

      setState(() {
        _isReadingImage = true;
        _phase = _Phase.finding;
      });

      final BarcodeCapture? capture =
      await _controller.analyzeImage(picked.path);
      if (!mounted) return;
      setState(() => _isReadingImage = false);

      if (capture == null || capture.barcodes.isEmpty) {
        setState(() => _phase = _Phase.invalid);
        return;
      }
      _handleBarcodeScanned(capture);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isReadingImage = false;
          _phase = _Phase.invalid;
        });
      }
    }
  }

  void _toggleTorch() {
    _controller.toggleTorch();
    setState(() => _torchOn = !_torchOn);
  }

  // ── Enter wallet ID instead ─────────────────────────────────────
  Future<void> _enterWalletId() async {
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _slabDark,
      elevation: 0,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => const _WalletIdSheet(),
    );
    if (id == null || id.isEmpty || !mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => PaymentSheetScreen(
          receiverId: id,
          receiverName: "ZeroBars User",
          receiverPhone: "",
        ),
      ),
    );
  }

  // ── Build ───────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _ink950,
        body: Stack(
          children: [
            // Camera. Permission denied → the "Camera access is off" screen.
            Positioned.fill(
              child: MobileScanner(
                controller: _controller,
                onDetect: _handleBarcodeScanned,
                errorBuilder: (context, error, child) {
                  final denied =
                      error.errorCode == MobileScannerErrorCode.permissionDenied;
                  return _CameraOff(
                    denied: denied,
                    onSettings: openAppSettings,
                    onWalletId: _enterWalletId,
                  );
                },
              ),
            ),

            // Flat scrim with a cut-out viewfinder (no gradient, no blur).
            Positioned.fill(child: IgnorePointer(child: _viewfinder(context))),

            // Top bar: close + flash
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Row(
                  children: [
                    _iconBtn(Icons.close_rounded, 'Close',
                            () => Navigator.of(context).maybePop()),
                    const Spacer(),
                    _iconBtn(
                      _torchOn
                          ? Icons.flash_on_rounded
                          : Icons.flash_off_rounded,
                      _torchOn ? 'Turn flash off' : 'Turn flash on',
                      _toggleTorch,
                    ),
                  ],
                ),
              ),
            ),

            // Bottom: message + links
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _message(),
                      const SizedBox(height: 8),
                      _link('Select QR from gallery',
                          _isReadingImage ? null : _pickFromGallery,
                          dim: true),
                      _link('Enter wallet ID instead', _enterWalletId),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _iconBtn(IconData icon, String label, VoidCallback onTap) => Semantics(
    button: true,
    label: label,
    child: InkResponse(
      radius: 28,
      onTap: onTap,
      child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(icon, size: 24, color: _textOnDark)),
    ),
  );

  Widget _link(String text, VoidCallback? onTap, {bool dim = false}) {
    final color = dim ? _mutedOnDark : _textOnDark;
    return Semantics(
      button: true,
      label: text,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          child: Container(
            padding: const EdgeInsets.only(bottom: 1),
            decoration: BoxDecoration(
                border: Border(
                    bottom: BorderSide(
                        color: onTap == null ? _hairlineDark : const Color(0xFF3A4653)))),
            child: Text(text,
                style: _ts(15,
                    w: FontWeight.w600,
                    c: onTap == null ? const Color(0xFF8E979F) : color)),
          ),
        ),
      ),
    );
  }

  Widget _message() {
    switch (_phase) {
      case _Phase.invalid:
        return Semantics(
          liveRegion: true,
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.cancel_rounded,
                      size: 20, color: _textOnDark),
                  const SizedBox(width: 8),
                  Text('This isn’t a ZeroBars code',
                      style: _ts(17, lh: 24, w: FontWeight.w600)),
                ],
              ),
              const SizedBox(height: 4),
              Text('Keep scanning, or enter the wallet ID.',
                  textAlign: TextAlign.center,
                  style: _ts(15, lh: 22, c: _mutedOnDark)),
            ],
          ),
        );
      case _Phase.finding:
        return Text('Hold steady', style: _ts(17, lh: 24));
      case _Phase.scanning:
        return Text('Point at a ZeroBars QR', style: _ts(17, lh: 24));
    }
  }

  Widget _viewfinder(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    return LayoutBuilder(builder: (context, c) {
      const side = 260.0;
      final rect = Rect.fromCenter(
        center: Offset(c.maxWidth / 2, c.maxHeight * 0.42),
        width: side,
        height: side,
      );
      return Stack(
        children: [
          CustomPaint(size: Size(c.maxWidth, c.maxHeight), painter: _ScrimPainter(rect)),
          Positioned.fromRect(
            rect: rect,
            child: _phase == _Phase.finding
            // Page 28: solid light square with the status word.
                ? Container(
              color: Colors.white,
              alignment: Alignment.center,
              child: Text('Finding recipient…',
                  style: _ts(17, w: FontWeight.w600, c: _ink950)),
            )
                : Stack(
              children: [
                CustomPaint(
                    size: const Size(side, side),
                    painter: _CornersPainter()),
                if (_phase == _Phase.scanning)
                  AnimatedBuilder(
                    animation: _line,
                    builder: (_, __) {
                      final t = reduce
                          ? 0.0
                          : _easeStd.transform(_line.value);
                      return Positioned(
                        left: 20,
                        right: 20,
                        top: 20 + t * (side - 40),
                        child: Container(
                            height: 2,
                            color: const Color(0xFFE2E4DE)),
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      );
    });
  }
}

// ══════════════════════════════════════════════════════════════════
//  Camera access is off (page 30)
// ══════════════════════════════════════════════════════════════════
class _CameraOff extends StatelessWidget {
  final bool denied;
  final VoidCallback onSettings;
  final VoidCallback onWalletId;
  const _CameraOff(
      {required this.denied,
        required this.onSettings,
        required this.onWalletId});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _ink950,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Spacer(flex: 3),
            Text(denied ? 'Camera access is off' : 'Camera isn’t available',
                style: _ts(28, lh: 32, w: FontWeight.w600, ls: -0.02)),
            const SizedBox(height: 12),
            Text(
              denied
                  ? 'Turn on the camera in Settings to scan a ZeroBars QR. You can still pay by entering a wallet ID.'
                  : 'We couldn’t start the camera. You can still pay by entering a wallet ID.',
              style: _ts(17, lh: 24, c: _mutedOnDark),
            ),
            const Spacer(flex: 4),
            if (denied)
              Material(
                color: _textOnDark,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: onSettings,
                  child: SizedBox(
                    height: 52,
                    width: double.infinity,
                    child: Center(
                        child: Text('Open settings',
                            style: _ts(17, w: FontWeight.w600, c: _ink950))),
                  ),
                ),
              ),
            const SizedBox(height: 4),
            InkWell(
              onTap: onWalletId,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                width: double.infinity,
                alignment: Alignment.center,
                child: Container(
                  padding: const EdgeInsets.only(bottom: 1),
                  decoration: const BoxDecoration(
                      border: Border(
                          bottom: BorderSide(color: Color(0xFF3A4653)))),
                  child: Text('Enter wallet ID instead',
                      style: _ts(15, w: FontWeight.w600)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Wallet ID sheet
// ══════════════════════════════════════════════════════════════════
class _WalletIdSheet extends StatefulWidget {
  const _WalletIdSheet();

  @override
  State<_WalletIdSheet> createState() => _WalletIdSheetState();
}

class _WalletIdSheetState extends State<_WalletIdSheet> {
  final _c = TextEditingController();
  final _f = FocusNode();
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    _f.dispose();
    super.dispose();
  }

  void _submit() {
    final v = _c.text.trim();
    if (v.isEmpty) {
      setState(() => _error = 'Enter the wallet ID.');
      return;
    }
    if (v.contains(RegExp(r'\s'))) {
      setState(() => _error = 'Remove the spaces from the wallet ID.');
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                      color: const Color(0xFF3A4653),
                      borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 16),
              Text('Enter wallet ID',
                  style: _ts(28, lh: 32, w: FontWeight.w600, ls: -0.02)),
              const SizedBox(height: 16),
              Text('Wallet ID',
                  style: _ts(13, lh: 16, w: FontWeight.w500, c: _mutedOnDark)),
              const SizedBox(height: 6),
              SizedBox(
                height: 56,
                child: TextField(
                  controller: _c,
                  focusNode: _f,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  cursorColor: _textOnDark,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  onSubmitted: (_) => _submit(),
                  style: TextStyle(
                    fontFamily: 'GeistMono',
                    fontFamilyFallback: const ['RobotoMono', 'monospace'],
                    fontSize: 15,
                    color: _textOnDark,
                  ),
                  decoration: InputDecoration(
                    hintText: 'zb.name',
                    hintStyle: const TextStyle(color: Color(0xFF8E979F)),
                    filled: true,
                    fillColor: _ink950,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                          color: _error != null ? _failedDark : _hairlineDark),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                          color: _error != null ? _failedDark : _textOnDark,
                          width: 1.5),
                    ),
                  ),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.close_rounded,
                          size: 16, color: _failedDark),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(_error!,
                              style: _ts(15, lh: 22, c: _failedDark))),
                    ],
                  ),
                ),
              const SizedBox(height: 20),
              Material(
                color: _textOnDark,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _submit,
                  child: SizedBox(
                    height: 52,
                    width: double.infinity,
                    child: Center(
                        child: Text('Continue',
                            style: _ts(17, w: FontWeight.w600, c: _ink950))),
                  ),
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
//  Painters
// ══════════════════════════════════════════════════════════════════
class _ScrimPainter extends CustomPainter {
  final Rect hole;
  const _ScrimPainter(this.hole);

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRect(Offset.zero & size)
      ..addRect(hole)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(path, Paint()..color = _ink950.withOpacity(0.78));
  }

  @override
  bool shouldRepaint(_ScrimPainter o) => o.hole != hole;
}

/// Square-cornered L brackets, flat white (page 27).
class _CornersPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.butt;
    const len = 28.0;
    final w = size.width, h = size.height;
    canvas.drawPath(
        Path()
          ..moveTo(2, len)
          ..lineTo(2, 2)
          ..lineTo(len, 2),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(w - len, 2)
          ..lineTo(w - 2, 2)
          ..lineTo(w - 2, len),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(2, h - len)
          ..lineTo(2, h - 2)
          ..lineTo(len, h - 2),
        p);
    canvas.drawPath(
        Path()
          ..moveTo(w - len, h - 2)
          ..lineTo(w - 2, h - 2)
          ..lineTo(w - 2, h - len),
        p);
  }

  @override
  bool shouldRepaint(_CornersPainter o) => false;
}