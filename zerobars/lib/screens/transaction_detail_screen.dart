import 'dart:async';
import 'dart:ui' as ui;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../providers/theme_provider.dart';
import '../models/wallet_transaction.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars tokens (ZB-DS v1.0). Same set as the other restyled screens.
// ─────────────────────────────────────────────────────────────────────────────
class _Zb {
  const _Zb(this.dark);
  final bool dark;

  static const ink = Color(0xFF0E151C);

  Color get canvas => dark ? const Color(0xFF0B1117) : const Color(0xFFF5F6F2);
  Color get surface => dark ? const Color(0xFF121A22) : const Color(0xFFFFFFFF);
  Color get textPrimary =>
      dark ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);
  Color get textSecondary =>
      dark ? const Color(0xFFB7BFC6) : const Color(0xFF3A4653);
  Color get textMuted =>
      dark ? const Color(0xFF8E979F) : const Color(0xFF646C73);
  Color get hairline =>
      dark ? const Color(0xFF26323D) : const Color(0xFFE2E4DE);
  Color get strong => dark ? const Color(0xFF3A4653) : const Color(0xFFC9CDC4);
  Color get settled => dark ? const Color(0xFF6FD39B) : const Color(0xFF1E7046);
  Color get pending => dark ? const Color(0xFFF2B84B) : const Color(0xFF9A5B00);
  Color get syncing => dark ? const Color(0xFF8FB2FF) : const Color(0xFF2152B8);
  Color get failed => dark ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get offline => dark ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      dark ? const Color(0x24A9B9C7) : const Color(0xFFE5EBF0);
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

// Six-state vocabulary. Only `settled` may read as done/paid.
enum _Stage { saved, waiting, syncing, processing, settled, failed }

_Stage _stageOf(String raw) {
  final s = raw.toUpperCase();
  if (s.contains('FAIL') || s.contains('REJECT')) return _Stage.failed;
  if (s == 'COMPLETED' ||
      s == 'SETTLED' ||
      s == 'SUCCESS' ||
      s == 'SUCCESSFUL' ||
      s == 'COMPLETE') {
    return _Stage.settled;
  }
  if (s.contains('SYNCING')) return _Stage.syncing;
  if (s.contains('LOCAL') || s.contains('CREATED')) return _Stage.saved;
  if (s.contains('PENDING')) return _Stage.waiting;
  // Empty or unrecognised: never borrow the success state.
  return _Stage.processing;
}

String _stageLabel(_Stage s) => switch (s) {
  _Stage.saved => 'Saved on phone',
  _Stage.waiting => 'Waiting to sync',
  _Stage.syncing => 'Syncing',
  _Stage.processing => 'Processing',
  _Stage.settled => 'Settled',
  _Stage.failed => 'Failed',
};

Color _stageColor(_Zb z, _Stage s) => switch (s) {
  _Stage.saved || _Stage.waiting => z.pending,
  _Stage.syncing || _Stage.processing => z.syncing,
  _Stage.settled => z.settled,
  _Stage.failed => z.failed,
};

IconData _stageGlyph(_Stage s) => switch (s) {
  _Stage.settled => Icons.check_circle_rounded,
  _Stage.failed => Icons.cancel_rounded,
  _Stage.syncing || _Stage.processing => Icons.autorenew_rounded,
  _ => Icons.timelapse_rounded,
};

class _HatchPainter extends CustomPainter {
  _HatchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    canvas.clipRect(Offset.zero & size);
    for (double x = -size.height; x < size.width; x += 7) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
  }

  @override
  bool shouldRepaint(covariant _HatchPainter old) => old.color != color;
}

class TransactionDetailScreen extends StatefulWidget {
  final WalletTransaction tx;
  final bool isReceived;
  final String personName;
  final String personPhone;

  const TransactionDetailScreen({
    super.key,
    required this.tx,
    required this.isReceived,
    required this.personName,
    required this.personPhone,
  });

  @override
  State<TransactionDetailScreen> createState() =>
      _TransactionDetailScreenState();
}

class _TransactionDetailScreenState extends State<TransactionDetailScreen> {
  bool _online = true;
  StreamSubscription<List<ConnectivityResult>>? _connSub;

  @override
  void initState() {
    super.initState();
    Connectivity().checkConnectivity().then((r) {
      if (mounted) setState(() => _online = r.any((x) => x != ConnectivityResult.none));
    });
    _connSub = Connectivity().onConnectivityChanged.listen((r) {
      if (mounted) setState(() => _online = r.any((x) => x != ConnectivityResult.none));
    });
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }

  // ── Formatting ─────────────────────────────────────────────────────────────

