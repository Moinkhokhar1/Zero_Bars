import 'dart:convert';
import 'package:flutter/material.dart';
import '../services/storage_service.dart';
import '../theme/zb_tokens.dart';
import '../widgets/zb_money.dart';

class ReceivedScreen extends StatefulWidget {
  const ReceivedScreen({super.key, this.onOpenPayment});

  /// Called with the raw stored item when a row is tapped (e.g. open details).
  final void Function(Map<String, dynamic> item)? onOpenPayment;

  @override
  State<ReceivedScreen> createState() => _ReceivedScreenState();
}

class _ReceivedScreenState extends State<ReceivedScreen> {
  List<_Entry> _entries = const [];
  bool _loading = true;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final raw = await StorageService.getItem('received_transactions');
      final decoded = raw == null ? <dynamic>[] : jsonDecode(raw);
      if (decoded is! List) throw const FormatException('Expected a list');
      final entries = decoded
          .whereType<Map>()
          .map((m) => _Entry.from(Map<String, dynamic>.from(m)))
          .toList();
      if (entries.isNotEmpty && entries.every((e) => e.at != null)) {
        entries.sort((a, b) => b.at!.compareTo(a.at!));
      }
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      backgroundColor: c.canvas,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (canPop)
              Padding(
                padding: const EdgeInsets.only(left: ZbSpace.s8, top: ZbSpace.s8),
                child: IconButton(
                  tooltip: 'Back',
                  constraints: const BoxConstraints(
                      minWidth: ZbSpace.touch, minHeight: ZbSpace.touch),
                  icon: Icon(Icons.chevron_left_rounded,
                      size: 28, color: c.textPrimary),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                  ZbSpace.gutter, canPop ? ZbSpace.s8 : ZbSpace.s16, ZbSpace.gutter, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text('Received', style: ZbType.titleL(c.textPrimary)),
                  ),
                  if (!_loading && !_loadFailed && _entries.isNotEmpty) ...[
                    const SizedBox(height: ZbSpace.s8),
                    _Summary(entries: _entries),
                  ],
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                color: c.textPrimary,
                backgroundColor: c.surface,
                onRefresh: _load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    ZbSpace.gutter,
                    0,
                    ZbSpace.gutter,
                    ZbSpace.s32 + MediaQuery.of(context).padding.bottom,
                  ),
                  children: _body(c),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _body(ZbColors c) {
    if (_loading) return [const SizedBox(height: ZbSpace.s20), const _Skeleton()];
    if (_loadFailed) {
      return [
        const SizedBox(height: ZbSpace.s20),
        _LoadError(onRetry: _load),
      ];
    }
    if (_entries.isEmpty) return [const _Empty()];

    final now = DateTime.now();
    final groups = <String, List<_Entry>>{};
    for (final e in _entries) {
      groups.putIfAbsent(_groupLabel(e.at, now), () => []).add(e);
    }

    final out = <Widget>[];
    var first = true;
    groups.forEach((label, items) {
      out.add(SizedBox(height: first ? ZbSpace.s20 : ZbSpace.sectionGap));
      out.add(_SectionHead(label));
      out.add(const SizedBox(height: ZbSpace.s12));
      out.add(_Group(
        children: [
          for (final e in items)
            ZbTransactionRow(
              name: e.name,
              meta: _meta(e),
              paise: e.paise,
              incoming: true,
              status: e.status,
              onTap: widget.onOpenPayment == null
                  ? null
                  : () => widget.onOpenPayment!(e.raw),
            ),
        ],
      ));
      first = false;
    });
    return out;
  }

  /// Only Settled may say "Received" (ZB-DS 03).
  String _meta(_Entry e) {
    final word = e.status.isSettled ? 'Received' : 'Incoming';
    final t = e.at?.toLocal();
    if (t == null) return word;
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return '$word · $hh:$mm';
  }
}

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

