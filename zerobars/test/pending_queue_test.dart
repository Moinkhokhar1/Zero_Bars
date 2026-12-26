import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zerobars/offline/pending_queue.dart';

Map<String, dynamic> tx(String id, num amount) => {'txId': id, 'amount': amount};

Future<List<dynamic>> stored(String senderId) async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(PendingQueue.keyFor(senderId));
  return raw == null ? [] : jsonDecode(raw) as List<dynamic>;
}

Future<void> store(String senderId, List<Map<String, dynamic>> queue) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(PendingQueue.keyFor(senderId), jsonEncode(queue));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('sumAmounts', () {
    test('adds up whole and decimal amounts exactly', () {
      expect(PendingQueue.sumAmounts([tx('a', 40), tx('b', 10)]), 50);
      expect(PendingQueue.sumAmounts([tx('a', 0.1), tx('b', 0.2)]), 0.3);
      expect(PendingQueue.sumAmounts([tx('a', 12.5), tx('b', 12.5)]), 25);
      expect(PendingQueue.sumAmounts(const []), 0);
    });

    test('ignores entries that are not valid payments', () {
      expect(
        PendingQueue.sumAmounts([
          tx('a', 10),
          tx('neg', -5),
          tx('zero', 0),
          {'txId': 'str', 'amount': '7.5'}, // numeric string still counts
          {'txId': 'junk', 'amount': 'abc'},
          {'txId': 'none'},
          'not a map',
          null,
          7,
        ]),
        17.5,
      );
    });
  });

  group('storage-backed held amount', () {
    test('is the sum of the stored queue, and 0 when there is none', () async {
      expect(await PendingQueue.lockedAmount('u1'), 0);
      await store('u1', [tx('a', 30), tx('b', 15.5)]);
      expect(await PendingQueue.lockedAmount('u1'), 45.5);
    });

    test('is per sender and survives any number of re-reads (a wallet refresh)',
        () async {
      await store('u1', [tx('a', 30)]);
      await store('u2', [tx('b', 99)]);
      for (var i = 0; i < 3; i++) {
        expect(await PendingQueue.lockedAmount('u1'), 30);
      }
      expect(await PendingQueue.lockedAmount('u2'), 99);
    });

    test('a corrupt queue reads as 0 instead of throwing', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(PendingQueue.keyFor('u1'), '{not json');
      expect(await PendingQueue.lockedAmount('u1'), 0);
    });
  });

  group('count', () {
    test('counts queued payments, 0 for none or a corrupt queue', () async {
      expect(await PendingQueue.count('u1'), 0);
      await store('u1', [tx('a', 1), tx('b', 2)]);
      expect(await PendingQueue.count('u1'), 2);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(PendingQueue.keyFor('u2'), 'garbage');
      expect(await PendingQueue.count('u2'), 0);
    });
  });

  group('removeByIds', () {
    test('removes only the named payments', () async {
      await store('u1', [tx('a', 1), tx('b', 2), tx('c', 3)]);
      await PendingQueue.removeByIds('u1', {'a', 'c'});
      expect((await stored('u1')).map((e) => e['txId']), ['b']);
      expect(await PendingQueue.lockedAmount('u1'), 2);
    });

    test('deletes the key when nothing is left', () async {
      await store('u1', [tx('a', 1)]);
      await PendingQueue.removeByIds('u1', {'a'});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(PendingQueue.keyFor('u1')), isFalse);
      expect(await PendingQueue.lockedAmount('u1'), 0);
    });

    test('a payment created while a sync was in flight is NOT erased', () async {
      // The sync read [a, b] and sent them...
      await store('u1', [tx('a', 1), tx('b', 2)]);
      // ...and while it waited on the network the user queued payment c.
      await store('u1', [tx('a', 1), tx('b', 2), tx('c', 3)]);
      // The server settles a and b. Removing them must leave c.
      await PendingQueue.removeByIds('u1', {'a', 'b'});
      expect((await stored('u1')).map((e) => e['txId']), ['c']);
      expect(await PendingQueue.lockedAmount('u1'), 3);
    });

    test('removing something that is not there changes nothing', () async {
      await store('u1', [tx('a', 1)]);
      await PendingQueue.removeByIds('u1', {'zzz'});
      expect((await stored('u1')).length, 1);
      await PendingQueue.removeByIds('nobody', {'a'}); // no queue at all
    });
  });

  group('exclusive', () {
    test('runs overlapping actions one after another, in call order', () async {
      final log = <String>[];
      Future<void> step(String name, int ms) => PendingQueue.exclusive(() async {
            log.add('$name start');
            await Future<void>.delayed(Duration(milliseconds: ms));
            log.add('$name end');
          });

      await Future.wait([step('slow', 40), step('fast', 1), step('mid', 10)]);
      expect(log, [
        'slow start', 'slow end',
        'fast start', 'fast end',
        'mid start', 'mid end',
      ]);
    });

    test('an action that throws does not block the ones after it', () async {
      final failing = PendingQueue.exclusive<int>(() async => throw StateError('x'));
      final after = PendingQueue.exclusive<int>(() async => 7);
      await expectLater(failing, throwsStateError);
      expect(await after, 7);
    });

    test('check-then-add cannot be interleaved: two payments cannot both pass', () async {
      // Offline pool of 50; each attempt wants 40. Only one may succeed.
      const pool = 50;
      Future<bool> attempt(String id) => PendingQueue.exclusive(() async {
            final held = await PendingQueue.lockedAmount('u1');
            if (40 > pool - held) return false;
            await Future<void>.delayed(const Duration(milliseconds: 5));
            final queue = await stored('u1');
            await store('u1', [...queue.cast<Map<String, dynamic>>(), tx(id, 40)]);
            return true;
          });

      final results = await Future.wait([attempt('p1'), attempt('p2')]);
      expect(results.where((ok) => ok).length, 1);
      expect(await PendingQueue.lockedAmount('u1'), 40);
    });
  });
}