  String _formatDate(DateTime d) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final hour = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final minute = d.minute.toString().padLeft(2, '0');
    final ampm = d.hour >= 12 ? 'PM' : 'AM';
    return '${d.day} ${months[d.month - 1]} ${d.year}, '
        '${hour.toString().padLeft(2, '0')}:$minute $ampm';
  }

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

  // IDs truncate in the middle; full value is copied.
  String _mid(String id) => id.length <= 14
      ? id
      : '${id.substring(0, 6)}…${id.substring(id.length - 4)}';

  String _displayPhone() {
    if (widget.personPhone.isNotEmpty) return widget.personPhone;
    final tx = widget.tx;
    final fromExtra = widget.isReceived
        ? (tx.extra['sender_phone'] ?? tx.extra['senderPhone'])
        : (tx.extra['receiver_phone'] ?? tx.extra['receiverPhone']);
    return fromExtra?.toString() ?? '';
  }

  void _copy(String value, String label) {
    Clipboard.setData(ClipboardData(text: value));
    final z = _Zb(context.read<ThemeProvider>().isDark);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('$label copied',
            style: _ts(15, FontWeight.w500, const Color(0xFFEEF1EC), h: 22)),
        backgroundColor: z.toastBg,
        behavior: SnackBarBehavior.floating,
        elevation: 0,
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        duration: const Duration(seconds: 2),
      ));
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final z = _Zb(context.watch<ThemeProvider>().isDark);
    final tx = widget.tx;
    final stage = _stageOf(tx.status);
    final phone = _displayPhone();
    final note = (tx.extra['note'] ?? '').toString();
    final nonce = (tx.extra['nonce'] ?? '').toString();
    final held = stage != _Stage.settled && stage != _Stage.failed;

    return Scaffold(
      backgroundColor: z.canvas,
      body: SafeArea(
        child: Column(
          children: [
            _header(z),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _amount(z, stage, held),
                    const SizedBox(height: 8),
                    _statusLine(z, stage),
                    if (tx.isOffline) ...[
                      const SizedBox(height: 24),
                      _timeline(z, stage),
                    ],
                    const SizedBox(height: 24),
                    Container(height: 2, color: z.textPrimary),
                    _row(z, 'From',
                        widget.isReceived ? widget.personName : 'You'),
                    _row(z, 'To',
                        widget.isReceived ? 'You' : widget.personName),
                    if (phone.isNotEmpty) _row(z, 'Mobile', phone, mono: true),
                    _row(z, 'Mode', tx.isOffline ? 'Offline' : 'Online'),
                    _row(z, 'Reference', _mid(tx.id),
                        mono: true,
                        onCopy: () => _copy(tx.id, 'Reference'),
                        copyValue: tx.id),
                    _row(z, 'Date & time', _formatDate(tx.createdAt)),
                    if (note.isNotEmpty) _row(z, 'Note', note),
                    if (nonce.isNotEmpty)
                      _row(z, 'Nonce', _mid(nonce),
                          mono: true,
                          onCopy: () => _copy(nonce, 'Nonce'),
                          copyValue: nonce),
                    if (stage == _Stage.failed) ...[
                      const SizedBox(height: 16),
                      _failedNote(z),
                    ],
                    if (held) ...[
                      const SizedBox(height: 24),
                      Text(
                        'Payments may take up to 3 working days to reflect.',
                        style: _ts(13, FontWeight.w400, z.textMuted, h: 18),
                      ),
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
            onPressed: () => Navigator.pop(context),
          ),
          Expanded(
            child: Text('Payment',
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

  // amount.xl: ₹ at 0.62em top-aligned, paise muted, never truncated.
  // Hatched underline while held; struck through if failed.
  Widget _amount(_Zb z, _Stage stage, bool held) {
    const size = 56.0;
    final v = widget.tx.amount.toDouble();
    final whole = (v - v.truncateToDouble()).abs() < 0.005;
    final parts = (whole ? v.truncate().toString() : v.toStringAsFixed(2))
        .split('.');
    final intPart = _group(parts[0]);
    final frac = parts.length > 1 ? '.${parts[1]}' : '';
    final failed = stage == _Stage.failed;
    final main = failed ? z.textMuted : z.textPrimary;
    final deco = failed ? TextDecoration.lineThrough : null;

    Widget amountRow = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6, right: 2),
          child: Text('₹',
              style: _ts(size * 0.62, FontWeight.w600, main, h: size)
                  .copyWith(decoration: deco)),
        ),
        Text.rich(TextSpan(children: [
          TextSpan(
              text: intPart,
              style: _ts(size, FontWeight.w600, main,
                  h: size, ls: size * -0.04)
                  .copyWith(decoration: deco)),
          if (frac.isNotEmpty)
            TextSpan(
                text: frac,
                style: _ts(size, FontWeight.w600, z.textMuted,
                    h: size, ls: size * -0.04)
                    .copyWith(decoration: deco)),
        ])),
      ],
    );

    if (held) {
      amountRow = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          amountRow,
          const SizedBox(height: 4),
          SizedBox(
              height: 3,
              width: double.infinity,
              child: CustomPaint(painter: _HatchPainter(z.pending))),
        ],
      );
    }

    return Semantics(
      label:
      '${widget.isReceived ? 'Received' : 'Sent'} $intPart$frac rupees',
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: amountRow,
      ),
    );
  }

  Widget _statusLine(_Zb z, _Stage stage) {
    final color = _stageColor(z, stage);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          '${widget.isReceived ? 'from' : 'to'} ${widget.personName} · ',
          style: _ts(17, FontWeight.w400, z.textSecondary, h: 24),
        ),
        Icon(_stageGlyph(stage), size: 18, color: color),
        const SizedBox(width: 4),
        Text(_stageLabel(stage),
            style: _ts(17, FontWeight.w600, color, h: 24)),
      ],
    );
  }

  // Offline payments only: the journey to Settled, never ahead of the server.
  Widget _timeline(_Zb z, _Stage stage) {
    final created = _formatDate(widget.tx.createdAt);

    // current index along: Saved, Synced, Processing, Settled
    final cur = switch (stage) {
      _Stage.saved || _Stage.waiting => 0,
      _Stage.syncing => 1,
      _Stage.processing => 2,
      _Stage.settled => 4, // all done
      _Stage.failed => 1,
    };

    final steps = <_Step>[
      _Step('Saved on your phone', cur > 0 ? created : (stage == _Stage.waiting ? 'Waiting to sync' : 'Now'),
          cur > 0 ? _S.done : _S.current),
      _Step('Synced', cur > 1 ? null : (cur == 1 && stage != _Stage.failed ? 'Now' : 'Not yet'),
          cur > 1 ? _S.done : (cur == 1 && stage != _Stage.failed ? _S.current : _S.todo)),
      _Step('Processing', cur > 2 ? null : (cur == 2 ? 'Now' : 'Not yet'),
          cur > 2 ? _S.done : (cur == 2 ? _S.current : _S.todo)),
      if (stage == _Stage.failed)
        _Step('Failed', 'Didn’t go through', _S.failed)
      else
        _Step('Settled', cur > 3 ? null : 'Not yet', cur > 3 ? _S.done : _S.todo),
    ];

    return Column(
      children: [
        for (var i = 0; i < steps.length; i++)
          _timelineRow(z, steps[i], last: i == steps.length - 1),
      ],
    );
  }

  Widget _timelineRow(_Zb z, _Step s, {required bool last}) {
    Widget dot;
    switch (s.state) {
      case _S.done:
        dot = Icon(Icons.check_circle_rounded, size: 20, color: z.settled);
      case _S.current:
        dot = Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: z.syncing, width: 2),
          ),
        );
      case _S.failed:
        dot = Icon(Icons.cancel_rounded, size: 20, color: z.failed);
      case _S.todo:
        dot = Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: z.strong, width: 1.5),
          ),
        );
    }

    final titleColor = switch (s.state) {
      _S.todo => z.textMuted,
      _S.failed => z.failed,
      _ => z.textPrimary,
    };

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 24,
            child: Column(
              children: [
                dot,
                if (!last)
                  Expanded(
                      child: Container(width: 2, color: z.hairline)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.title,
                      style: _ts(
                          17,
                          s.state == _S.current
                              ? FontWeight.w600
                              : FontWeight.w400,
                          titleColor,
                          h: 22)),
                  if (s.subtitle != null)
                    Text(s.subtitle!,
                        style: _ts(13, FontWeight.w400, z.textMuted, h: 18)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(_Zb z, String label, String value,
      {bool mono = false, VoidCallback? onCopy, String? copyValue}) {
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: z.hairline)),
      ),
      child: Row(
        children: [
          Text(label, style: _ts(15, FontWeight.w400, z.textMuted, h: 22)),
          const SizedBox(width: 16),
          Expanded(
            child: GestureDetector(
              onLongPress: copyValue == null ? null : onCopy,
              child: Text(value,
                  textAlign: TextAlign.right,
                  style: mono
                      ? _ts(15, FontWeight.w400, z.textPrimary,
                      h: 20, mono: true)
                      : _ts(17, FontWeight.w600, z.textPrimary, h: 22)),
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: 'Copy $label',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: Icon(Icons.copy_rounded, size: 20, color: z.textPrimary),
              onPressed: onCopy,
            ),
        ],
      ),
    );
  }

  // P6: what happened · my money · what to do. We only state what we know.
  // TODO(engine): add the failure reason and "money returned" once the
  // transaction model exposes them.
  Widget _failedNote(_Zb z) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: z.dark ? const Color(0x29FF8A7A) : const Color(0xFFFBE5E2),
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
                  text: 'This payment didn’t go through. ',
                  style: _ts(15, FontWeight.w600, z.failed, h: 22)),
              TextSpan(
                  text:
                  'Check your balance and the reference above before sending again. If it looks wrong, contact support.',
                  style: _ts(15, FontWeight.w400, z.textSecondary, h: 22)),
            ])),
          ),
        ],
      ),
    );
  }
}

enum _S { done, current, todo, failed }

class _Step {
  const _Step(this.title, this.subtitle, this.state);
  final String title;
  final String? subtitle;
  final _S state;
}