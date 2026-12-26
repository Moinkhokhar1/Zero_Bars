import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:zerobars/services/pin_security.dart';

class MemoryStore implements SecretStore {
  final data = <String, String>{};
  bool failReads = false;
  int writes = 0;

  @override
  Future<String?> read(String key) async {
    if (failReads) throw StateError('keystore unavailable');
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async => data.remove(key);
}

// 6-digit PIN used throughout.
const pin = '123456';
const wrong = '000000';

void main() {
  group('PBKDF2-HMAC-SHA256', () {
    // Vectors produced with Python: hashlib.pbkdf2_hmac('sha256', b'123456', bytes(range(16)), N, 32)
    final salt = base64Decode('AAECAwQFBgcICQoLDA0ODw==');

    test('matches hashlib for 1 and 1000 iterations', () {
      expect(
        base64Encode(pbkdf2HmacSha256(utf8.encode(pin), salt, 1)),
        'PgBb1mOctQoo6aVlo+xf+JG7kH0zJn14hu4BM1nBKME=',
      );
      expect(
        base64Encode(pbkdf2HmacSha256(utf8.encode(pin), salt, 1000)),
        'bjhJERvo0wcGNCIGZuk8Vdv9dekj8001cWgFRkwKfq8=',
      );
    });

    test('a different salt or PIN gives a different hash', () {
      final base = pbkdf2HmacSha256(utf8.encode(pin), salt, 10);
      expect(constantTimeEquals(base, pbkdf2HmacSha256(utf8.encode(pin), [...salt, 1], 10)), isFalse);
      expect(constantTimeEquals(base, pbkdf2HmacSha256(utf8.encode(wrong), salt, 10)), isFalse);
    });
  });

  group('storage format', () {
    test('record round-trips; garbage and legacy values do not parse as v2', () {
      final record = PinRecord(50000, [1, 2, 3], [4, 5, 6]);
      final parsed = PinRecord.tryParse(record.encode())!;
      expect(parsed.iterations, 50000);
      expect(parsed.salt, [1, 2, 3]);
      expect(parsed.hash, [4, 5, 6]);

      for (final bad in ['', 'v2', 'v2:x:AAAA:AAAA', 'v2:0:AAAA:AAAA', 'v1:5:AAAA:AAAA', 'v2:5:***:AAAA', 'a' * 64]) {
        expect(PinRecord.tryParse(bad), isNull, reason: bad);
      }
    });

    test('recognises the old bare SHA-256 hex hash', () {
      expect(isLegacyPinHash('8d969eef6ecad3c29a3a629280e686cf0c3f5d5a86aff3ca12020c923adc6c92'), isTrue);
      expect(isLegacyPinHash('v2:1:AAAA:AAAA'), isFalse);
      expect(isLegacyPinHash('8D969EEF'), isFalse);
    });
  });

  group('lockout schedule', () {
    test('free for 4 wrong PINs, then 30s, 1m, 5m, 15m, and 1h from then on', () {
      for (var i = 0; i < 5; i++) {
        expect(pinLockFor(i), Duration.zero, reason: '$i');
      }
      expect(pinLockFor(5), const Duration(seconds: 30));
      expect(pinLockFor(6), const Duration(minutes: 1));
      expect(pinLockFor(7), const Duration(minutes: 5));
      expect(pinLockFor(8), const Duration(minutes: 15));
      expect(pinLockFor(9), const Duration(hours: 1));
      expect(pinLockFor(500), const Duration(hours: 1));
    });

    test('formatLockout rounds up and pluralises', () {
      expect(formatLockout(const Duration(seconds: 30)), '30 seconds');
      expect(formatLockout(const Duration(seconds: 1)), '1 second');
      expect(formatLockout(const Duration(milliseconds: 100)), '1 second');
      expect(formatLockout(const Duration(seconds: 61)), '2 minutes');
      expect(formatLockout(const Duration(minutes: 1)), '1 minute');
      expect(formatLockout(const Duration(minutes: 15)), '15 minutes');
      expect(formatLockout(const Duration(hours: 1)), '1 hour');
    });
  });

  group('PinVault', () {
    late MemoryStore store;
    late DateTime clock;
    late int deriveCalls;

    PinVault makeVault([MemoryStore? s]) => PinVault(
          s ?? store,
          now: () => clock,
          random: Random(5),
          iterations: 2, // fast; the real default is 50,000
          derive: (p, salt, iterations) async {
            deriveCalls++;
            return pbkdf2HmacSha256(utf8.encode(p), salt, iterations);
          },
        );

    void advance(Duration d) => clock = clock.add(d);

    setUp(() {
      store = MemoryStore();
      clock = DateTime(2026, 12, 21, 9);
      deriveCalls = 0;
    });

    test('a PIN can be set and checked; the PIN is never stored in plain text', () async {
      final vault = makeVault();
      expect(await vault.isSet(), isFalse);
      await vault.setPin(pin);
      expect(await vault.isSet(), isTrue);
      expect((await vault.verify(pin)).status, PinCheckStatus.ok);

      expect(store.data.values.any((v) => v.contains(pin)), isFalse);
      expect(store.data[PinVault.pinKey], startsWith('v2:'));
    });

    test('the same PIN stored twice gets a different salt and hash', () async {
      final a = MemoryStore();
      final b = MemoryStore();
      await PinVault(a, iterations: 2, derive: (p, s, i) async => pbkdf2HmacSha256(utf8.encode(p), s, i)).setPin(pin);
      await PinVault(b, iterations: 2, derive: (p, s, i) async => pbkdf2HmacSha256(utf8.encode(p), s, i)).setPin(pin);
      expect(a.data[PinVault.pinKey], isNot(b.data[PinVault.pinKey]));
    });

    test('empty PIN is rejected; nothing set means notSet', () async {
      final vault = makeVault();
      await expectLater(vault.setPin(''), throwsArgumentError);
      expect((await vault.verify(pin)).status, PinCheckStatus.notSet);
    });

    test('wrong PINs count down, and the 5th pauses entry for 30 seconds', () async {
      final vault = makeVault();
      await vault.setPin(pin);

      for (final left in [4, 3, 2, 1]) {
        final r = await vault.verify(wrong);
        expect(r.status, PinCheckStatus.wrong);
        expect(r.attemptsLeft, left);
        expect(r.lockedFor, isNull);
      }
      final fifth = await vault.verify(wrong);
      expect(fifth.status, PinCheckStatus.wrong);
      expect(fifth.attemptsLeft, 0);
      expect(fifth.lockedFor, const Duration(seconds: 30));
    });

    test('while paused even the RIGHT PIN is refused, without doing any hashing', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      for (var i = 0; i < 5; i++) {
        await vault.verify(wrong);
      }
      final callsBefore = deriveCalls;

      final r = await vault.verify(pin);
      expect(r.status, PinCheckStatus.locked);
      expect(r.lockedFor, const Duration(seconds: 30));
      expect(deriveCalls, callsBefore);

      advance(const Duration(seconds: 29));
      expect((await vault.verify(pin)).status, PinCheckStatus.locked);
    });

    test('once the pause ends the right PIN works and everything resets', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      for (var i = 0; i < 5; i++) {
        await vault.verify(wrong);
      }
      advance(const Duration(seconds: 31));
      expect((await vault.verify(pin)).status, PinCheckStatus.ok);
      expect(await vault.lockRemaining(), isNull);
      expect((await vault.verify(wrong)).attemptsLeft, 4);
    });

    test('guessing wrong again after a pause makes the next pause longer', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      for (var i = 0; i < 5; i++) {
        await vault.verify(wrong);
      }
      advance(const Duration(seconds: 31));
      final sixth = await vault.verify(wrong);
      expect(sixth.lockedFor, const Duration(minutes: 1));

      advance(const Duration(minutes: 1, seconds: 1));
      final seventh = await vault.verify(wrong);
      expect(seventh.lockedFor, const Duration(minutes: 5));
    });

