import 'dart:math';

import '../services/key_management_service.dart';

/// Offline payment signatures, scheme v2.
///
/// Every transaction is signed with this device's own Ed25519 private key (see
/// [KeyManagementService]); the private key never leaves the device and the
/// server verifies against the sender's registered PUBLIC key. There is no
/// shared secret in the app any more.
///
/// The signed text must match server/src/utils/offlineSignature.js exactly:
///
///   ZB-OFFLINE-v2|txId|sender|receiver|amount (2 decimals)|timestamp ms|nonce
///
/// test/tx_signing_test.dart and server/test/offlineSignature.test.js assert
/// the same known-answer vector, so a change on one side fails the other.
const offlineSignatureVersion = 'ZB-OFFLINE-v2';

String buildSigningMessage({
  required String txId,
  required String sender,
  required String receiver,
  required num amount,
  required int timestamp,
  required int nonce,
}) {
  return [
    offlineSignatureVersion,
    txId,
    sender,
    receiver,
    amount.toStringAsFixed(2),
    timestamp.toString(),
    nonce.toString(),
  ].join('|');
}

/// Signs one offline transaction with the device key. Returns base64.
Future<String> signOfflineTransaction({
  required String txId,
  required String sender,
  required String receiver,
  required num amount,
  required int timestamp,
  required int nonce,
}) {
  return KeyManagementService.instance.sign(
    buildSigningMessage(
      txId: txId,
      sender: sender,
      receiver: receiver,
      amount: amount,
      timestamp: timestamp,
      nonce: nonce,
    ),
  );
}

/// Before v2 a signature was a 64-character hex SHA-256 over the payload plus
/// a shared secret. Ed25519 signatures are base64 and never look like that.
final _legacyHexSignature = RegExp(r'^[0-9a-f]{64}$');

bool isLegacySignature(String? signature) =>
    signature == null || _legacyHexSignature.hasMatch(signature);

/// A random 63-bit, always-positive nonce (fits the server's BigInt column).
///
/// The server only requires a nonce to be unique per sender. 32 random bits
/// (the old size) start colliding after tens of thousands of payments; 63 bits
/// make an accidental collision practically impossible.
///
/// Because the value can exceed 2^53 it must travel as a decimal STRING in
/// JSON (see SyncEngine): a JSON number loses digits in JavaScript, which would
/// change the signed message. Uses multiplication, not `<<`, so it also stays
/// correct if this ever compiles to JS (where ints are 53-bit and `<<` is 32-bit).
int generateOfflineNonce([Random? random]) {
  final rand = random ?? Random.secure();
  final high = rand.nextInt(1 << 31); // 31 bits, keeps the result positive
  final low = rand.nextInt(1 << 32); // 32 bits
  return high * 4294967296 + low;
}
