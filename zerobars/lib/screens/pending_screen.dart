import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../models/transaction.dart';
import '../services/storage_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ZeroBars tokens (ZB-DS v1.0). Same set as payment_sheet_screen.dart: move
// both copies into one shared zb_tokens.dart when you have a moment.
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
  Color get ruleInk => dark ? const Color(0xFF3A4653) : const Color(0xFF0E151C);
  Color get failed => dark ? const Color(0xFFFF8A7A) : const Color(0xFFB42318);
  Color get pending => dark ? const Color(0xFFF2B84B) : const Color(0xFF9A5B00);
  Color get syncing => dark ? const Color(0xFF8FB2FF) : const Color(0xFF2152B8);
  Color get offline => dark ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      dark ? const Color(0x24A9B9C7) : const Color(0xFFE5EBF0);
}

// The six money states. Only `settled` may say Paid/Received; this screen never
// shows it (settled payments leave the queue).
enum _Stage { saved, waiting, syncing, processing, failed }

_Stage _stageOf(String raw) {
  final s = raw.toUpperCase();
  if (s.contains('FAIL') || s.contains('REJECT')) return _Stage.failed;
  if (s.contains('ACCEPT') || s.contains('PROCESS')) return _Stage.processing;
  if (s.contains('SYNCING')) return _Stage.syncing;
  if (s.contains('LOCAL') || s.contains('CREATED')) return _Stage.saved;
  return _Stage.waiting; // PENDING_SYNC and anything unknown
}

String _stageLabel(_Stage s) => switch (s) {
  _Stage.saved => 'Saved on phone',
  _Stage.waiting => 'Waiting to sync',
  _Stage.syncing => 'Syncing',
  _Stage.processing => 'Processing',
  _Stage.failed => 'Failed',
};

Color _stageColor(_Zb z, _Stage s) => switch (s) {
  _Stage.saved || _Stage.waiting => z.pending,
  _Stage.syncing || _Stage.processing => z.syncing,
  _Stage.failed => z.failed,
};

// Diagonal hatch = "held, not spendable".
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

// Settlement ring: fills only as far as the truth.
class _RingPainter extends CustomPainter {
  _RingPainter(this.track, this.color, this.fraction, this.dashed);
  final Color track;
  final Color color;
  final double fraction;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final r = (size.width - 4) / 2;
    final c = size.center(Offset.zero);
    final rect = Rect.fromCircle(center: c, radius: r);
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = track;
    if (dashed) {
      const n = 14;
      for (var i = 0; i < n; i++) {
        canvas.drawArc(rect, i * 2 * math.pi / n, math.pi / n * 0.9, false,
            trackPaint);
      }
    } else {
      canvas.drawCircle(c, r, trackPaint);
    }
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.butt
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter o) =>
      o.fraction != fraction || o.color != color || o.track != track;
}

class PendingScreen extends StatefulWidget {
  /// Hook this to your sync engine. The button stays disabled when null.
  final Future<void> Function()? onSyncNow;

  const PendingScreen({super.key, this.onSyncNow});

  @override
  State<PendingScreen> createState() => _PendingScreenState();
}

