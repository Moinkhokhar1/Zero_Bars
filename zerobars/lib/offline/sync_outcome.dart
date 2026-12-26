/// What to do with a queued offline payment, given the status the server
/// returned for it in POST /sync/transactions.
enum SyncOutcome {
  /// Money moved (or already had): remove from the queue and unlock.
  settled,

  /// Older than the server's 48h window: it can never settle, the sender keeps
  /// the money. Remove and unlock.
  expired,

  /// The server refused it permanently. Retrying can never succeed (the
  /// signature or fields are fixed), so keeping it only locks the sender's
  /// money forever. Remove, unlock, and tell the user.
  rejected,

  /// Might still succeed later: keep it queued.
  retry,
}

const _settledStatuses = {'synced', 'duplicate'};
const _rejectedStatuses = {'invalid_signature', 'invalid_transaction', 'forbidden'};

/// Statuses deliberately NOT final (they return [SyncOutcome.retry]):
///  - no_public_key: the server has no key for the sender yet; registering it
///    fixes this.
///  - insufficient_offline_balance / release_pending: the sender may top up,
///    or cancel the release; the server ends these by itself with `expired`
///    after 48h, so they cannot stay queued forever.
///  - failed (server error), and any status this app does not know: safer to
///    keep the payment than to delete it on a guess.
SyncOutcome classifyServerStatus(Object? status) {
  if (status is! String) return SyncOutcome.retry;
  if (_settledStatuses.contains(status)) return SyncOutcome.settled;
  if (status == 'expired') return SyncOutcome.expired;
  if (_rejectedStatuses.contains(status)) return SyncOutcome.rejected;
  return SyncOutcome.retry;
}

class SyncPartition {
  /// Settled or expired payments: remove from the queue and unlock.
  final List<Map<String, dynamic>> finished;

  /// Permanently refused payments (each copy carries `rejectedStatus`).
  final List<Map<String, dynamic>> rejected;

  /// Payments to keep queued, in their original order.
  final List<Map<String, dynamic>> remaining;

  const SyncPartition({
    required this.finished,
    required this.rejected,
    required this.remaining,
  });
}

/// Splits the queue by the server's per-payment answer. A payment the server
/// did not answer for (missing or malformed entry) stays queued.
SyncPartition partitionSyncResults({
  required List<Map<String, dynamic>> queued,
  required List<dynamic> results,
}) {
  final statusById = <String, Object?>{};
  for (final result in results) {
    if (result is Map && result['txId'] is String) {
      statusById[result['txId'] as String] = result['status'];
    }
  }

  final finished = <Map<String, dynamic>>[];
  final rejected = <Map<String, dynamic>>[];
  final remaining = <Map<String, dynamic>>[];

  for (final tx in queued) {
    final status = statusById[tx['txId']];
    switch (classifyServerStatus(status)) {
      case SyncOutcome.settled:
      case SyncOutcome.expired:
        finished.add(tx);
      case SyncOutcome.rejected:
        rejected.add({...tx, 'rejectedStatus': status});
      case SyncOutcome.retry:
        remaining.add(tx);
    }
  }
  return SyncPartition(finished: finished, rejected: rejected, remaining: remaining);
}