class _Entry {
  const _Entry({
    required this.raw,
    required this.name,
    required this.paise,
    required this.status,
    required this.at,
  });

  final Map<String, dynamic> raw;
  final String name;
  final int? paise;
  final ZbStatus status;
  final DateTime? at;

  factory _Entry.from(Map<String, dynamic> m) {
    final sender = (m['sender'] ?? '').toString().trim();
    return _Entry(
      raw: m,
      name: sender.isEmpty ? 'Unknown sender' : sender,
      paise: zbParsePaise(m['amount'])?.abs(),
      status: zbStatusFrom(m['status']),
      at: _parseTime(m['createdAt'] ?? m['timestamp'] ?? m['date'] ?? m['time']),
    );
  }
}

DateTime? _parseTime(dynamic v) {
  if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
  if (v is String) return DateTime.tryParse(v);
  return null;
}

String _groupLabel(DateTime? at, DateTime now) {
  if (at == null) return 'EARLIER';
  final d = at.toLocal();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return 'TODAY';
  if (diff == 1) return 'YESTERDAY';
  const m = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}

// ---------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------

/// "₹8,000 received · ₹490 not settled yet". Never mixes settled and held.
class _Summary extends StatelessWidget {
  const _Summary({required this.entries});
  final List<_Entry> entries;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    var settled = 0, held = 0;
    for (final e in entries) {
      if (e.status.isSettled) {
        settled += e.paise ?? 0;
      } else if (e.status.isHeld) {
        held += e.paise ?? 0;
      }
    }
    final style = ZbType.bodyS(c.textMuted);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: ZbSpace.s8,
      runSpacing: ZbSpace.s4,
      children: [
        Text('${zbFormatRupees(settled)} received', style: style),
        if (held > 0) ...[
          Text('·', style: style),
          IntrinsicWidth(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('${zbFormatRupees(held)} not settled yet', style: style),
                const SizedBox(height: 2),
                ZbHatch(color: c.pending),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SectionHead extends StatelessWidget {
  const _SectionHead(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(label, style: ZbType.ledgerHead(c.textMuted)),
        ),
        const SizedBox(height: ZbSpace.s8),
        Container(height: 1, color: c.strong),
      ],
    );
  }
}

/// List group: e1 (1px hairline), radius md, rows divided by hairlines.
class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Material(
      color: c.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ZbRadius.md),
        side: BorderSide(color: c.hairline),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: ZbSpace.s16),
                child: Container(height: 1, color: c.hairline),
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: c.sunken,
        borderRadius: BorderRadius.circular(ZbRadius.xs),
      ),
    );
    return Semantics(
      label: 'Loading received payments',
      child: _Group(
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.all(ZbSpace.s16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  bar(120, 14),
                  const SizedBox(height: ZbSpace.s8),
                  bar(200, 12),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: ZbSpace.s64),
      child: Column(
        children: [
          Text('No received payments yet',
              textAlign: TextAlign.center, style: ZbType.titleM(c.textPrimary)),
          const SizedBox(height: ZbSpace.s8),
          Text('Payments sent to your wallet ID will show here.',
              textAlign: TextAlign.center, style: ZbType.bodyM(c.textSecondary)),
        ],
      ),
    );
  }
}

/// Error formula: what happened, is my money affected, what do I do now.
class _LoadError extends StatelessWidget {
  const _LoadError({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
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
                        text: 'We couldn’t load your received payments.',
                        style: ZbType.bodyM(c.failed)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                      const TextSpan(
                          text: ' Your money isn’t affected. Try again.'),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: ZbSpace.s12),
        OutlinedButton(
          onPressed: onRetry,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            foregroundColor: c.textPrimary,
            side: BorderSide(color: c.textPrimary),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(ZbRadius.md)),
            textStyle: ZbType.titleS(c.textPrimary),
          ),
          child: const Text('Try again'),
        ),
      ],
    );
  }
}