import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:intl/intl.dart';
import '../providers/auth_provider.dart';
import '../providers/theme_provider.dart';
import '../offline/wallet_engine.dart';
import '../offline/sync_engine.dart';
import '../services/storage_service.dart';
import '../services/api_service.dart';
import '../models/wallet_transaction.dart';
import 'profile_screen.dart';
import 'send_screen.dart';
import 'scanner_screen.dart';
import 'pending_screen.dart';
import 'history_screen.dart';
import 'transaction_detail_screen.dart';
import 'receive_screen.dart';

// ══════════════════════════════════════════════════════════════════
//  ZB-DS tokens (light → dark). Raw hex lives only here.
// ══════════════════════════════════════════════════════════════════
const _volt = Color(0xFFC6F36B);
// const _volt = Color(0xFF0074E4);

const _ink950 = Color(0xFF0E151C);
const _ink800 = Color(0xFF232F3B);
const _ink400 = Color(0xFF8E979F);

enum _S { saved, waiting, syncing, processing, settled, failed }

class _Z {
  final bool d;
  const _Z(this.d);

  Color get canvas => d ? const Color(0xFF0B1117) : const Color(0xFFF5F6F2);
  Color get surface => d ? const Color(0xFF121A22) : Colors.white;
  Color get sunken => d ? const Color(0xFF070B0F) : const Color(0xFFECEEE8);
  Color get slab => d ? const Color(0xFF1A242E) : const Color(0xFF0E151C);
  Color get primary => d ? const Color(0xFFEEF1EC) : const Color(0xFF0E151C);
  Color get secondary => d ? const Color(0xFFB7BFC6) : const Color(0xFF3A4653);
  Color get muted => d ? const Color(0xFF8E979F) : const Color(0xFF646C73);
  Color get hairline => d ? const Color(0xFF26323D) : const Color(0xFFE2E4DE);
  Color get strong => d ? const Color(0xFF3A4653) : const Color(0xFFC9CDC4);
  Color get onPrimary => d ? const Color(0xFF0E151C) : Colors.white;
  Color get focus => d ? _volt : const Color(0xFF2152B8);

  Color status(_S s) => switch (s) {
    _S.settled => d ? const Color(0xFF6FD39B) : const Color(0xFF1E7046),
    _S.saved || _S.waiting =>
    d ? const Color(0xFFF2B84B) : const Color(0xFF9A5B00),
    _S.syncing || _S.processing =>
    d ? const Color(0xFF8FB2FF) : const Color(0xFF2152B8),
    _S.failed => d ? const Color(0xFFFF8A7A) : const Color(0xFFB42318),
  };

  Color get offline => d ? const Color(0xFFA9B9C7) : const Color(0xFF45596B);
  Color get offlineBg =>
      d ? const Color(0xFFA9B9C7).withOpacity(0.14) : const Color(0xFFE5EBF0);
  Color get syncBg => d
      ? const Color(0xFF8FB2FF).withOpacity(0.14)
      : const Color(0xFFE3EBFA);
  Color get pendingColor => status(_S.waiting);
  Color get syncColor => status(_S.syncing);
  Color get failedColor => status(_S.failed);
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

TextStyle _ledgerHead(Color c) => TextStyle(
  fontFamily: 'GeistMono',
  fontFamilyFallback: const ['RobotoMono', 'monospace'],
  fontSize: 11,
  height: 14 / 11,
  fontWeight: FontWeight.w600,
  color: c,
  letterSpacing: 11 * 0.12,
);

// ── Money formatting: Indian grouping, paise only when non-zero ────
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

({String whole, String paise}) _split(double v, {bool forcePaise = false}) {
  final totalPaise = (v.abs() * 100).round();
  final whole = _group(totalPaise ~/ 100);
  final p = totalPaise % 100;
  final paise = (p != 0 || forcePaise) ? '.${p.toString().padLeft(2, '0')}' : '';
  return (whole: whole, paise: paise);
}

String _inr(double v) {
  final s = _split(v);
  return '₹${s.whole}${s.paise}';
}

// ══════════════════════════════════════════════════════════════════
//  Screen
// ══════════════════════════════════════════════════════════════════
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _isOnline = true;
  bool _syncing = false;
  bool _balanceVisible = false;
  int _selectedIndex = 0;

  StreamSubscription<List<ConnectivityResult>>? _connSub;

