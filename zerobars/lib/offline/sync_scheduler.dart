import 'dart:math';

/// Decides WHEN the app should try to sync queued offline payments.
///
/// The old monitor only synced when the connection flipped offline -> online.
/// If that one attempt failed (server cold-starting, brief outage, timeout) the
/// payments stayed queued until the connection flipped again, which could be
/// never. It also never synced a payment queued while the phone had internet
/// but the server was unreachable, nor a queue left over from a previous run.
///
/// Rules:
///  - nothing pending            -> never sync, forget any backoff
///  - just came online, pending  -> sync now, backoff reset
///  - a sync failed               -> retry after 5s, 15s, 45s, 2m, then every 5m
///                                  (+-20% jitter so phones do not all retry at
///                                  the same instant after a server outage)
///  - a sync worked but some payments remain queued (for example "not enough
///    offline balance yet") -> look again in 5 minutes, not every few seconds
class SyncScheduler {
  SyncScheduler({DateTime Function()? now, Random? random})
      : _now = now ?? DateTime.now,
        _random = random ?? Random();

  static const retrySteps = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 45),
    Duration(minutes: 2),
    Duration(minutes: 5),
  ];
  static const stillPendingInterval = Duration(minutes: 5);

  final DateTime Function() _now;
  final Random _random;
  int _failures = 0;
  DateTime? _nextAttemptAt;

  int get failures => _failures;

  /// Should a sync be attempted right now?
  bool shouldAttempt({required bool cameOnline, required bool hasPending}) {
    if (!hasPending) {
      reset();
      return false;
    }
    if (cameOnline) {
      reset();
      return true;
    }
    final at = _nextAttemptAt;
    return at == null || !_now().isBefore(at);
  }

  /// A sync attempt failed in a way that may succeed later.
  void recordFailure() {
    _failures++;
    _nextAttemptAt = _now().add(delayAfterFailures(_failures));
  }

  /// A sync round completed. [itemsRemain] = some payments are still queued.
  void recordSuccess({required bool itemsRemain}) {
    _failures = 0;
    _nextAttemptAt = itemsRemain ? _now().add(stillPendingInterval) : null;
  }

  void reset() {
    _failures = 0;
    _nextAttemptAt = null;
  }

  /// Wait after the [failures]-th failure in a row, with jitter.
  Duration delayAfterFailures(int failures) {
    final index = min(max(failures, 1), retrySteps.length) - 1;
    final base = retrySteps[index];
    final factor = 0.8 + _random.nextDouble() * 0.4; // 0.8 .. 1.2
    return Duration(milliseconds: (base.inMilliseconds * factor).round());
  }
}
