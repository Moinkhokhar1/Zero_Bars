import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// PIN storage and guess-limiting, kept free of Flutter plugins so it can be
/// unit tested. [AppLockService] wires it to secure storage.
///
/// What this fixes: the PIN used to be stored as an UNSALTED SHA-256 (a 6-digit
/// PIN falls to a lookup table instantly), nothing limited wrong guesses, and
/// the raw PIN and its hash were printed to the log (debugPrint still prints in
/// release builds).
///
/// Now: PBKDF2-HMAC-SHA256 with a random per-install salt; wrong guesses are
/// counted BEFORE the PIN is checked and persisted, so killing the app does not
/// reset them; after [pinFreeAttempts] wrong guesses entry pauses for longer and
/// longer; nothing secret is logged.
///
/// Limits worth knowing: the lock follows the phone's clock, so setting the
/// clock forward skips a wait; and "Forgot PIN" resets via an SMS OTP, which
/// anyone holding the phone and SIM can receive. The stored hash stays in
/// Keystore-backed storage, which is the real protection against offline cracking.

// ── Hashing ──────────────────────────────────────────────────────────────────

/// PBKDF2-HMAC-SHA256, 32-byte output (a single block, so no block loop).
/// Checked against Python's hashlib.pbkdf2_hmac in test/pin_security_test.dart.
List<int> pbkdf2HmacSha256(List<int> password, List<int> salt, int iterations) {
  final hmac = Hmac(sha256, password);
  var u = hmac.convert([...salt, 0, 0, 0, 1]).bytes;
  final t = List<int>.of(u);
  for (var i = 1; i < iterations; i++) {
    u = hmac.convert(u).bytes;
    for (var j = 0; j < t.length; j++) {
      t[j] ^= u[j];
    }
  }
  return t;
}

// compute() needs a top-level function with one sendable argument.
List<int> _deriveInIsolate(List<Object> args) => pbkdf2HmacSha256(
      utf8.encode(args[0] as String),
      args[1] as List<int>,
      args[2] as int,
    );

typedef PinDeriver = Future<List<int>> Function(
    String pin, List<int> salt, int iterations);

/// Runs the key derivation off the UI thread.
Future<List<int>> deriveInBackground(String pin, List<int> salt, int iterations) {
  return compute(_deriveInIsolate, <Object>[pin, salt, iterations]);
}

bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// How a PIN is stored: `v2:<iterations>:<salt base64>:<hash base64>`.
class PinRecord {
  const PinRecord(this.iterations, this.salt, this.hash);
  final int iterations;
  final List<int> salt;
  final List<int> hash;

  String encode() => 'v2:$iterations:${base64Encode(salt)}:${base64Encode(hash)}';

  static PinRecord? tryParse(String value) {
    final parts = value.split(':');
    if (parts.length != 4 || parts[0] != 'v2') return null;
    final iterations = int.tryParse(parts[1]);
    if (iterations == null || iterations < 1) return null;
    try {
      return PinRecord(iterations, base64Decode(parts[2]), base64Decode(parts[3]));
    } on FormatException {
      return null;
    }
  }
}

final _legacyHash = RegExp(r'^[0-9a-f]{64}$');

/// Old builds stored a bare SHA-256 hex digest of the PIN.
bool isLegacyPinHash(String value) => _legacyHash.hasMatch(value);

// ── Guess limiting ───────────────────────────────────────────────────────────

const pinFreeAttempts = 5;

/// Wait after the [failures]-th wrong PIN in a row (counted since the last
/// correct one): none for the first 4, then 30s, 1m, 5m, 15m, and 1h from there.
Duration pinLockFor(int failures) {
  if (failures < pinFreeAttempts) return Duration.zero;
  switch (failures) {
    case 5:
      return const Duration(seconds: 30);
    case 6:
      return const Duration(minutes: 1);
    case 7:
      return const Duration(minutes: 5);
    case 8:
      return const Duration(minutes: 15);
    default:
      return const Duration(hours: 1);
  }
}

/// "30 seconds", "5 minutes", "1 hour". Rounds up so it never says "0 seconds".
String formatLockout(Duration d) {
  final seconds = d.inSeconds + (d.inMilliseconds % 1000 > 0 ? 1 : 0);
  if (seconds < 60) return '$seconds ${seconds == 1 ? 'second' : 'seconds'}';
  final minutes = (seconds / 60).ceil();
  if (minutes < 60) return '$minutes ${minutes == 1 ? 'minute' : 'minutes'}';
  final hours = (minutes / 60).ceil();
  return '$hours ${hours == 1 ? 'hour' : 'hours'}';
}

// ── The vault ────────────────────────────────────────────────────────────────

abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

enum PinCheckStatus { ok, wrong, locked, notSet, error }

class PinCheck {
  const PinCheck(this.status, {this.lockedFor, this.attemptsLeft});
  final PinCheckStatus status;

  /// Set when entry is paused: either it already was, or this wrong guess just
  /// triggered the pause.
  final Duration? lockedFor;

  /// For a wrong guess: how many more are allowed before entry pauses.
  final int? attemptsLeft;

  bool get ok => status == PinCheckStatus.ok;
}