  List<WalletTransaction> _recentTx = [];
  bool _txLoading = true;
  bool _walletLoading = true;
  int _pendingCount = 0;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final auth = context.read<AuthProvider>();
      await auth.fetchWallet();
      if (!mounted) return;
      await Future.wait([_loadRecentTransactions(), _loadPending()]);
      if (mounted) setState(() => _walletLoading = false);
    });

    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      final cameBack = online && !_isOnline;
      if (mounted) setState(() => _isOnline = online);
      // "Sends automatically" is a promise: sync when the connection returns.
      if (cameBack && _pendingCount > 0 && !_syncing) _handleSync();
    });
    Connectivity().checkConnectivity().then((results) {
      final online = results.any((r) => r != ConnectivityResult.none);
      if (mounted) setState(() => _isOnline = online);
    });
  }

  @override
  void dispose() {
    _connSub?.cancel();
    super.dispose();
  }

  String? _resolveUserId(AuthProvider auth) {
    final user = auth.user;
    if (user == null || user.id.isEmpty) return null;
    return user.id;
  }

  Future<void> _loadPending() async {
    final userId = _resolveUserId(context.read<AuthProvider>());
    var count = 0;
    if (userId != null) {
      final raw = await StorageService.getItem("pending_transactions_$userId");
      if (raw != null) {
        try {
          count = (jsonDecode(raw) as List).length;
        } catch (e) {
          debugPrint("PENDING TX PARSE ERROR: $e");
        }
      }
    }
    if (mounted) setState(() => _pendingCount = count);
  }

  Future<void> _loadRecentTransactions() async {
    final auth = context.read<AuthProvider>();
    final userId = _resolveUserId(auth);

    if (userId == null || userId.isEmpty) {
      if (mounted) {
        setState(() {
          _recentTx = [];
          _txLoading = false;
        });
      }
      return;
    }

    final cacheKey = "cached_transactions_$userId";

    try {
      final response = await ApiService.instance.get("/wallet/transactions");
      final List<dynamic> data = response.data;
      final txs = data
          .map((e) => WalletTransaction.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      await StorageService.setItem(cacheKey, jsonEncode(data));
      if (mounted) {
        setState(() {
          _recentTx = txs.take(5).toList();
          _txLoading = false;
        });
      }
    } catch (error) {
      debugPrint("❌ HOME RECENT TX ERROR (trying cache): $error");
      try {
        final cached = await StorageService.getItem(cacheKey);
        if (cached != null) {
          final List<dynamic> data = jsonDecode(cached);
          final txs = data
              .map((e) =>
              WalletTransaction.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          if (mounted) setState(() => _recentTx = txs.take(5).toList());
        }
      } catch (e) {
        debugPrint("❌ HOME RECENT TX CACHE ERROR: $e");
      }
      if (mounted) setState(() => _txLoading = false);
    }
  }

  Future<void> _handleRefresh() async {
    final auth = context.read<AuthProvider>();
    final results = await Connectivity().checkConnectivity();
    final online = results.any((r) => r != ConnectivityResult.none);

    if (mounted) {
      setState(() {
        _walletLoading = true;
        _txLoading = true;
      });
    }

    await auth.fetchWallet();
    await Future.wait([_loadRecentTransactions(), _loadPending()]);

    if (mounted) {
      setState(() {
        _isOnline = online;
        _walletLoading = false;
      });
    }
  }

  Future<void> _handleSync() async {
    if (_syncing) return; // duplicate-submit guard
    final auth = context.read<AuthProvider>();
    final walletEngine = WalletEngine(auth);
    final syncEngine = SyncEngine(auth, walletEngine);
    setState(() => _syncing = true);
    try {
      final result = await syncEngine.syncPendingTransactions();
      if (result["success"] == true) {
        await Future.delayed(const Duration(milliseconds: 500));
        await auth.fetchWallet();
        await Future.wait([_loadRecentTransactions(), _loadPending()]);
        if (mounted) {
          final rejected = (result["rejected"] as List?)?.length ?? 0;
          _toast(rejected == 0
              ? "Sync finished. Check Activity for each payment’s status."
              : "${rejected == 1 ? "1 payment" : "$rejected payments"} couldn’t be completed and ${rejected == 1 ? "was" : "were"} cancelled. Your money was not taken. Ask the receiver to request it again.");
        }
      } else if (mounted) {
        _toast(result["message"] ?? "Nothing to sync right now.");
      }
    } catch (error) {
      // What happened · your money · next step
      if (mounted) {
        _toast(
            "Sync didn’t finish. Your payments are still saved on your phone. We’ll try again when you’re online.");
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _toast(String message) {
    final z = _Z(context.read<ThemeProvider>().isDark);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: z.d ? const Color(0xFF1A242E) : _ink950,
        elevation: 0,
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 80),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Text(message,
            style: _ts(15, lh: 22, c: const Color(0xFFEEF1EC))),
      ));
  }

  void _selectTab(int index) {
    if (index < 0 || index > 3 || !mounted) return;
    setState(() => _selectedIndex = index);
  }

  Future<void> _navigate(Widget screen) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    await context.read<AuthProvider>().fetchWallet();
    await Future.wait([_loadRecentTransactions(), _loadPending()]);
    if (mounted) setState(() {});
  }

  void _openReceive() {
    _navigate(const ProfileScreen());
  }

  void _openOfflineSheet(_Z z, double held) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: z.surface,
      elevation: 0,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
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
                      color: z.strong, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 20),
              Text("You’re offline",
                  style: _ts(28, lh: 32, w: FontWeight.w600, c: z.primary, ls: -0.02)),
              const SizedBox(height: 16),
              Text("WORKS NOW", style: _ledgerHead(z.muted)),
              const SizedBox(height: 8),
              for (final t in const [
                "Send money offline",
                "Show your QR",
                "View your history"
              ])
                _sheetRow(z, Icons.check_rounded, t, true),
              const SizedBox(height: 12),
              Text("NEEDS INTERNET", style: _ledgerHead(z.muted)),
              const SizedBox(height: 8),
              for (final t in const [
                "Confirm a received payment",
                "Change settings",
                "Sync payments"
              ])
                _sheetRow(z, Icons.circle_outlined, t, false),
              if (_pendingCount > 0) ...[
                const SizedBox(height: 12),
                Material(
                  color: z.sunken,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () {
                      Navigator.pop(ctx);
                      _selectTab(2);
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text.rich(TextSpan(children: [
                              TextSpan(
                                  text:
                                  "Pending: $_pendingCount payment${_pendingCount == 1 ? '' : 's'} · ",
                                  style: _ts(15, lh: 22, c: z.secondary)),
                              TextSpan(
                                  text: "${_inr(held)} held",
                                  style: _ts(15,
                                      lh: 22, w: FontWeight.w600, c: z.primary)),
                            ])),
                          ),
                          Icon(Icons.chevron_right_rounded, color: z.muted),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              _PrimaryButton(
                  z: z, label: "Got it", onTap: () => Navigator.pop(ctx)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetRow(_Z z, IconData icon, String text, bool on) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        Icon(icon, size: 20, color: on ? z.primary : z.muted),
        const SizedBox(width: 12),
        Text(text,
            style: _ts(17, lh: 24, c: on ? z.primary : z.secondary)),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final isDark = context.watch<ThemeProvider>().isDark;
    final z = _Z(isDark);
    final user = auth.user;

    final balance = (user?.wallet?.balance ?? 0).toDouble();
    final offlineBalance = (user?.wallet?.offlineBalance ?? 0).toDouble();
    final held = (user?.wallet?.lockedBalance ?? 0).toDouble();

    // ASSUMPTION: "Available to spend" = online balance + offline pool,
    // minus what's held for un-synced payments. The slab never prints a
    // total that mixes available and held (P2). Change here if your
    // engine defines spendable differently.
    final available =
    (balance + offlineBalance - held).clamp(0, double.infinity).toDouble();

    final firstName = (user?.name.isNotEmpty == true)
        ? user!.name.split(' ').first
        : "there";
    final hour = DateTime.now().hour;
    final greeting = hour < 12
        ? "Good morning"
        : hour < 17
        ? "Good afternoon"
        : "Good evening";

    final canSend = !_walletLoading && available > 0;
    final showEmptyHint =
        !_walletLoading && available == 0 && held == 0 && !_txLoading && _recentTx.isEmpty;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        backgroundColor: z.canvas,
        extendBody: true,
        bottomNavigationBar: _BottomNav(
          z: z,
          pendingCount: _pendingCount,
          selectedIndex: _selectedIndex,
          onSelect: _selectTab,
        ),
        body: IndexedStack(
          index: _selectedIndex,
          children: [
            SafeArea(
              bottom: false,
              child: Column(
                children: [
                  // ── Header ─────────────────────────────────────────
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: _walletLoading
                              ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Block(z: z, width: 90, height: 14),
                              const SizedBox(height: 8),
                              _Block(z: z, width: 130, height: 20),
                            ],
                          )
                              : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(greeting,
                                  style: _ts(15, lh: 22, c: z.muted)),
                              Text(firstName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: _ts(20,
                                      lh: 26,
                                      w: FontWeight.w600,
                                      c: z.primary,
                                      ls: -0.01)),
                            ],
                          ),
                        ),
                        _ConnectivityPill(
                          z: z,
                          online: _isOnline,
                          syncing: _syncing,
                          onTap: _isOnline ? null : () => _openOfflineSheet(z, held),
                        ),
                      ],
                    ),
                  ),

                  Expanded(
                    child: RefreshIndicator(
                      color: z.primary,
                      backgroundColor: z.surface,
                      onRefresh: _handleRefresh,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // ── Wallet slab ───────────────────────────
                            _walletLoading
                                ? _SlabSkeleton(z: z)
                                : _WalletSlab(
                              z: z,
                              available: available,
                              held: held,
                              heldCount: _pendingCount,
                              visible: _balanceVisible,
                              onToggle: () => setState(
                                      () => _balanceVisible = !_balanceVisible),
                              onWhy: () => _selectTab(2),
                            ),
                            if (showEmptyHint) ...[
                              const SizedBox(height: 12),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: GestureDetector(
                                  onTap: _openReceive,
                                  child: Container(
                                    padding: const EdgeInsets.only(bottom: 1),
                                    decoration: BoxDecoration(
                                      border: Border(
                                          bottom: BorderSide(
                                              color: z.strong, width: 1)),
                                    ),
                                    child: Text("Receive money to get started",
                                        style: _ts(17,
                                            lh: 24,
                                            w: FontWeight.w600,
                                            c: z.primary)),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),

                            // ── Actions: one money button per screen ──
                            _MoneyButton(
                              z: z,
                              label: "Send money",
                              enabled: canSend,
                              onTap: () => _navigate(const SendScreen()),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: _SecondaryButton(
                                    z: z,
                                    icon: Icons.south_west_rounded,
                                    label: "Receive",
                                    onTap: _openReceive,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: _SecondaryButton(
                                    z: z,
                                    icon: Icons.qr_code_scanner_rounded,
                                    label: "Scan QR",
                                    onTap: () => _navigate(const ScannerScreen()),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // ── Pending strip / Offline band / Syncing ─
                            if (!_walletLoading) _statusBand(z, held),

                            const SizedBox(height: 32),

                            // ── Recent activity ───────────────────────
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Text("RECENT ACTIVITY",
                                    style: _ledgerHead(z.muted)),
                                InkWell(
                                  onTap: () => _selectTab(1),
                                  child: Container(
                                    constraints:
                                    const BoxConstraints(minHeight: 48),
                                    alignment: Alignment.centerRight,
                                    child: Container(
                                      padding: const EdgeInsets.only(bottom: 1),
                                      decoration: BoxDecoration(
                                        border: Border(
                                            bottom: BorderSide(
                                                color: z.strong, width: 1)),
                                      ),
                                      child: Text("View all",
                                          style: _ts(15,
                                              w: FontWeight.w600, c: z.primary)),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Container(
                              decoration: BoxDecoration(
                                color: z.surface,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: z.hairline),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: _txLoading
                                  ? Column(children: [
                                for (var i = 0; i < 3; i++) ...[
                                  _TxSkeleton(z: z),
                                  if (i != 2) Divider(height: 1, color: z.hairline),
                                ]
                              ])
                                  : _recentTx.isEmpty
                                  ? Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text(
                                    "No payments yet. Your activity will show here.",
                                    style: _ts(17, lh: 24, c: z.secondary)),
                              )
                                  : Column(children: [
                                for (var i = 0; i < _recentTx.length; i++) ...[
                                  _txRow(z, _recentTx[i],
                                      _resolveUserId(auth)),
                                  if (i != _recentTx.length - 1)
                                    Divider(
                                        height: 1,
                                        indent: 16,
                                        endIndent: 16,
                                        color: z.hairline),
                                ]
                              ]),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const HistoryScreen(),
            const PendingScreen(),
            const ProfileScreen(),
          ],
        ),
      ),
    );
  }

  // Offline band replaces the strip when offline (P3: a mode, not an error).
  Widget _statusBand(_Z z, double held) {
    if (!_isOnline) {
      final msg = _pendingCount > 0
          ? "$_pendingCount payment${_pendingCount == 1 ? '' : 's'} waiting to sync · ${_inr(held)} held."
          : "Payments still work.";
      return Material(
        color: z.offlineBg,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _openOfflineSheet(z, held),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BarsGlyph(color: z.offline, hollow: true, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Text.rich(TextSpan(children: [
                    TextSpan(
                        text: "You’re offline. ",
                        style: _ts(15, lh: 22, w: FontWeight.w600, c: z.primary)),
                    TextSpan(
                        text: msg,
                        style: _ts(15, lh: 22, c: z.secondary)),
                  ])),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_syncing) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: z.syncBg, borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            _Spinner(color: z.syncColor),
            const SizedBox(width: 12),
            Text(
                _pendingCount > 0 ? "Syncing $_pendingCount…" : "Syncing…",
                style: _ts(17, lh: 22, w: FontWeight.w600, c: z.primary)),
          ],
        ),
      );
    }

    if (_pendingCount > 0) {
      return Material(
        color: z.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: z.hairline),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _selectTab(2),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                _RingGlyph(color: z.pendingColor, track: z.strong, fraction: 0.5, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text("$_pendingCount waiting to sync · ${_inr(held)}",
                          style: _ts(17, lh: 22, w: FontWeight.w600, c: z.primary)),
                      Text("Sends automatically. No action needed.",
                          style: _ts(15, lh: 22, c: z.muted)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: z.muted),
              ],
            ),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  // ── Status mapping: backend → the six ZB-DS states ───────────────
  // ADJUST to your real status strings. Unknown never maps to Settled (P1).
  _S _mapStatus(WalletTransaction tx) {
    final s = tx.status.toLowerCase();
    if (s.contains('fail') || s.contains('reject')) return _S.failed;
    if (s.contains('complete') || s.contains('success') || s.contains('settled')) {
      return _S.settled;
    }
    if (s.contains('local') || s.contains('saved')) return _S.saved;
    if (s.contains('pending')) return _S.waiting;
    if (s.contains('sync')) return _S.syncing;
    return _S.processing;
  }

  String _timeLabel(DateTime t) {
    final local = t.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return DateFormat('HH:mm').format(local);
    if (diff == 1) return 'Yesterday';
    return DateFormat('d MMM').format(local);
  }

  Widget _txRow(_Z z, WalletTransaction tx, String? currentUserId) {
    final isReceived = tx.receiverId == currentUserId;
    final st = _mapStatus(tx);

    final personName = isReceived
        ? (tx.senderName.isNotEmpty && tx.senderName != "Unknown"
        ? tx.senderName
        : tx.senderId)
        : (tx.receiverName.isNotEmpty && tx.receiverName != "Unknown"
        ? tx.receiverName
        : tx.receiverId);

    final dir = isReceived
        ? "Received"
        : (tx.isOffline ? "Sent offline" : "Sent");
    final meta = "$dir · ${_timeLabel(tx.createdAt)}";

    final failed = st == _S.failed;
    final held = st == _S.saved || st == _S.waiting;
    final sign = failed ? "" : (isReceived ? "+" : "−");
    final amount = "$sign${_inr(tx.amount.toDouble())}";
    final amountColor = failed
        ? z.muted
        : (isReceived && st == _S.settled ? z.status(_S.settled) : z.primary);

    final word = switch (st) {
      _S.saved => "Saved on phone",
      _S.waiting => "Waiting to sync",
      _S.syncing => "Syncing",
      _S.processing => "Processing",
      _S.settled => "Settled",
      _S.failed => "Failed · returned",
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
              personName: personName,
              personPhone: "",
            ),
          ),
        );
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(personName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _ts(17, lh: 22, w: FontWeight.w600, c: z.primary)),
                  const SizedBox(height: 2),
                  Text(meta, style: _ts(13, lh: 18, c: z.muted)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(amount,
                    style: _ts(17, lh: 22, w: FontWeight.w600, c: amountColor)
                        .copyWith(
                        decoration: failed
                            ? TextDecoration.lineThrough
                            : TextDecoration.none)),
                // Pending amounts carry the 3px hatched underline
                if (held)
                  Container(
                    margin: const EdgeInsets.only(top: 1),
                    width: (amount.length * 9.5).clamp(36, 120).toDouble(),
                    height: 3,
                    child: CustomPaint(painter: _HatchPainter(z.pendingColor)),
                  )
                else
                  const SizedBox(height: 4),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _stateGlyph(z, st, color),
                    const SizedBox(width: 4),
                    Text(word,
                        style: _ts(13, lh: 18, w: FontWeight.w600, c: color)),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _stateGlyph(_Z z, _S st, Color color) => switch (st) {
    _S.settled => Icon(Icons.check_circle_rounded, size: 14, color: color),
    _S.failed => Icon(Icons.close_rounded, size: 14, color: color),
    _S.saved => _RingGlyph(color: color, track: z.strong, fraction: 0.25, size: 14),
    _S.waiting => _RingGlyph(color: color, track: z.strong, fraction: 0.5, size: 14),
    _ => _RingGlyph(color: color, track: z.strong, fraction: 0.25, size: 14),
  };
}

// ══════════════════════════════════════════════════════════════════
//  Wallet Slab
// ══════════════════════════════════════════════════════════════════
class _WalletSlab extends StatelessWidget {
  final _Z z;
  final double available;
  final double held;
  final int heldCount;
  final bool visible;
  final VoidCallback onToggle;
  final VoidCallback onWhy;

  const _WalletSlab({
    required this.z,
    required this.available,
    required this.held,
    required this.heldCount,
    required this.visible,
    required this.onToggle,
    required this.onWhy,
  });

  @override
  Widget build(BuildContext context) {
    const onSlab = Color(0xFFEEF1EC);
    const hatch = Color(0xFFB7BFC6);
    final total = available + held;
    final hasHeld = held > 0;
    final parts = _split(available, forcePaise: available == 0);
    final big = _ts(40, lh: 44, w: FontWeight.w600, c: onSlab, ls: -0.035);

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: z.slab,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                  child: Text("AVAILABLE TO SPEND", style: _ledgerHead(_ink400))),
              Semantics(
                button: true,
                label: visible ? "Hide balance" : "Show balance",
                child: InkResponse(
                  onTap: onToggle,
                  radius: 24,
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(
                        visible
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                        color: onSlab),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (visible)
            Semantics(
              label: "Available to spend ${_inr(available)}",
              child: ExcludeSemantics(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text("₹",
                          style: _ts(40 * 0.62,
                              w: FontWeight.w600, c: onSlab)),
                    ),
                    const SizedBox(width: 2),
                    Text.rich(TextSpan(children: [
                      TextSpan(text: parts.whole, style: big),
                      if (parts.paise.isNotEmpty)
                        TextSpan(
                            text: parts.paise,
                            style: big.copyWith(color: _ink400)),
                    ])),
                  ],
                ),
              ),
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text("₹",
                      style: _ts(40 * 0.62, w: FontWeight.w600, c: _ink400)),
                ),
                const SizedBox(width: 10),
                Text("••••••", style: big.copyWith(color: _ink400, letterSpacing: 4)),
              ],
            ),
          const SizedBox(height: 16),

          // Split bar: volt = available, hatch = held (24px floor)
          LayoutBuilder(builder: (context, c) {
            final w = c.maxWidth;
            Widget track() => Container(
              height: 6,
              decoration: BoxDecoration(
                  color: _ink800, borderRadius: BorderRadius.circular(3)),
            );
            if (!visible || (available == 0 && !hasHeld)) return track();
            if (!hasHeld) {
              return Container(
                height: 6,
                decoration: BoxDecoration(
                    color: _volt, borderRadius: BorderRadius.circular(3)),
              );
            }
            final heldW = (w * (held / total)).clamp(24.0, w);
            final availW = (w - heldW - 3).clamp(0.0, w);
            return SizedBox(
              height: 6,
              child: Row(
                children: [
                  if (availW > 0)
                    Container(
                      width: availW,
                      decoration: BoxDecoration(
                          color: _volt,
                          borderRadius: BorderRadius.circular(3)),
                    ),
                  if (availW > 0) const SizedBox(width: 3),
                  SizedBox(
                    width: heldW,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: CustomPaint(
                          painter: _HatchPainter(hatch), size: Size(heldW, 6)),
                    ),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 16),
          Container(height: 1, color: const Color(0xFF26323D)),
          const SizedBox(height: 14),

          if (!visible)
            Text("Held amount hidden too. Tap the eye to show.",
                style: _ts(13, lh: 18, c: _ink400))
          else if (!hasHeld)
            Text("Nothing held. All funds are spendable.",
                style: _ts(13, lh: 18, c: _ink400))
          else
            Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: CustomPaint(painter: _HatchPainter(hatch)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    heldCount > 0
                        ? "${_inr(held)} held for $heldCount payment${heldCount == 1 ? '' : 's'}"
                        : "${_inr(held)} held",
                    style: _ts(15, lh: 22, c: onSlab),
                  ),
                ),
                InkWell(
                  onTap: onWhy,
                  child: Container(
                    constraints:
                    const BoxConstraints(minHeight: 40, minWidth: 48),
                    alignment: Alignment.centerRight,
                    child: Text("Why?", style: _ts(13, lh: 18, c: _ink400)),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _SlabSkeleton extends StatelessWidget {
  final _Z z;
  const _SlabSkeleton({required this.z});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
          color: z.slab, borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text("AVAILABLE TO SPEND", style: _ledgerHead(_ink400)),
          const SizedBox(height: 16),
          Container(
            width: 190,
            height: 44,
            decoration: BoxDecoration(
                color: _ink800, borderRadius: BorderRadius.circular(8)),
          ),
          const SizedBox(height: 24),
          Container(
            height: 6,
            decoration: BoxDecoration(
                color: _ink800, borderRadius: BorderRadius.circular(3)),
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Buttons (52 · radius 12 · flat)
// ══════════════════════════════════════════════════════════════════
class _MoneyButton extends StatelessWidget {
  final _Z z;
  final String label;
  final bool enabled;
  final VoidCallback onTap;
  const _MoneyButton(
      {required this.z,
        required this.label,
        required this.enabled,
        required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fg = enabled ? _ink950 : z.muted;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Material(
        color: enabled ? _volt : z.sunken,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: enabled ? onTap : null,
          child: SizedBox(
            height: 52,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.north_east_rounded, size: 20, color: fg),
                const SizedBox(width: 10),
                Text(label, style: _ts(17, w: FontWeight.w600, c: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SecondaryButton extends StatelessWidget {
  final _Z z;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _SecondaryButton(
      {required this.z,
        required this.icon,
        required this.label,
        required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: z.primary, width: 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: z.primary),
                const SizedBox(width: 8),
                Text(label, style: _ts(17, w: FontWeight.w600, c: z.primary)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final _Z z;
  final String label;
  final VoidCallback onTap;
  const _PrimaryButton({required this.z, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: z.primary,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          height: 52,
          width: double.infinity,
          child: Center(
              child: Text(label,
                  style: _ts(17, w: FontWeight.w600, c: z.onPrimary))),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Connectivity pill · glyph + word, always
// ══════════════════════════════════════════════════════════════════
class _ConnectivityPill extends StatelessWidget {
  final _Z z;
  final bool online;
  final bool syncing;
  final VoidCallback? onTap;
  const _ConnectivityPill(
      {required this.z,
        required this.online,
        required this.syncing,
        this.onTap});

  @override
  Widget build(BuildContext context) {
    final Color bg;
    final Color fg;
    final String word;
    final Widget glyph;
    BoxBorder? border;

    if (!online) {
      bg = z.offlineBg;
      fg = z.offline;
      word = "Offline";
      glyph = _BarsGlyph(color: z.offline, hollow: true, size: 16);
    } else if (syncing) {
      bg = z.syncBg;
      fg = z.syncColor;
      word = "Syncing";
      glyph = _Spinner(color: z.syncColor, size: 14);
    } else {
      bg = z.surface;
      fg = z.primary;
      word = "Online";
      glyph = _BarsGlyph(color: z.primary, hollow: false, size: 16);
      border = Border.all(color: z.hairline);
    }

    return Semantics(
      button: onTap != null,
      label: "Connection: $word",
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
                color: bg, borderRadius: BorderRadius.circular(16), border: border),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                glyph,
                const SizedBox(width: 6),
                Text(word, style: _ts(13, lh: 16, w: FontWeight.w500, c: fg)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
//  Floating glassmorphism bottom navigation · 4 destinations
// ══════════════════════════════════════════════════════════════════
class _BottomNav extends StatelessWidget {
  final _Z z;
  final int pendingCount;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  const _BottomNav({
    required this.z,
    required this.pendingCount,
    required this.selectedIndex,
    required this.onSelect,
  });

  static const Color _lime = Color(0xFFC6F36B);
  // static const Color _lime = Color(0xFF0074E4);

  static const List<_NavItem> _items = [
    _NavItem('Home', Icons.home_outlined, Icons.home_rounded),
    _NavItem('Activity', Icons.receipt_long_outlined, Icons.receipt_long_rounded),
    _NavItem('Pending', Icons.sync_outlined, Icons.sync_rounded),
    _NavItem('Profile', Icons.person_outline_rounded, Icons.person_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = z.d;
    final glassColor = isDark
        ? const Color(0xFF18212B).withOpacity(0.1)
        : Colors.white.withOpacity(0.1);
        // ? Colors.white.withOpacity(0.72)
        // : const Color(0xFF18212B).withOpacity(0.84);
    final rimColor = isDark
        ? Colors.white.withOpacity(0.20)
        : Colors.white.withOpacity(0.95);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(40),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
            child: Container(
              height: 76,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
              decoration: BoxDecoration(
                color: glassColor,
                borderRadius: BorderRadius.circular(40),
                border: Border.all(color: rimColor, width: 1.2),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(isDark ? 0.24 : 0.07),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                  BoxShadow(
                    color: _lime.withOpacity(isDark ? 0.07 : 0.10),
                    blurRadius: 24,
                    spreadRadius: -8,
                  ),
                ],
              ),
              child: Row(
                children: List.generate(
                  _items.length,
                      (index) => _buildItem(context, index, isDark),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildItem(BuildContext context, int index, bool isDark) {
    final item = _items[index];
    final selected = selectedIndex == index;

    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: item.label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelect(index),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOutCubic,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: selected ? _lime : Colors.transparent,
              borderRadius: BorderRadius.circular(32),
              boxShadow: selected
                  ? [
                BoxShadow(
                  color: _lime.withOpacity(0.38),
                  blurRadius: 15,
                  spreadRadius: 1,
                  offset: const Offset(0, 2),
                ),
              ]
                  : const [],
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.max,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      transitionBuilder: (child, animation) =>
                          ScaleTransition(scale: animation, child: child),
                      child: Icon(
                        selected ? item.activeIcon : item.icon,
                        key: ValueKey('$index-$selected'),
                        size: 23,
                        color: selected ? const Color(0xFF0E151C) : z.muted,
                      ),
                    ),
                    if (index == 2 && pendingCount > 0)
                      Positioned(
                        right: -9,
                        top: -6,
                        child: Container(
                          constraints: const BoxConstraints(
                            minWidth: 17,
                            minHeight: 17,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: selected
                                ? const Color(0xFF0E151C)
                                : _lime,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isDark
                                  ? const Color(0xFF18212B)
                                  : Colors.white,
                              width: 1,
                            ),
                          ),
                          child: Text(
                            pendingCount > 99 ? '99+' : '$pendingCount',
                            style: TextStyle(
                              color: selected
                                  ? _lime
                                  : const Color(0xFF0E151C),
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 180),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? const Color(0xFF0E151C)
                        : z.muted,
                  ),
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  final String label;
  final IconData icon;
  final IconData activeIcon;

  const _NavItem(this.label, this.icon, this.activeIcon);
}

// ══════════════════════════════════════════════════════════════════
//  Skeletons — flat blocks, no shimmer sweep, no gradient
// ══════════════════════════════════════════════════════════════════
class _Block extends StatelessWidget {
  final _Z z;
  final double width;
  final double height;
  const _Block({required this.z, required this.width, required this.height});

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
        color: z.sunken, borderRadius: BorderRadius.circular(4)),
  );
}

class _TxSkeleton extends StatelessWidget {
  final _Z z;
  const _TxSkeleton({required this.z});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Block(z: z, width: 120, height: 16),
              const SizedBox(height: 8),
              _Block(z: z, width: 160, height: 12),
            ],
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _Block(z: z, width: 56, height: 16),
            const SizedBox(height: 8),
            _Block(z: z, width: 80, height: 12),
          ],
        ),
      ],
    ),
  );
}

// ══════════════════════════════════════════════════════════════════
//  Glyphs & painters
// ══════════════════════════════════════════════════════════════════
class _Spinner extends StatelessWidget {
  final Color color;
  final double size;
  const _Spinner({required this.color, this.size = 20});

  @override
  Widget build(BuildContext context) {
    // Reduced motion: ring spin stops, shown static.
    if (MediaQuery.of(context).disableAnimations) {
      return _RingGlyph(color: color, track: color.withOpacity(0.25), fraction: 0.25, size: size);
    }
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(
          strokeWidth: 2, color: color, backgroundColor: color.withOpacity(0.2)),
    );
  }
}

/// Settlement-ring glyph: arc fills only as far as the truth.
class _RingGlyph extends StatelessWidget {
  final Color color;
  final Color track;
  final double fraction;
  final double size;
  const _RingGlyph(
      {required this.color,
        required this.track,
        required this.fraction,
        required this.size});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _RingPainter(color, track, fraction)),
  );
}

class _RingPainter extends CustomPainter {
  final Color color;
  final Color track;
  final double fraction;
  const _RingPainter(this.color, this.track, this.fraction);

  @override
  void paint(Canvas canvas, Size size) {
    final sw = (size.width * 0.14).clamp(1.8, 3.5);
    final rect = Rect.fromLTWH(sw / 2, sw / 2, size.width - sw, size.height - sw);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, 0, 6.2832, false, p..color = track);
    canvas.drawArc(rect, -1.5708, 6.2832 * fraction, false, p..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.color != color || o.track != track || o.fraction != fraction;
}

/// Signal bars from the mark. Hollow = signal absent, with the Baseline.
class _BarsGlyph extends StatelessWidget {
  final Color color;
  final bool hollow;
  final double size;
  const _BarsGlyph({required this.color, required this.hollow, required this.size});

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _BarsPainter(color, hollow)),
  );
}

class _BarsPainter extends CustomPainter {
  final Color color;
  final bool hollow;
  const _BarsPainter(this.color, this.hollow);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final barW = s * 0.17;
    final gap = s * 0.08;
    final total = barW * 4 + gap * 3;
    final left = (s - total) / 2;
    final bottom = hollow ? s * 0.82 : s * 0.92;
    const hs = [0.28, 0.46, 0.64, 0.84];
    final fill = Paint()..color = color;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (var i = 0; i < 4; i++) {
      final h = s * hs[i] * (hollow ? 0.84 : 0.92);
      final r = RRect.fromRectAndRadius(
        Rect.fromLTWH(left + i * (barW + gap), bottom - h, barW, h),
        const Radius.circular(1),
      );
      canvas.drawRRect(r, hollow ? line : fill);
    }
    if (hollow) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(left, s * 0.90, total, 1.6), const Radius.circular(1)),
        fill,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) => o.color != color || o.hollow != hollow;
}

/// The hatch: "held, not spendable". 135° · 1.5px lines · 7px apart.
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
    for (double x = -size.height; x < size.width + size.height; x += step) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter o) => o.color != color;
}
