import 'dart:ui';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../models/wallet_transaction.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';
import 'transaction_detail_screen.dart';

// ══════════════════════════════════════════════════════════════════
// ZB-DS tokens (light → dark)
// ══════════════════════════════════════════════════════════════════

const _volt = Color(0xFFC6F36B);
const _ink950 = Color(0xFF0E151C);

enum _S { saved, waiting, syncing, processing, settled, failed }

enum _Fs { settled, processing, pending, failed }

enum _Dir { all, sent, received }

enum _Range { none, d7, d30, custom }

class _Z {
  final bool d;
  const _Z(this.d);

  Color get canvas =>
      d ? const Color(0xFF0B1117) : const Color(0xFFF5F6F2);
  Color get surface =>
      d ? const Color(0xFF121A22) : Colors.white;
  Color get sunken =>
      d ? const Color(0xFF070B0F) : const Color(0xFFECEEE8);
  Color get primary =>
      d ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);
  Color get secondary =>
      d ? const Color(0xFFB7BFC6) : const Color(0xFF3A4653);
  Color get muted =>
      d ? const Color(0xFF8E979F) : const Color(0xFF646C73);
  Color get hairline =>
      d ? const Color(0xFF26323D) : const Color(0xFFE2E4DE);
  Color get strong =>
      d ? const Color(0xFF3A4653) : const Color(0xFFC9CDC4);
  Color get onPrimary =>
      d ? const Color(0xFF0E151C) : Colors.white;
  Color get focus =>
      d ? _volt : const Color(0xFF2152B8);
  Color get failedColor => status(_S.failed);
  Color get pendingColor => status(_S.waiting);

  Color status(_S s) => switch (s) {
    _S.settled =>
    d ? const Color(0xFF6FD39B) : const Color(0xFF1E7046),
    _S.saved || _S.waiting =>
    d ? const Color(0xFFF2B84B) : const Color(0xFF9A5B00),
    _S.syncing || _S.processing =>
    d ? const Color(0xFF8FB2FF) : const Color(0xFF2152B8),
    _S.failed =>
    d ? const Color(0xFFFF8A7A) : const Color(0xFFB42318),
  };
}

TextStyle _ts(
    double size, {
      double? lh,
      FontWeight w = FontWeight.w400,
      required Color c,
      double ls = 0,
    }) =>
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

TextStyle _ledgerHead(Color c) => TextStyle(
  fontFamily: 'GeistMono',
  fontFamilyFallback: const ['RobotoMono', 'monospace'],
  fontSize: 11,
  height: 14 / 11,
  fontWeight: FontWeight.w600,
  color: c,
  letterSpacing: 11 * 0.12,
);

// ── Money: Indian grouping, paise only when non-zero ──────────────

String _group(int n) {
  final s = n.toString();
  if (s.length <= 3) return s;

  final last3 = s.substring(s.length - 3);
  var rest = s.substring(0, s.length - 3);
  final parts = <String>[];

  while (rest.length > 2) {
    parts.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }

  if (rest.isNotEmpty) parts.insert(0, rest);

  return '${parts.join(',')},$last3';
}

String _inr(double v) {
  final paise = (v.abs() * 100).round();
  final p = paise % 100;

  return '₹${_group(paise ~/ 100)}'
      '${p != 0 ? '.${p.toString().padLeft(2, '0')}' : ''}';
}

// ASSUMPTION: adjust to your real status strings.
// Unknown status maps to Processing, never Settled.

_S _mapStatus(WalletTransaction tx) {
  final s = tx.status.toLowerCase();

  if (s.contains('fail') || s.contains('reject')) {
    return _S.failed;
  }

  if (s.contains('complete') ||
      s.contains('success') ||
      s.contains('settled')) {
    return _S.settled;
  }

  if (s.contains('local') || s.contains('saved')) {
    return _S.saved;
  }

  if (s.contains('pending')) {
    return _S.waiting;
  }

  if (s.contains('sync')) {
    return _S.syncing;
  }

  return _S.processing;
}

_Fs _group4(_S s) => switch (s) {
  _S.settled => _Fs.settled,
  _S.failed => _Fs.failed,
  _S.saved || _S.waiting => _Fs.pending,
  _S.syncing || _S.processing => _Fs.processing,
};