    test('the pause and the count survive closing the app', () async {
      final first = makeVault();
      await first.setPin(pin);
      for (var i = 0; i < 5; i++) {
        await first.verify(wrong);
      }
      final reopened = makeVault(); // new object, same storage
      expect((await reopened.verify(pin)).status, PinCheckStatus.locked);
      expect(await reopened.lockRemaining(), isNotNull);
    });

    test('a correct PIN in between resets the count', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      await vault.verify(wrong);
      await vault.verify(wrong);
      await vault.verify(wrong);
      expect((await vault.verify(pin)).ok, isTrue);
      expect((await vault.verify(wrong)).attemptsLeft, 4);
    });

    test('the guess is counted BEFORE it is checked (quitting mid-check gains nothing)', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      await vault.verify(wrong);
      // The counter is already in storage, written ahead of the comparison.
      expect(store.data[PinVault.failuresKey], '1');
    });

    test('10 guesses fired at once are all counted', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      final results = await Future.wait(List.generate(10, (_) => vault.verify(wrong)));
      // First 5 are checked; the pause then refuses the rest without counting them.
      expect(results.where((r) => r.status == PinCheckStatus.wrong).length, 5);
      expect(results.where((r) => r.status == PinCheckStatus.locked).length, 5);
      expect(store.data[PinVault.failuresKey], '5');
    });

    test('a storage failure is an error, not a wrong guess', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      store.failReads = true;
      expect((await vault.verify(pin)).status, PinCheckStatus.error);
      store.failReads = false;
      expect(store.data[PinVault.failuresKey], isNull);
      expect((await vault.verify(pin)).ok, isTrue);
    });

    test('an old unsalted SHA-256 PIN still works once, then is upgraded in place', () async {
      store.data[PinVault.pinKey] =
          '8d969eef6ecad3c29a3a629280e686cf0c3f5d5a86aff3ca12020c923adc6c92'; // sha256('123456')
      final vault = makeVault();

      expect((await vault.verify(wrong)).status, PinCheckStatus.wrong); // old hash is checked too
      expect((await vault.verify(pin)).ok, isTrue);

      expect(store.data[PinVault.pinKey], startsWith('v2:'));
      expect((await vault.verify(pin)).ok, isTrue); // and still works after the upgrade
      expect((await vault.verify(wrong)).status, PinCheckStatus.wrong);
    });

    test('an unreadable stored value is an error, never a successful unlock', () async {
      store.data[PinVault.pinKey] = 'v2:garbage';
      expect((await makeVault().verify(pin)).status, PinCheckStatus.error);
    });

    test('clear() removes the PIN and any pause (Forgot PIN)', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      for (var i = 0; i < 5; i++) {
        await vault.verify(wrong);
      }
      await vault.clear();
      expect(await vault.isSet(), isFalse);
      expect(await vault.lockRemaining(), isNull);
      await vault.setPin('654321');
      expect((await vault.verify('654321')).ok, isTrue);
      expect((await vault.verify(wrong)).attemptsLeft, 4);
    });

    test('setting a new PIN clears an existing pause', () async {
      final vault = makeVault();
      await vault.setPin(pin);
      for (var i = 0; i < 5; i++) {
        await vault.verify(wrong);
      }
      await vault.setPin('111111');
      expect(await vault.lockRemaining(), isNull);
      expect((await vault.verify('111111')).ok, isTrue);
    });
  });
}
