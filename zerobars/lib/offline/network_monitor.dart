import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'sync_engine.dart';
import 'sync_scheduler.dart';
import 'dart:async';
import 'dart:io';

/// Combines connectivity_plus listener + periodic real internet check, and
/// keeps trying to sync queued offline payments until they are sent.
/// WHEN to sync is decided by [SyncScheduler] (immediately after reconnecting,
/// retries with backoff after a failure, and for payments queued while the
/// phone had internet but the server was unreachable).
class NetworkMonitor {
  final SyncEngine syncEngine;
  final SyncScheduler _scheduler;
  bool _checking = false;
  bool _lastKnownOnline = false;
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  Timer? _pollingTimer;
  Future<void> Function()? _fetchWallet;

  NetworkMonitor(this.syncEngine, {SyncScheduler? scheduler})
      : _scheduler = scheduler ?? SyncScheduler();

  void start(Future<void> Function() fetchWallet) async {
    _fetchWallet = fetchWallet;

    _lastKnownOnline = await _hasRealInternet();
    debugPrint("NETWORK MONITOR STARTED — initial: ${_lastKnownOnline ? 'ONLINE' : 'OFFLINE'}");

    // 1. connectivity_plus listener (catches most cases)
    _subscription = Connectivity().onConnectivityChanged.listen((results) async {
      await _checkAndSync();
    });

    // 2. Poll: also drives retries after a failed sync, and picks up a queue
    //    left over from a previous run when the app starts already online.
    _pollingTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      await _checkAndSync();
    });
  }

  Future<void> _checkAndSync() async {
    if (_checking) return; // the listener and the timer can fire together
    _checking = true;
    try {
      final isConnected = await _hasRealInternet();
      final cameOnline = isConnected && !_lastKnownOnline;
      if (isConnected != _lastKnownOnline) {
        debugPrint("Network changed: ${isConnected ? 'ONLINE' : 'OFFLINE'}");
      }
      _lastKnownOnline = isConnected;
      if (!isConnected) return;

      final hasPending = await syncEngine.hasPending();
      if (!_scheduler.shouldAttempt(
        cameOnline: cameOnline,
        hasPending: hasPending,
      )) {
        return;
      }

      debugPrint("Syncing queued payments (failures so far: ${_scheduler.failures})");
      final result = await syncEngine.syncPendingTransactions();
      debugPrint("AUTO SYNC: $result");

      if (result["success"] == true) {
        final remaining = (result["remaining"] as int?) ?? 0;
        _scheduler.recordSuccess(itemsRemain: remaining > 0);
        await _fetchWallet?.call();
      } else if (result["retry"] == true) {
        _scheduler.recordFailure();
      } else if (result["empty"] == true) {
        _scheduler.reset();
      } else {
        // Not retryable right now (for example the sign-in expired): look
        // again later instead of every few seconds.
        _scheduler.recordSuccess(itemsRemain: true);
      }
    } finally {
      _checking = false;
    }
  }

  Future<bool> _hasRealInternet() async {
    try {
      final result = await InternetAddress.lookup('google.com')
          .timeout(const Duration(seconds: 3));
      return result.isNotEmpty && result[0].rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  // Call this from your UI to get current status instantly
  Future<bool> isOnline() => _hasRealInternet();

  void stop() {
    _subscription?.cancel();
    _pollingTimer?.cancel();
  }
}