String _fsLabel(_Fs f) => switch (f) {
  _Fs.settled => 'Settled',
  _Fs.processing => 'Processing',
  _Fs.pending => 'Pending',
  _Fs.failed => 'Failed',
};

// ══════════════════════════════════════════════════════════════════
// Screen
// ══════════════════════════════════════════════════════════════════

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<WalletTransaction> _transactions = [];

  bool _loading = true;
  bool _loadStarted = false;

  VoidCallback? _authListener;

  final _searchController = TextEditingController();

  bool _searchOpen = false;
  String _query = '';

  _Dir _dir = _Dir.all;
  Set<_Fs> _statuses = {};
  _Range _range = _Range.none;
  DateTimeRange? _custom;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeStartLoad();
    });

    _searchController.addListener(() {
      if (!mounted) return;

      setState(() {
        _query = _searchController.text.trim().toLowerCase();
      });
    });
  }

  void _maybeStartLoad() {
    if (_loadStarted || !mounted) return;

    final auth = context.read<AuthProvider>();

    if (auth.hydrated || auth.user != null) {
      _startLoad();
      return;
    }

    _authListener = () {
      final current = context.read<AuthProvider>();

      if (current.hydrated || current.user != null) {
        current.removeListener(_authListener!);
        _authListener = null;
        _startLoad();
      }
    };

    auth.addListener(_authListener!);
  }

  Future<void> _startLoad() async {
    if (_loadStarted) return;

    _loadStarted = true;

    if (mounted) {
      setState(() => _loading = true);
    }

    await _loadTransactions();
  }

  @override
  void dispose() {
    if (_authListener != null) {
      try {
        context.read<AuthProvider>().removeListener(_authListener!);
      } catch (_) {}
    }

    _searchController.dispose();

    super.dispose();
  }

  // ── Helpers ─────────────────────────────────────────────────────

  String? _resolveUserId(AuthProvider auth) {
    final user = auth.user;
    if (user == null) return null;

    final walletUserId = user.wallet?.extra['user_id'];

    if (walletUserId != null) {
      return walletUserId.toString();
    }

    final userIdExtra = user.extra['user_id'];

    if (userIdExtra != null) {
      return userIdExtra.toString();
    }

    return user.id;
  }

  String _counterpartyName(
      WalletTransaction tx,
      bool isReceived,
      ) {
    return isReceived
        ? (tx.senderName.isNotEmpty && tx.senderName != 'Unknown'
        ? tx.senderName
        : tx.senderId)
        : (tx.receiverName.isNotEmpty && tx.receiverName != 'Unknown'
        ? tx.receiverName
        : tx.receiverId);
  }

  // ── Data ────────────────────────────────────────────────────────

  Future<void> _loadTransactions() async {
    try {
      final response =
      await ApiService.instance.get('/wallet/transactions');

      final List<dynamic> data = response.data;

      final txs = data
          .map(
            (e) => WalletTransaction.fromJson(
          Map<String, dynamic>.from(e),
        ),
      )
          .toList();

      await StorageService.setItem(
        'cached_transactions',
        jsonEncode(data),
      );

      if (mounted) {
        setState(() => _transactions = txs);
      }
    } catch (error) {
      debugPrint('❌ HISTORY ERROR (trying cache): $error');

      try {
        final cached =
        await StorageService.getItem('cached_transactions');

        if (cached != null) {
          final List<dynamic> data = jsonDecode(cached);

          final txs = data
              .map(
                (e) => WalletTransaction.fromJson(
              Map<String, dynamic>.from(e),
            ),
          )
              .toList();

          if (mounted) {
            setState(() => _transactions = txs);
          }
        }
      } catch (e) {
        debugPrint('❌ CACHE LOAD ERROR: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _refresh() async {
    await _loadTransactions();
  }

  // ── Filtering ───────────────────────────────────────────────────

  bool _inRange(
      DateTime t,
      _Range r,
      DateTimeRange? custom,
      ) {
    final local = t.toLocal();
    final today = DateTime.now();

    final startOfToday = DateTime(
      today.year,
      today.month,
      today.day,
    );

    switch (r) {
      case _Range.none:
        return true;

      case _Range.d7:
        return !local.isBefore(
          startOfToday.subtract(const Duration(days: 6)),
        );

      case _Range.d30:
        return !local.isBefore(
          startOfToday.subtract(const Duration(days: 29)),
        );

      case _Range.custom:
        if (custom == null) return true;

        final end = DateTime(
          custom.end.year,
          custom.end.month,
          custom.end.day,
        ).add(const Duration(days: 1));

        return !local.isBefore(custom.start) && local.isBefore(end);
    }
  }

  List<WalletTransaction> _filtered(
      String? uid, {
        _Dir? dir,
        Set<_Fs>? statuses,
        _Range? range,
        DateTimeRange? custom,
        bool withQuery = true,
      }) {
    final d = dir ?? _dir;
    final st = statuses ?? _statuses;
    final r = range ?? _range;
    final cu = custom ?? _custom;

    final list = _transactions.where((tx) {
      final isReceived = tx.receiverId == uid;

      if (d == _Dir.received && !isReceived) return false;
      if (d == _Dir.sent && isReceived) return false;

      if (st.isNotEmpty &&
          !st.contains(_group4(_mapStatus(tx)))) {
        return false;
      }

      if (!_inRange(tx.createdAt, r, cu)) {
        return false;
      }

      if (withQuery && _query.isNotEmpty) {
        final name =
        _counterpartyName(tx, isReceived).toLowerCase();

        return name.contains(_query) ||
            tx.amount.toString().contains(_query);
      }

      return true;
    }).toList()
      ..sort(
            (a, b) => b.createdAt.compareTo(a.createdAt),
      );

    return list;
  }

  int get _filterCount =>
      (_dir != _Dir.all ? 1 : 0) +
          (_statuses.isNotEmpty ? 1 : 0) +
          (_range != _Range.none ? 1 : 0);

  void _clearFilters() {
    setState(() {
      _dir = _Dir.all;
      _statuses = {};
      _range = _Range.none;
      _custom = null;
    });
  }

  String _summaryOfFilters() {
    final parts = <String>[];

    if (_dir != _Dir.all) {
      parts.add(_dir == _Dir.sent ? 'Sent' : 'Received');
    }

    if (_statuses.isNotEmpty) {
      parts.add(
        _Fs.values
            .where(_statuses.contains)
            .map(_fsLabel)
            .join(', '),
      );
    }

    final r = switch (_range) {
      _Range.none => null,
      _Range.d7 => 'Last 7 days',
      _Range.d30 => 'Last 30 days',
      _Range.custom => 'Custom range',
    };

    if (r != null) parts.add(r);

    if (_query.isNotEmpty) {
      parts.add('“${_searchController.text.trim()}”');
    }

    return parts.join(' · ');
  }

  // TODAY / YESTERDAY / 3 NOVEMBER (+ year if not this year)

  String _dayLabel(DateTime t) {
    final local = t.toLocal();
    final now = DateTime.now();

    final today = DateTime(now.year, now.month, now.day);

    final day = DateTime(
      local.year,
      local.month,
      local.day,
    );

    final diff = today.difference(day).inDays;

    if (diff == 0) return 'TODAY';
    if (diff == 1) return 'YESTERDAY';

    final fmt =
    local.year == now.year ? 'd MMMM' : 'd MMMM yyyy';

    return DateFormat(fmt).format(local).toUpperCase();
  }

  // ── Filter sheet ─────────────────────────────────────────────────

  Future<void> _openFilterSheet(_Z z, String? uid) async {
    var dir = _dir;
    var statuses = {..._statuses};
    var range = _range;
    var custom = _custom;

    final applied = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: z.surface,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(24),
        ),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final count = _filtered(
            uid,
            dir: dir,
            statuses: statuses,
            range: range,
            custom: custom,
          ).length;

          Widget chip(
              String label,
              bool on,
              VoidCallback onTap,
              ) {
            return _ZChip(
              z: z,
              label: label,
              selected: on,
              onTap: onTap,
            );
          }

          return SafeArea(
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
                        color: z.strong,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Filter',
                          style: _ts(
                            28,
                            lh: 32,
                            w: FontWeight.w600,
                            c: z.primary,
                            ls: -0.02,
                          ),
                        ),
                      ),
                      _UnderlinedLink(
                        z: z,
                        label: 'Reset',
                        onTap: () {
                          setSheet(() {
                            dir = _Dir.all;
                            statuses = {};
                            range = _Range.none;
                            custom = null;
                          });
                        },
                      ),
                    ],
                  ),

                  const SizedBox(height: 16),

                  Text(
                    'DIRECTION',
                    style: _ledgerHead(z.muted),
                  ),

                  const SizedBox(height: 8),

                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: z.sunken,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        for (final e in const {
                          _Dir.all: 'All',
                          _Dir.sent: 'Sent',
                          _Dir.received: 'Received',
                        }.entries)
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                setSheet(() => dir = e.key);
                              },
                              child: Container(
                                height: 40,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: dir == e.key
                                      ? z.primary
                                      : Colors.transparent,
                                  borderRadius:
                                  BorderRadius.circular(8),
                                ),
                                child: Text(
                                  e.value,
                                  style: _ts(
                                    15,
                                    w: FontWeight.w600,
                                    c: dir == e.key
                                        ? z.onPrimary
                                        : z.secondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 20),

                  Text(
                    'STATUS',
                    style: _ledgerHead(z.muted),
                  ),

                  const SizedBox(height: 8),

                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final f in _Fs.values)
                        chip(
                          _fsLabel(f),
                          statuses.contains(f),
                              () {
                            setSheet(() {
                              if (statuses.contains(f)) {
                                statuses.remove(f);
                              } else {
                                statuses.add(f);
                              }
                            });
                          },
                        ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  Text(
                    'DATE',
                    style: _ledgerHead(z.muted),
                  ),

                  const SizedBox(height: 8),

                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      chip(
                        '7 days',
                        range == _Range.d7,
                            () {
                          setSheet(() {
                            range = range == _Range.d7
                                ? _Range.none
                                : _Range.d7;
                          });
                        },
                      ),

                      chip(
                        '30 days',
                        range == _Range.d30,
                            () {
                          setSheet(() {
                            range = range == _Range.d30
                                ? _Range.none
                                : _Range.d30;
                          });
                        },
                      ),

                      chip(
                        'Custom',
                        range == _Range.custom,
                            () async {
                          final picked = await showDateRangePicker(
                            context: ctx,
                            firstDate: DateTime(2020),
                            lastDate: DateTime.now(),
                            initialDateRange: custom,
                          );

                          if (picked != null) {
                            setSheet(() {
                              custom = picked;
                              range = _Range.custom;
                            });
                          }
                        },
                      ),
                    ],
                  ),

                  const SizedBox(height: 24),

                  _PrimaryButton(
                    z: z,
                    label:
                    'Show $count payment${count == 1 ? '' : 's'}',
                    onTap: () => Navigator.pop(ctx, true),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (applied == true && mounted) {
      setState(() {
        _dir = dir;
        _statuses = statuses;
        _range = range;
        _custom = custom;
      });
    }
  }

  // ── Build ────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final isDark = context.watch<ThemeProvider>().isDark;

    final z = _Z(isDark);
    final uid = _resolveUserId(auth);

    final items = _filtered(uid);
    final hasAny = _transactions.isNotEmpty;
    final filtering = _filterCount > 0 || _query.isNotEmpty;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: z.canvas,

        // No bottomNavigationBar here.
        // HomeScreen owns the persistent bottom navigation.

        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Header ─────────────────────────────────────────

              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Activity',
                        style: _ts(
                          28,
                          lh: 32,
                          w: FontWeight.w600,
                          c: z.primary,
                          ls: -0.02,
                        ),
                      ),
                    ),

                    Semantics(
                      button: true,
                      label: _searchOpen
                          ? 'Close search'
                          : 'Search',
                      child: InkResponse(
                        radius: 28,
                        onTap: () {
                          setState(() {
                            _searchOpen = !_searchOpen;

                            if (!_searchOpen) {
                              _searchController.clear();
                            }
                          });
                        },
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Icon(
                            _searchOpen
                                ? Icons.close_rounded
                                : Icons.search_rounded,
                            size: 24,
                            color: z.primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // ── Search field ───────────────────────────────────

              if (_searchOpen)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Search',
                        style: _ts(
                          13,
                          lh: 16,
                          w: FontWeight.w500,
                          c: z.secondary,
                        ),
                      ),

                      const SizedBox(height: 6),

                      SizedBox(
                        height: 56,
                        child: TextField(
                          controller: _searchController,
                          autofocus: true,
                          cursorColor: z.primary,
                          style: _ts(17, c: z.primary),
                          decoration: InputDecoration(
                            hintText: 'Name or amount',
                            hintStyle: _ts(17, c: z.muted),
                            filled: true,
                            fillColor: z.surface,
                            contentPadding:
                            const EdgeInsets.symmetric(
                              horizontal: 16,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius:
                              BorderRadius.circular(12),
                              borderSide:
                              BorderSide(color: z.hairline),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius:
                              BorderRadius.circular(12),
                              borderSide: BorderSide(
                                color: z.primary,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // ── Filter chips ───────────────────────────────────

              SizedBox(
                height: 56,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding:
                  const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    _ZChip(
                      z: z,
                      label: 'Filters · $_filterCount',
                      selected: _filterCount > 0,
                      onTap: () => _openFilterSheet(z, uid),
                    ),

                    const SizedBox(width: 8),

                    _ZChip(
                      z: z,
                      label: 'All',
                      selected: _filterCount == 0,
                      onTap: _clearFilters,
                    ),

                    const SizedBox(width: 8),

                    _ZChip(
                      z: z,
                      label: 'Sent',
                      selected: _dir == _Dir.sent,
                      onTap: () {
                        setState(() {
                          _dir = _dir == _Dir.sent
                              ? _Dir.all
                              : _Dir.sent;
                        });
                      },
                    ),

                    const SizedBox(width: 8),

                    _ZChip(
                      z: z,
                      label: 'Received',
                      selected: _dir == _Dir.received,
                      onTap: () {
                        setState(() {
                          _dir = _dir == _Dir.received
                              ? _Dir.all
                              : _Dir.received;
                        });
                      },
                    ),

                    const SizedBox(width: 8),

                    _ZChip(
                      z: z,
                      label: 'Pending',
                      selected: _statuses.contains(_Fs.pending),
                      onTap: () {
                        setState(() {
                          final s = {..._statuses};

                          if (s.contains(_Fs.pending)) {
                            s.remove(_Fs.pending);
                          } else {
                            s.add(_Fs.pending);
                          }

                          _statuses = s;
                        });
                      },
                    ),
                  ],
                ),
              ),

              // ── Body ───────────────────────────────────────────

              Expanded(
                child: _loading
                    ? _ListSkeleton(z: z)
                    : RefreshIndicator(
                  color: z.primary,
                  backgroundColor: z.surface,
                  onRefresh: _refresh,
                  child: items.isEmpty
                      ? _empty(z, hasAny, filtering)
                      : _list(z, items, uid),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty(
      _Z z,
      bool hasAny,
      bool filtering,
      ) {
    final title = (hasAny && filtering)
        ? 'No payments match these filters'
        : 'No payments yet';

    final sub = (hasAny && filtering)
        ? 'Showing: ${_summaryOfFilters()}'
        : 'Your activity will show here.';

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 32),
      children: [
        SizedBox(
          height: MediaQuery.of(context).size.height * 0.2,
        ),

        Text(
          title,
          textAlign: TextAlign.center,
          style: _ts(
            20,
            lh: 26,
            w: FontWeight.w600,
            c: z.primary,
            ls: -0.01,
          ),
        ),

        const SizedBox(height: 8),

        Text(
          sub,
          textAlign: TextAlign.center,
          style: _ts(15, lh: 22, c: z.muted),
        ),

        if (hasAny && filtering) ...[
          const SizedBox(height: 12),

          Center(
            child: _UnderlinedLink(
              z: z,
              label: 'Clear filters',
              onTap: () {
                _clearFilters();
                _searchController.clear();
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _list(
      _Z z,
      List<WalletTransaction> items,
      String? uid,
      ) {
    // Month totals: failed payments are excluded.

    final now = DateTime.now();

    var sent = 0.0;
    var received = 0.0;

    for (final tx in items) {
      final t = tx.createdAt.toLocal();

      if (t.year != now.year || t.month != now.month) {
        continue;
      }

      if (_mapStatus(tx) == _S.failed) {
        continue;
      }

      if (tx.receiverId == uid) {
        received += tx.amount.toDouble();
      } else {
        sent += tx.amount.toDouble();
      }
    }

    // Group by day. List is already newest-first.

    final groups = <String, List<WalletTransaction>>{};

    for (final tx in items) {
      groups.putIfAbsent(
        _dayLabel(tx.createdAt),
            () => [],
      ).add(tx);
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
      children: [
        if (sent > 0 || received > 0)
          Text(
            '${DateFormat('MMMM').format(now)} · '
                'Sent ${_inr(sent)} · Received ${_inr(received)}',
            style: _ts(15, lh: 22, c: z.muted),
          ),

        for (final e in groups.entries) ...[
          const SizedBox(height: 24),

          Text(
            e.key,
            style: _ledgerHead(z.muted),
          ),

          const SizedBox(height: 8),

          Container(
            height: 1,
            color: z.strong,
          ),

          const SizedBox(height: 8),

          Container(
            decoration: BoxDecoration(
              color: z.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: z.hairline),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < e.value.length; i++) ...[
                  _txRow(z, e.value[i], uid),

                  if (i != e.value.length - 1)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: z.hairline,
                    ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _txRow(
      _Z z,
      WalletTransaction tx,
      String? uid,
      ) {
    final isReceived = tx.receiverId == uid;
    final st = _mapStatus(tx);
    final name = _counterpartyName(tx, isReceived);

    final dir = isReceived
        ? 'Received'
        : (tx.isOffline ? 'Sent offline' : 'Sent');

    final time =
    DateFormat('HH:mm').format(tx.createdAt.toLocal());

    final failed = st == _S.failed;
    final held = st == _S.saved || st == _S.waiting;

    final sign = failed ? '' : (isReceived ? '+' : '−');

    final amount = '$sign${_inr(tx.amount.toDouble())}';

    final amountColor = failed
        ? z.muted
        : (isReceived && st == _S.settled
        ? z.status(_S.settled)
        : z.primary);

    final word = switch (st) {
      _S.saved => 'Saved on phone',
      _S.waiting => 'Waiting to sync',
      _S.syncing => 'Syncing',
      _S.processing => 'Processing',
      _S.settled => 'Settled',
      _S.failed => 'Failed · returned',
    };

    final color = z.status(st);

    return InkWell(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => TransactionDetailScreen(
              tx: tx,
              isReceived: isReceived,
              personName: name,
              personPhone: '',
            ),
          ),
        );
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _ts(
                      17,
                      lh: 22,
                      w: FontWeight.w600,
                      c: z.primary,
                    ),
                  ),

                  const SizedBox(height: 2),

                  Text.rich(
                    TextSpan(
                      children: [
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Padding(
                            padding:
                            const EdgeInsets.only(right: 4),
                            child: _stateGlyph(z, st, color),
                          ),
                        ),

                        TextSpan(
                          text: word,
                          style: _ts(
                            13,
                            lh: 18,
                            w: FontWeight.w600,
                            c: color,
                          ),
                        ),

                        TextSpan(
                          text: ' · $dir · $time',
                          style: _ts(
                            13,
                            lh: 18,
                            c: z.muted,
                          ),
                        ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),

            const SizedBox(width: 12),

            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  amount,
                  style: _ts(
                    17,
                    lh: 22,
                    w: FontWeight.w600,
                    c: amountColor,
                  ).copyWith(
                    decoration: failed
                        ? TextDecoration.lineThrough
                        : TextDecoration.none,
                  ),
                ),

                if (held)
                  Container(
                    margin: const EdgeInsets.only(top: 1),
                    width: (amount.length * 9.5)
                        .clamp(36, 120)
                        .toDouble(),
                    height: 3,
                    child: CustomPaint(
                      painter: _HatchPainter(z.pendingColor),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _stateGlyph(
      _Z z,
      _S st,
      Color color,
      ) =>
      switch (st) {
        _S.settled =>
            Icon(Icons.check_circle_rounded, size: 14, color: color),
        _S.failed =>
            Icon(Icons.close_rounded, size: 14, color: color),
        _S.saved => _RingGlyph(
          color: color,
          track: z.strong,
          fraction: 0.25,
          size: 14,
        ),
        _S.waiting => _RingGlyph(
          color: color,
          track: z.strong,
          fraction: 0.5,
          size: 14,
        ),
        _ => _RingGlyph(
          color: color,
          track: z.strong,
          fraction: 0.25,
          size: 14,
        ),
      };
}

// ══════════════════════════════════════════════════════════════════
// Small components
// ══════════════════════════════════════════════════════════════════

class _ZChip extends StatelessWidget {
  final _Z z;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ZChip({
    required this.z,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? z.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: selected ? z.primary : z.hairline,
              ),
            ),
            child: Text(
              label,
              style: _ts(
                15,
                w: FontWeight.w500,
                c: selected ? z.onPrimary : z.secondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _UnderlinedLink extends StatelessWidget {
  final _Z z;
  final String label;
  final VoidCallback onTap;

  const _UnderlinedLink({
    required this.z,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(
        minHeight: 48,
        minWidth: 48,
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Container(
        padding: const EdgeInsets.only(bottom: 1),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: z.strong),
          ),
        ),
        child: Text(
          label,
          style: _ts(
            15,
            w: FontWeight.w600,
            c: z.primary,
          ),
        ),
      ),
    ),
  );
}

class _PrimaryButton extends StatelessWidget {
  final _Z z;
  final String label;
  final VoidCallback onTap;

  const _PrimaryButton({
    required this.z,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Material(
    color: z.primary,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: SizedBox(
        height: 52,
        width: double.infinity,
        child: Center(
          child: Text(
            label,
            style: _ts(
              17,
              w: FontWeight.w600,
              c: z.onPrimary,
            ),
          ),
        ),
      ),
    ),
  );
}

// ── Skeleton: flat blocks, no shimmer ────────────────────────────

class _ListSkeleton extends StatelessWidget {
  final _Z z;

  const _ListSkeleton({required this.z});

  Widget _b(double w, double h) => Container(
    width: w,
    height: h,
    decoration: BoxDecoration(
      color: z.sunken,
      borderRadius: BorderRadius.circular(4),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        _b(220, 16),

        const SizedBox(height: 24),

        _b(60, 12),

        const SizedBox(height: 8),

        Container(
          height: 1,
          color: z.strong,
        ),

        const SizedBox(height: 8),

        Container(
          decoration: BoxDecoration(
            color: z.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: z.hairline),
          ),
          child: Column(
            children: [
              for (var i = 0; i < 5; i++) ...[
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment:
                          CrossAxisAlignment.start,
                          children: [
                            _b(130, 16),

                            const SizedBox(height: 8),

                            _b(170, 12),
                          ],
                        ),
                      ),

                      _b(56, 16),
                    ],
                  ),
                ),

                if (i != 4)
                  Divider(
                    height: 1,
                    color: z.hairline,
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Glyphs & painters
// ══════════════════════════════════════════════════════════════════

class _RingGlyph extends StatelessWidget {
  final Color color;
  final Color track;
  final double fraction;
  final double size;

  const _RingGlyph({
    required this.color,
    required this.track,
    required this.fraction,
    required this.size,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      painter: _RingPainter(color, track, fraction),
    ),
  );
}

class _RingPainter extends CustomPainter {
  final Color color;
  final Color track;
  final double fraction;

  const _RingPainter(
      this.color,
      this.track,
      this.fraction,
      );

  @override
  void paint(Canvas canvas, Size size) {
    final sw = (size.width * 0.14).clamp(1.8, 3.5);

    final rect = Rect.fromLTWH(
      sw / 2,
      sw / 2,
      size.width - sw,
      size.height - sw,
    );

    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      rect,
      0,
      6.2832,
      false,
      p..color = track,
    );

    canvas.drawArc(
      rect,
      -1.5708,
      6.2832 * fraction,
      false,
      p..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.color != color ||
          o.track != track ||
          o.fraction != fraction;
}

/// The hatch: "held, not spendable".
/// 135° · 1.5px lines · 7px apart.

class _HatchPainter extends CustomPainter {
  final Color color;

  const _HatchPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;

    const step = 7.0 * 1.4142;

    for (double x = -size.height;
    x < size.width + size.height;
    x += step) {
      canvas.drawLine(
        Offset(x, size.height),
        Offset(x + size.height, 0),
        p,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter o) => o.color != color;
}