class PinVault {
  PinVault(
    this._store, {
    DateTime Function()? now,
    Random? random,
    this.iterations = defaultIterations,
    PinDeriver? derive,
  })  : _now = now ?? DateTime.now,
        _random = random ?? Random.secure(),
        _derive = derive ?? deriveInBackground;

  /// Raise this over time; each stored PIN records the count it was made with.
  static const defaultIterations = 50000;

  // Same key the old builds used, so existing PINs are found and upgraded.
  static const pinKey = 'app_lock_pin_hash';
  static const failuresKey = 'app_lock_failed_attempts';
  static const lockedUntilKey = 'app_lock_locked_until_ms';

  final SecretStore _store;
  final DateTime Function() _now;
  final Random _random;
  final PinDeriver _derive;
  final int iterations;

  Future<void> _tail = Future.value();

  // Checks run one at a time, so rapid or overlapping guesses cannot read the
  // same counter value and under-count.
  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<bool> isSet() async => (await _store.read(pinKey)) != null;

  Future<void> setPin(String pin) => _serialized(() async {
        if (pin.isEmpty) throw ArgumentError('PIN must not be empty');
        await _writePin(pin);
        await _resetCounters();
      });

  Future<void> _writePin(String pin) async {
    final salt = List<int>.generate(16, (_) => _random.nextInt(256));
    final hash = await _derive(pin, salt, iterations);
    await _store.write(pinKey, PinRecord(iterations, salt, hash).encode());
  }

  /// Time left on a pause, or null if entry is allowed.
  Future<Duration?> lockRemaining() async {
    final until = await _readInt(lockedUntilKey);
    if (until == null) return null;
    final left =
        DateTime.fromMillisecondsSinceEpoch(until).difference(_now());
    return left > Duration.zero ? left : null;
  }

  Future<PinCheck> verify(String pin) => _serialized(() => _verify(pin));

  Future<PinCheck> _verify(String pin) async {
    String? stored;
    Duration? remaining;
    var failures = 0;
    try {
      stored = await _store.read(pinKey);
      remaining = await lockRemaining();
      failures = await _readInt(failuresKey) ?? 0;
    } catch (e) {
      // A storage problem is not a wrong guess: do not count it.
      debugPrint('PIN STORAGE READ FAILED: ${e.runtimeType}');
      return const PinCheck(PinCheckStatus.error);
    }
    if (stored == null) return const PinCheck(PinCheckStatus.notSet);

    // While paused, even the right PIN is refused (and no hashing is done).
    if (remaining != null) {
      return PinCheck(PinCheckStatus.locked, lockedFor: remaining);
    }

    // Count this guess BEFORE checking it, so quitting the app mid-check
    // cannot be used to get free guesses. A correct PIN resets it below.
    final attempt = failures + 1;
    try {
      await _store.write(failuresKey, '$attempt');
    } catch (e) {
      debugPrint('PIN COUNTER WRITE FAILED: ${e.runtimeType}');
      return const PinCheck(PinCheckStatus.error);
    }

    bool? matches;
    try {
      matches = await _matches(pin, stored);
    } catch (e) {
      debugPrint('PIN CHECK FAILED: ${e.runtimeType}');
      return const PinCheck(PinCheckStatus.error);
    }
    if (matches == null) return const PinCheck(PinCheckStatus.error);

    if (matches) {
      await _resetCounters();
      if (isLegacyPinHash(stored)) {
        try {
          await _writePin(pin); // upgrade the old unsalted hash in place
        } catch (e) {
          debugPrint('PIN UPGRADE FAILED: ${e.runtimeType}');
        }
      }
      return const PinCheck(PinCheckStatus.ok);
    }

    final lock = pinLockFor(attempt);
    if (lock > Duration.zero) {
      try {
        await _store.write(
          lockedUntilKey,
          '${_now().add(lock).millisecondsSinceEpoch}',
        );
      } catch (e) {
        debugPrint('PIN LOCK WRITE FAILED: ${e.runtimeType}');
      }
      return PinCheck(PinCheckStatus.wrong, lockedFor: lock, attemptsLeft: 0);
    }
    return PinCheck(
      PinCheckStatus.wrong,
      attemptsLeft: pinFreeAttempts - attempt,
    );
  }

  /// null = the stored value is unreadable.
  Future<bool?> _matches(String pin, String stored) async {
    if (isLegacyPinHash(stored)) {
      final legacy = sha256.convert(utf8.encode(pin)).toString();
      return constantTimeEquals(utf8.encode(legacy), utf8.encode(stored));
    }
    final record = PinRecord.tryParse(stored);
    if (record == null) return null;
    final candidate = await _derive(pin, record.salt, record.iterations);
    return constantTimeEquals(candidate, record.hash);
  }

  /// Removes the PIN and every counter (used by "Forgot PIN").
  Future<void> clear() => _serialized(() async {
        await _store.delete(pinKey);
        await _resetCounters();
      });

  Future<void> _resetCounters() async {
    try {
      await _store.delete(failuresKey);
      await _store.delete(lockedUntilKey);
    } catch (e) {
      debugPrint('PIN COUNTER RESET FAILED: ${e.runtimeType}');
    }
  }

  Future<int?> _readInt(String key) async {
    final raw = await _store.read(key);
    return raw == null ? null : int.tryParse(raw);
  }
}
