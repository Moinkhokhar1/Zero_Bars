import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/user.dart';
import '../services/storage_service.dart';

/// The queue of offline payments waiting to sync, and the amount it holds.
///
/// The "held for un-synced payments" figure used to be stored separately
/// (in memory, in secure storage and in SharedPreferences) and the copies drifted
/// apart, so a wallet refresh reset it to 0 and the same offline balance could
/// be spent twice. It is now DERIVED from the queue every time it is needed.
/// The queue is the only thing persisted, so the held amount cannot drift, cannot
/// be reset by a refresh, and can never be released twice.
class PendingQueue {
  PendingQueue._();

  static String keyFor(String senderId) => 'pending_transactions_$senderId';

  /// Same rule SyncEngine and the payment screens use to pick the queue key.
  static String? senderIdFor(AppUser? user) {
    if (user == null) return null;
    final fromWallet = user.wallet?.extra['user_id'];
    return fromWallet != null ? fromWallet.toString() : user.id;
  }

  /// Whole cents, so amounts like 0.1 + 0.2 add up exactly.
  static int toCents(num amount) => (amount * 100).round();

  /// Total of every payment in [queue]. Entries that are not maps, or whose
  /// amount is missing, non-numeric, non-finite or not positive, add nothing.
  static num sumAmounts(Iterable<dynamic> queue) {
    var cents = 0;
    for (final entry in queue) {
      if (entry is! Map) continue;
      final raw = entry['amount'];
      final amount = raw is num ? raw : num.tryParse(raw?.toString() ?? '');
      if (amount == null || !amount.isFinite || amount <= 0) continue;
      cents += toCents(amount);
    }
    return cents % 100 == 0 ? cents ~/ 100 : cents / 100;
  }

  static Future<void> _tail = Future.value();

  /// Runs [action] after every earlier [exclusive] call has finished (even if
  /// one of them threw). Everything that changes the queue goes through this,
  /// so "check funds, then add" and "remove synced payments" can never
  /// interleave and lose or double-count a payment.
  static Future<T> exclusive<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// [queue] without the payments whose txId is in [txIds].
  static List<dynamic> withoutIds(List<dynamic> queue, Set<String> txIds) {
    return queue
        .where((entry) => !(entry is Map && txIds.contains(entry['txId'])))
        .toList();
  }

  /// Removes the given payments from [senderId]'s queue.
  ///
  /// It re-reads the queue instead of writing back an earlier snapshot: a
  /// payment created while a sync was waiting on the network is not in that
  /// snapshot, and writing the snapshot back would silently erase it.
  static Future<void> removeByIds(String senderId, Set<String> txIds) {
    return exclusive(() async {
      final raw = await StorageService.getItem(keyFor(senderId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final kept = withoutIds(decoded, txIds);
      if (kept.isEmpty) {
        await StorageService.removeItem(keyFor(senderId));
      } else {
        await StorageService.setItem(keyFor(senderId), jsonEncode(kept));
      }
    });
  }

  /// How many payments [senderId] has waiting to sync.
  static Future<int> count(String senderId) async {
    try {
      final raw = await StorageService.getItem(keyFor(senderId));
      if (raw == null) return 0;
      final decoded = jsonDecode(raw);
      return decoded is List ? decoded.whereType<Map>().length : 0;
    } catch (e) {
      debugPrint('PENDING QUEUE COUNT ERROR: $e');
      return 0;
    }
  }

  /// Amount currently held by [senderId]'s queued payments.
  static Future<num> lockedAmount(String senderId) async {
    try {
      final raw = await StorageService.getItem(keyFor(senderId));
      if (raw == null) return 0;
      final decoded = jsonDecode(raw);
      return decoded is List ? sumAmounts(decoded) : 0;
    } catch (e) {
      debugPrint('PENDING QUEUE READ ERROR: $e');
      return 0;
    }
  }
}

/// Removes the old copies of the held amount (`local_wallet` in secure storage
/// and SharedPreferences, and the user copy in secure storage), which nothing
/// reads any more. Safe to call repeatedly.
Future<void> clearLegacyWalletCache() async {
  try {
    const secure = FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    );
    await secure.delete(key: 'local_wallet');
    await secure.delete(key: 'user');
    await StorageService.removeItem('local_wallet');
  } catch (e) {
    debugPrint('LEGACY WALLET CACHE CLEANUP ERROR: $e');
  }
}
