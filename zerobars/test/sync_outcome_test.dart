import 'package:flutter_test/flutter_test.dart';
import 'package:zerobars/offline/sync_outcome.dart';

Map<String, dynamic> tx(String id, {num amount = 10}) => {
      'txId': id,
      'sender': 'alice',
      'receiver': 'bob',
      'amount': amount,
      'timestamp': 1766200000000,
      'nonce': 1,
      'signature': 'sig-$id',
    };

void main() {
  group('classifyServerStatus', () {
    test('settled, expired, rejected', () {
      expect(classifyServerStatus('synced'), SyncOutcome.settled);
      expect(classifyServerStatus('duplicate'), SyncOutcome.settled);
      expect(classifyServerStatus('expired'), SyncOutcome.expired);
      for (final s in ['invalid_signature', 'invalid_transaction', 'forbidden']) {
        expect(classifyServerStatus(s), SyncOutcome.rejected, reason: s);
      }
    });

    test('anything that could still succeed, and anything unknown, is kept', () {
      for (final s in [
        'no_public_key',
        'insufficient_offline_balance',
        'release_pending',
        'failed',
        'some_future_status',
        '',
      ]) {
        expect(classifyServerStatus(s), SyncOutcome.retry, reason: s);
      }
      expect(classifyServerStatus(null), SyncOutcome.retry);
      expect(classifyServerStatus(42), SyncOutcome.retry);
    });
  });

  group('partitionSyncResults', () {
    test('sorts a mixed batch and keeps queue order', () {
      final queued = [
        tx('a'), tx('b'), tx('c'), tx('d'), tx('e'), tx('f'), tx('g'), tx('h'),
      ];
      final results = [
        {'txId': 'a', 'status': 'synced'},
        {'txId': 'b', 'status': 'insufficient_offline_balance'},
        {'txId': 'c', 'status': 'invalid_signature'},
        {'txId': 'd', 'status': 'expired'},
        {'txId': 'e', 'status': 'duplicate'},
        {'txId': 'f', 'status': 'forbidden'},
        {'txId': 'g', 'status': 'no_public_key'},
        // 'h' gets no answer at all
      ];

      final p = partitionSyncResults(queued: queued, results: results);

      expect(p.finished.map((t) => t['txId']), ['a', 'd', 'e']);
      expect(p.rejected.map((t) => t['txId']), ['c', 'f']);
      expect(p.remaining.map((t) => t['txId']), ['b', 'g', 'h']);
    });

    test('rejected copies carry the reason and keep the original fields', () {
      final p = partitionSyncResults(
        queued: [tx('x', amount: 25)],
        results: [
          {'txId': 'x', 'status': 'invalid_signature'},
        ],
      );
      expect(p.rejected.single['rejectedStatus'], 'invalid_signature');
      expect(p.rejected.single['amount'], 25);
      expect(p.rejected.single['signature'], 'sig-x');
    });

    test('malformed result entries never remove a payment', () {
      final queued = [tx('a'), tx('b')];
      final p = partitionSyncResults(
        queued: queued,
        results: [null, 'junk', 7, {'status': 'synced'}, {'txId': 5, 'status': 'synced'}],
      );
      expect(p.finished, isEmpty);
      expect(p.rejected, isEmpty);
      expect(p.remaining.length, 2);
    });

    test('every queued payment lands in exactly one bucket', () {
      final queued = List.generate(30, (i) => tx('t$i'));
      const statuses = [
        'synced', 'invalid_signature', 'insufficient_offline_balance', 'expired', 'failed',
      ];
      final results = [
        for (var i = 0; i < 30; i++) {'txId': 't$i', 'status': statuses[i % statuses.length]},
      ];
      final p = partitionSyncResults(queued: queued, results: results);
      expect(p.finished.length + p.rejected.length + p.remaining.length, 30);
    });
  });
}