class _PendingScreenState extends State<PendingScreen> {
  List<OfflineTransaction> _transactions = [];
  bool _loading = true;
  bool _online = true;
  bool _syncing = false;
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
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadTransactions());
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }

  Future<void> _loadTransactions() async {
    try {
      final auth = context.read<AuthProvider>();
      final user = auth.user;
      if (user == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final senderId = user.wallet?.extra['user_id']?.toString() ?? user.id;
      final storageKey = "pending_transactions_$senderId";
      debugPrint("PENDING STORAGE KEY: $storageKey");
      final data = await StorageService.getItem(storageKey);
      final List<dynamic> raw = data != null ? jsonDecode(data) : [];
      if (!mounted) return;
      setState(() {
        _transactions = raw
            .map((e) =>
            OfflineTransaction.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        _loading = false;
      });
    } catch (error) {
      debugPrint("LOAD TX ERROR: $error");
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _syncNow() async {
    if (_syncing || widget.onSyncNow == null) return;
    setState(() => _syncing = true);
    try {
      await widget.onSyncNow!();
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
        _loadTransactions();
      }
    }
  }

  // ── Formatting ─────────────────────────────────────────────────────────────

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

  // Paise only when non-zero.
  String _fmt(num v) {
    final d = v.toDouble();
    if ((d - d.truncateToDouble()).abs() < 0.005) {
      return _group(d.truncate().toString());
    }
    final s = d.toStringAsFixed(2).split('.');
    return '${_group(s[0])}.${s[1]}';
  }

  // IDs truncate in the middle.
  String _mid(String id) =>
      id.length <= 11 ? id : '${id.substring(0, 4)}…${id.substring(id.length - 4)}';

  TextStyle _t(double size, FontWeight w, Color color,
      {double? height, double ls = 0, bool mono = false}) =>
      TextStyle(
        fontFamily: mono ? 'GeistMono' : 'Geist',
        fontFamilyFallback: const ['Inter', 'Roboto'],
        fontSize: size,
        fontWeight: w,
        color: color,
        height: height != null ? height / size : null,
        letterSpacing: ls,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final z = _Zb(context.watch<ThemeProvider>().isDark);

    final failed =
    _transactions.where((t) => _stageOf(t.status) == _Stage.failed).toList();
    final waiting =
    _transactions.where((t) => _stageOf(t.status) != _Stage.failed).toList();
    // Failed amounts are released, never counted as held.
    final held = waiting.fold<num>(0, (s, t) => s + t.amount);

    return Scaffold(
      backgroundColor: z.canvas,
      body: SafeArea(
        child: Column(
          children: [
            _header(z),
            Expanded(
              child: RefreshIndicator(
                color: z.textPrimary,
                backgroundColor: z.surface,
                onRefresh: _loadTransactions,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    if (_loading)
                      _skeleton(z)
                    else if (_transactions.isEmpty)
                      _empty(z)
                    else ...[
                        if (waiting.isNotEmpty) _heldBlock(z, waiting.length, held),
                        if (waiting.isNotEmpty) ...[
                          const SizedBox(height: 32),
                          _sectionLabel(z, 'WAITING · ${waiting.length}', z.textMuted),
                          const SizedBox(height: 12),
                          _group_(z, waiting),
                        ],
                        if (failed.isNotEmpty) ...[
                          const SizedBox(height: 32),
                          _sectionLabel(
                              z, 'NEEDS ATTENTION · ${failed.length}', z.failed),
                          const SizedBox(height: 12),
                          ...failed.map((t) => _failedCard(z, t)),
                        ],
                      ],
                  ],
                ),
              ),
            ),
            _syncFooter(z),
          ],
        ),
      ),
    );
  }

  Widget _header(_Zb z) {
    final canPop = Navigator.of(context).canPop();
    return Padding(
      padding: EdgeInsets.fromLTRB(canPop ? 8 : 20, 8, 20, 8),
      child: Row(
        children: [
          if (canPop)
            IconButton(
              tooltip: 'Back',
              icon: Icon(Icons.arrow_back_ios_new_rounded,
                  size: 18, color: z.textPrimary),
              onPressed: () => Navigator.pop(context),
            ),
          Expanded(
            child: Text('Pending',
                style: _t(28, FontWeight.w600, z.textPrimary,
                    height: 32, ls: -0.56)),
          ),
          _pill(z),
        ],
      ),
    );
  }

  Widget _pill(_Zb z) {
    final off = !_online;
    final color = off ? z.offline : z.textPrimary;
    return Container(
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
            color: color),
        const SizedBox(width: 6),
        Text(off ? 'Offline' : 'Online',
            style: _t(13, FontWeight.w500, color, height: 16)),
      ]),
    );
  }

  Widget _sectionLabel(_Zb z, String text, Color color) => Text(text,
      style: _t(11, FontWeight.w600, color,
          height: 14, ls: 1.3, mono: true));

  // Held total: ledger header, hatched underline, explanation, hard ink rule.
  Widget _heldBlock(_Zb z, int count, num held) {
    final text = _fmt(held);
    final dot = text.indexOf('.');
    final intPart = dot == -1 ? text : text.substring(0, dot);
    final frac = dot == -1 ? '' : text.substring(dot);
    const size = 56.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(
            z, 'HELD FOR $count PAYMENT${count == 1 ? '' : 'S'}', z.textMuted),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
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
                            height: size, ls: size * -0.04)),
                    if (frac.isNotEmpty)
                      TextSpan(
                          text: frac,
                          style: _t(size, FontWeight.w600, z.textMuted,
                              height: size, ls: size * -0.04)),
                  ])),
                ],
              ),
              const SizedBox(height: 4),
              SizedBox(
                  height: 3,
                  child: CustomPaint(painter: _HatchPainter(z.pending))),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          _online
              ? 'This money isn’t spendable until these payments sync. They’ll send automatically.'
              : 'This money isn’t spendable until these payments sync. Nothing to do: they’ll send when you’re back online.',
          style: _t(15, FontWeight.w400, z.textSecondary, height: 22),
        ),
        const SizedBox(height: 16),
        Container(height: 2, color: z.ruleInk),
      ],
    );
  }

  // Rules over cards: one grouped list, hairline dividers, no shadow.
  Widget _group_(_Zb z, List<OfflineTransaction> items) {
    return Container(
      decoration: BoxDecoration(
        color: z.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: z.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: z.hairline),
            _row(z, items[i]),
          ],
        ],
      ),
    );
  }

  Widget _ring(_Zb z, _Stage s, {double size = 32}) {
    if (s == _Stage.failed) {
      return Icon(Icons.cancel_outlined, size: size, color: z.failed);
    }
    final color = _stageColor(z, s);
    final fraction = switch (s) {
      _Stage.saved => 0.25,
      _Stage.waiting => 0.5,
      _Stage.syncing => 0.25,
      _ => 0.5,
    };
    return CustomPaint(
      size: Size(size, size),
      painter: _RingPainter(z.hairline, color, fraction, s == _Stage.saved),
    );
  }

  Widget _row(_Zb z, OfflineTransaction t) {
    final stage = _stageOf(t.status);
    final color = _stageColor(z, stage);
    return Semantics(
      label:
      '${t.receiver}, ${_stageLabel(stage)}, sent ${_fmt(t.amount)} rupees',
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _ring(z, stage),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.receiver,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _t(17, FontWeight.w600, z.textPrimary,
                          height: 22)),
                  const SizedBox(height: 2),
                  Text(_stageLabel(stage),
                      style: _t(13, FontWeight.w500, color, height: 18)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IntrinsicWidth(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('−₹${_fmt(t.amount)}',
                          textAlign: TextAlign.right,
                          style: _t(17, FontWeight.w600, z.textPrimary,
                              height: 22)),
                      const SizedBox(height: 2),
                      SizedBox(
                          height: 3,
                          child: CustomPaint(
                              painter: _HatchPainter(z.pending))),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Text(_mid(t.txId),
                    style: _t(13, FontWeight.w400, z.textMuted,
                        height: 18, mono: true)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // Failed: struck-through amount so totals never look spent. P6 three answers.
  // TODO(engine): if the failure reason / refund state is exposed on
  // OfflineTransaction, replace the generic body with it and add the
  // "· money returned" badge suffix (only once the engine confirms it).
  Widget _failedCard(_Zb z, OfflineTransaction t) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: z.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: z.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.cancel_outlined, size: 32, color: z.failed),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.receiver,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _t(17, FontWeight.w600, z.textPrimary,
                            height: 22)),
                    Row(children: [
                      Icon(Icons.close_rounded, size: 14, color: z.failed),
                      const SizedBox(width: 4),
                      Text('Failed',
                          style: _t(13, FontWeight.w600, z.failed,
                              height: 18)),
                    ]),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('₹${_fmt(t.amount)}',
                      style: _t(17, FontWeight.w600, z.textMuted, height: 22)
                          .copyWith(decoration: TextDecoration.lineThrough)),
                  Text(_mid(t.txId),
                      style: _t(13, FontWeight.w400, z.textMuted,
                          height: 18, mono: true)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'This payment didn’t go through. Check your balance and the reference above before sending again. If it looks wrong, contact support.',
            style: _t(15, FontWeight.w400, z.textSecondary, height: 22),
          ),
        ],
      ),
    );
  }

  Widget _empty(_Zb z) {
    return Padding(
      padding: const EdgeInsets.only(top: 96),
      child: Column(
        children: [
          Text('Nothing waiting',
              style: _t(20, FontWeight.w600, z.textPrimary,
                  height: 26, ls: -0.2)),
          const SizedBox(height: 8),
          Text('All your payments have synced. Nothing is held.',
              textAlign: TextAlign.center,
              style: _t(15, FontWeight.w400, z.textMuted, height: 22)),
        ],
      ),
    );
  }

  Widget _skeleton(_Zb z) {
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
          color: z.sunken, borderRadius: BorderRadius.circular(4)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        bar(140, 14),
        const SizedBox(height: 12),
        bar(200, 48),
        const SizedBox(height: 32),
        for (var i = 0; i < 2; i++) ...[
          bar(double.infinity, 64),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  // Secondary button; disabled offline with a plain-words reason.
  Widget _syncFooter(_Zb z) {
    if (!_loading && _transactions.isEmpty) return const SizedBox(height: 8);
    final enabled = _online && widget.onSyncNow != null && !_syncing;
    final fg = enabled || _syncing ? z.textPrimary : z.textMuted;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            enabled: enabled,
            label: 'Sync now',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: enabled ? _syncNow : null,
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  height: 52,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: enabled || _syncing ? z.ruleInk : z.hairline),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_syncing) ...[
                        SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: fg)),
                        const SizedBox(width: 10),
                      ],
                      Text(_syncing ? 'Syncing' : 'Sync now',
                          style: _t(17, FontWeight.w600, fg, height: 22)),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!_online) ...[
            const SizedBox(height: 8),
            Text('Needs internet. Syncs on its own when you reconnect.',
                textAlign: TextAlign.center,
                style: _t(13, FontWeight.w400, z.textMuted, height: 18)),
          ],
        ],
      ),
    );
  }
}