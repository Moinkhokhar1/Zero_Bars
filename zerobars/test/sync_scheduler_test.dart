import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:zerobars/offline/sync_scheduler.dart';

void main() {
  late DateTime clock;
  late SyncScheduler scheduler;

  void advance(Duration d) => clock = clock.add(d);

  setUp(() {
    clock = DateTime(2026, 12, 21, 9);
    scheduler = SyncScheduler(now: () => clock, random: Random(1));
  });

  test('nothing pending: never sync', () {
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: false), isFalse);
    expect(scheduler.shouldAttempt(cameOnline: true, hasPending: false), isFalse);
  });

  test('pending and just came online: sync now', () {
    expect(scheduler.shouldAttempt(cameOnline: true, hasPending: true), isTrue);
  });

  test('pending at startup (already online, no state change): sync now', () {
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isTrue);
  });

  test('a failed sync is retried later, with growing waits that cap at 5 minutes', () {
    for (var i = 1; i <= 8; i++) {
      scheduler.recordFailure();
      final base = SyncScheduler.retrySteps[min(i, SyncScheduler.retrySteps.length) - 1];
      final longestWait = (base.inMilliseconds * 1.2).ceil();

      // Not due immediately...
      expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isFalse,
          reason: 'failure #$i');
      // ...and due once the longest possible wait has passed.
      advance(Duration(milliseconds: longestWait));
      expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isTrue,
          reason: 'failure #$i');
    }
    expect(scheduler.failures, 8);
  });

  test('each delay is within +-20% of its step; from the 5th failure on it is ~5 minutes', () {
    for (var failures = 0; failures <= 20; failures++) {
      final d = scheduler.delayAfterFailures(failures);
      // 0 is treated like the first failure.
      final index = min(max(failures, 1), SyncScheduler.retrySteps.length) - 1;
      final base = SyncScheduler.retrySteps[index].inMilliseconds;
      expect(d.inMilliseconds, greaterThanOrEqualTo((base * 0.8).floor()), reason: '$failures');
      expect(d.inMilliseconds, lessThanOrEqualTo((base * 1.2).ceil()), reason: '$failures');
    }
    expect(SyncScheduler.retrySteps.last, const Duration(minutes: 5));
    expect(
      scheduler.delayAfterFailures(50).inMilliseconds,
      lessThanOrEqualTo((const Duration(minutes: 5).inMilliseconds * 1.2).ceil()),
    );
  });

  test('coming back online skips the wait and clears the backoff', () {
    scheduler.recordFailure();
    scheduler.recordFailure();
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isFalse);
    expect(scheduler.shouldAttempt(cameOnline: true, hasPending: true), isTrue);
    expect(scheduler.failures, 0);
  });

  test('success with nothing left: next payment can sync immediately', () {
    scheduler.recordFailure();
    scheduler.recordSuccess(itemsRemain: false);
    expect(scheduler.failures, 0);
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isTrue);
  });

  test('success but some payments stay queued: look again in 5 minutes, not every tick', () {
    scheduler.recordSuccess(itemsRemain: true);
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isFalse);
    advance(const Duration(minutes: 4, seconds: 59));
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isFalse);
    advance(const Duration(seconds: 2));
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isTrue);
  });

  test('the queue emptying clears any pending backoff', () {
    scheduler.recordFailure();
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: false), isFalse);
    expect(scheduler.failures, 0);
    expect(scheduler.shouldAttempt(cameOnline: false, hasPending: true), isTrue);
  });
}
