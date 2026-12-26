import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';
import '../services/key_management_service.dart';
import 'pending_queue.dart';
import 'sync_outcome.dart';
import 'tx_signing.dart';
import 'wallet_engine.dart';

class SyncEngine {
  final AuthProvider authProvider;
  final WalletEngine walletEngine;

  SyncEngine(this.authProvider, this.walletEngine);

  Future<void> _waitForHydration() async {
    if (authProvider.hydrated) return;
    final completer = Completer<void>();
    void listener() {
      if (authProvider.hydrated) {
        authProvider.removeListener(listener);
        if (!completer.isCompleted) completer.complete();
      }
    }
    authProvider.addListener(listener);
    Timer(const Duration(seconds: 4), () {
      authProvider.removeListener(listener);
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  // Resolves the correct sender ID — same logic as TransactionEngine
  // TransactionEngine uses wallet.extra['user_id'] as senderId
  String? _resolveSenderId() {
    final user = authProvider.user;
    if (user == null) return null;

    // Priority 1: wallet user_id (same as TransactionEngine uses)
    final walletUserId = user.wallet?.extra['user_id'];
    if (walletUserId != null) return walletUserId.toString();

    // Priority 2: user.id
    return user.id;
  }

  /// True if there is at least one queued payment waiting to sync.
  Future<bool> hasPending() async {
    final senderId = _resolveSenderId();
    if (senderId == null) return false;
    return (await PendingQueue.count(senderId)) > 0;
  }

  static const _retryMessage =
      "Couldn’t reach the server. Your payments are safe on your phone and "
      "we’ll keep trying.";

  static Future<Map<String, dynamic>>? _inFlight;

  /// Result keys: `success`; `message`; `retry` (true = failed in a way that may
  /// work later, so try again); `empty` (nothing was queued); `remaining`
  /// (payments still queued after a successful round); `rejected`.
  ///
  /// Only one sync runs at a time. A second caller (the background monitor and
  /// the Sync button, say) gets the same result instead of sending the same
  /// payments twice.
  Future<Map<String, dynamic>> syncPendingTransactions() {
    return _inFlight ??=
        _syncPendingTransactions().whenComplete(() => _inFlight = null);
  }

  Future<Map<String, dynamic>> _syncPendingTransactions() async {
    try {
      await _waitForHydration();

      // Use same ID resolution as TransactionEngine to find the right key
      final senderId = _resolveSenderId();

      if (senderId == null) {
        return {"success": false, "message": "User not found"};
      }

      // This must match the key used in TransactionEngine:
      // "pending_transactions_$senderId"
      final storageKey = "pending_transactions_$senderId";

      debugPrint("SYNC STORAGE KEY: $storageKey");

      final data = await StorageService.getItem(storageKey);
      final List<dynamic> transactions = data != null ? jsonDecode(data) : [];

      debugPrint("SYNC TXS COUNT: ${transactions.length}");

      if (transactions.isEmpty) {
        return {
          "success": false,
          "message": "No pending transactions",
          "empty": true,
        };
      }

      // The server verifies each payment against the sender's registered
      // public key, so make sure it has ours before sending anything.
      final keyRegistered =
          await KeyManagementService.instance.registerWithServer(force: true);
      if (!keyRegistered) {
        return {
          "success": false,
          "message": _retryMessage,
          "retry": true,
        };
      }

      // Payments queued before the Ed25519 upgrade carry an old shared-secret
      // signature the server now rejects. Sign those once with the device key;
      // anything already signed with Ed25519 is sent exactly as stored and is
      // never re-signed.
      final resignedTransactions = <Map<String, dynamic>>[];
      for (final tx in transactions) {
        final map = Map<String, dynamic>.from(tx as Map);
        if (isLegacySignature(map['signature'] as String?)) {
          map['signature'] = await signOfflineTransaction(
            txId: map['txId'] as String,
            sender: map['sender'].toString(),
            receiver: map['receiver'].toString(),
            amount: map['amount'] as num,
            timestamp: map['timestamp'] as int,
            nonce: map['nonce'] as int,
          );
        }
        resignedTransactions.add(map);
      }

      // (The upgraded signatures are not written back. Ed25519 is deterministic,
      // so they are recomputed identically on every attempt, and writing a
      // snapshot back would erase any payment created in the meantime.)

      // The nonce is a 63-bit number; as a JSON number it would lose digits in
      // the server's JavaScript. Send it as a string (storage keeps the int).
      final uploadTransactions = resignedTransactions
          .map((tx) => {...tx, "nonce": tx["nonce"].toString()})
          .toList();

      final response = await ApiService.instance.post(
        "/sync/transactions",
        data: {"transactions": uploadTransactions},
        // The default 10s is shorter than a sleeping server needs to wake up.
        // Settlement is idempotent, so if this times out after the server did
        // finish, the retry just gets "duplicate" and cleans up.
        options: Options(
          sendTimeout: const Duration(seconds: 60),
          receiveTimeout: const Duration(seconds: 60),
        ),
      );

      debugPrint("SYNC RESPONSE: ${response.data}");

      final results = response.data["results"] as List<dynamic>;

      // Decide per payment: settled/expired and permanently rejected ones leave
      // the queue (and release their local lock); everything else stays.
      final partition = partitionSyncResults(
        queued: resignedTransactions,
        results: results,
      );
      debugPrint(
        "SYNC: ${partition.finished.length} finished, "
        "${partition.rejected.length} rejected, "
        "${partition.remaining.length} still queued",
      );

      final leaving = [...partition.finished, ...partition.rejected];
      if (leaving.isNotEmpty) {
        // Remove only the payments that left, from the queue as it is NOW.
        await PendingQueue.removeByIds(senderId, {
          for (final tx in leaving) tx["txId"] as String,
        });

        // The held amount is derived from the queue we just updated, so it is
        // always consistent with it and re-running this can never release a
        // payment's funds twice.
        await walletEngine.syncLocked(senderId: senderId);

        if (partition.rejected.isNotEmpty) {
          await _recordRejected(senderId, partition.rejected);
        }
      }

      return {
        "success": true,
        "data": response.data,
        "rejected": partition.rejected,
        "remaining": partition.remaining.length,
      };
    } on DioException catch (error) {
      debugPrint("SYNC NETWORK ERROR: $error");
      final status = error.response?.statusCode;
      if (status == 401 || status == 403) {
        // Retrying cannot help until the user signs in again.
        return {
          "success": false,
          "message": "Please sign in again to send your saved payments.",
          "retry": false,
        };
      }
      return {"success": false, "message": _retryMessage, "retry": true};
    } catch (error) {
      debugPrint("SYNC FULL ERROR: $error");
      return {"success": false, "message": _retryMessage, "retry": true};
    }
  }

  /// Keeps the last 50 permanently refused payments so the app can show the
  /// user what was cancelled. Best effort: never lets history break a sync.
  Future<void> _recordRejected(
    String senderId,
    List<Map<String, dynamic>> rejected,
  ) async {
    try {
      final key = "rejected_transactions_$senderId";
      final raw = await StorageService.getItem(key);
      final List<dynamic> history = raw != null ? jsonDecode(raw) : [];
      final now = DateTime.now().millisecondsSinceEpoch;
      history.addAll(rejected.map((tx) => {...tx, "rejectedAt": now}));
      final kept =
          history.length > 50 ? history.sublist(history.length - 50) : history;
      await StorageService.setItem(key, jsonEncode(kept));
    } catch (e) {
      debugPrint("Could not record rejected payments: $e");
    }
  }
}
