import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zerobars/offline/tx_signing.dart';

// Known-answer vector shared with server/test/offlineSignature.test.js.
// Ed25519 is deterministic, so the same seed + message must always give the
// same public key and signature on the app and on the server.
const _seed = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';
const _publicKey = 'A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=';
const _message = 'ZB-OFFLINE-v2|tx-kat-1|alice|bob|12.50|1766200000000|4242';
const _signature =
    'n9/xX62oiFsVo3oksKcDRpCdAMO23dV+AtdcPK21iiJULHDoAQmGG4cf/G2TtyEvqTCGDnXUCt6r9eMHfZ3kAg==';

void main() {
  test('signing message is exactly what the server rebuilds', () {
    expect(
      buildSigningMessage(
        txId: 'tx-kat-1',
        sender: 'alice',
        receiver: 'bob',
        amount: 12.5,
        timestamp: 1766200000000,
        nonce: 4242,
      ),
      _message,
    );
  });

  test('whole-number amounts are signed with two decimals', () {
    String msg(num amount) => buildSigningMessage(
          txId: 't',
          sender: 'a',
          receiver: 'b',
          amount: amount,
          timestamp: 1,
          nonce: 2,
        );
    expect(msg(40), 'ZB-OFFLINE-v2|t|a|b|40.00|1|2');
    expect(msg(40.0), msg(40));
    expect(msg(0.1 + 0.2), 'ZB-OFFLINE-v2|t|a|b|0.30|1|2');
  });

  test('Ed25519 known-answer: same public key and signature as the server vector',
      () async {
    final algorithm = Ed25519();
    final keyPair = await algorithm.newKeyPairFromSeed(base64Decode(_seed));

    final publicKey = await keyPair.extractPublicKey();
    expect(base64Encode(publicKey.bytes), _publicKey);

    final signature =
        await algorithm.sign(utf8.encode(_message), keyPair: keyPair);
    expect(base64Encode(signature.bytes), _signature);
  });

  test('legacy (shared-secret) signatures are recognised, Ed25519 ones are not', () {
    expect(isLegacySignature('a' * 64), isTrue);
    expect(isLegacySignature(null), isTrue);
    expect(isLegacySignature(_signature), isFalse);
  });

  group('generateOfflineNonce', () {
    test('is always a positive 63-bit integer', () {
      final random = Random(7);
      const max63 = 9223372036854775807;
      for (var i = 0; i < 5000; i++) {
        final nonce = generateOfflineNonce(random);
        expect(nonce, greaterThanOrEqualTo(0));
        expect(nonce, lessThanOrEqualTo(max63));
      }
    });

    test('uses the full range, not just 32 bits', () {
      final random = Random(11);
      final nonces = List.generate(2000, (_) => generateOfflineNonce(random));
      expect(nonces.reduce(max), greaterThan(4294967296 * 1000));
    });

    test('does not collide in a sample big enough to break a 32-bit nonce', () {
      // 100k draws from 32 bits collide ~69% of the time; from 63 bits, never.
      final random = Random(3);
      final seen = <int>{};
      for (var i = 0; i < 100000; i++) {
        expect(seen.add(generateOfflineNonce(random)), isTrue);
      }
    });
  });
}
