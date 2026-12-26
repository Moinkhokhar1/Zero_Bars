import '../providers/auth_provider.dart';
import 'pending_queue.dart';

/// Client-side guard for offline spending. The server re-checks the real
/// offline balance at sync time; this only stops the user from queueing more
/// than they hold.
///
/// "Held" funds are the sum of the queued, un-synced payments (see
/// [PendingQueue]). Nothing is stored separately, so there is nothing to
/// lock, unlock or get out of step.
class WalletEngine {
  final AuthProvider authProvider;

  WalletEngine(this.authProvider);

  /// Can [amount] be spent offline given what the queue already holds?
  /// Reads the queue fresh each time (not a cached number).
  Future<Map<String, dynamic>> checkOfflineFunds(
    num amount, {
    String? senderId,
  }) async {
    final wallet = authProvider.user?.wallet;
    if (wallet == null) {
      return {"success": false, "message": "Wallet not found"};
    }

    final id = senderId ?? PendingQueue.senderIdFor(authProvider.user);
    final held = id == null ? 0 : await PendingQueue.lockedAmount(id);

    final free =
        PendingQueue.toCents(wallet.offlineBalance) - PendingQueue.toCents(held);
    if (PendingQueue.toCents(amount) > free) {
      return {
        "success": false,
        "message": "Insufficient offline wallet balance. Recharge your "
            "offline wallet to make offline payments.",
      };
    }
    return {"success": true};
  }

  /// Re-derives the held amount from the queue and updates the wallet the UI
  /// shows. Call after the queue changes.
  Future<void> syncLocked({String? senderId}) async {
    final wallet = authProvider.user?.wallet;
    if (wallet == null) return;

    final id = senderId ?? PendingQueue.senderIdFor(authProvider.user);
    final held = id == null ? 0 : await PendingQueue.lockedAmount(id);

    if (held != wallet.lockedBalance) {
      authProvider.setUserWallet(wallet.copyWith(lockedBalance: held));
    }
  }
}
