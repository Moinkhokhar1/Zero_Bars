const crypto = require("crypto");

/**
 * Offline payment signatures (scheme v2).
 *
 * Each device signs with its own Ed25519 private key, which never leaves the
 * device. The server holds only the PUBLIC key (User.public_key) and verifies
 * against the SENDER's key. There is no shared secret in the app any more, so
 * a receiver (or anyone who unpacks the APK) cannot forge a payment "from"
 * someone else.
 *
 * The signed message is a plain, unambiguous string (ids are restricted to
 * [A-Za-z0-9_-], so "|" can never appear inside a field):
 *
 *   ZB-OFFLINE-v2|<txId>|<sender>|<receiver>|<amount, 2 decimals>|<timestamp ms>|<nonce>
 *
 * lib/offline/tx_signing.dart builds the exact same string. Keep both in sync;
 * test/offlineSignature.test.js and zerobars/test/tx_signing_test.dart share one
 * known-answer vector so a mismatch fails in CI instead of in production.
 */
const SIGNATURE_VERSION = "ZB-OFFLINE-v2";

// DER prefix that turns a raw 32-byte Ed25519 public key into an SPKI structure.
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

function buildSigningMessage({ txId, sender, receiver, amount, timestampMs, nonce }) {
  return [
    SIGNATURE_VERSION,
    txId,
    sender,
    receiver,
    amount.toFixed(2), // Prisma.Decimal
    String(timestampMs),
    nonce.toString(), // BigInt
  ].join("|");
}

/** Strict base64 decode: returns a Buffer only if the text round-trips exactly. */
function decodeBase64(value, expectedLength, maxChars) {
  if (typeof value !== "string" || value.length === 0 || value.length > maxChars) return null;
  const bytes = Buffer.from(value, "base64");
  if (bytes.length !== expectedLength || bytes.toString("base64") !== value) return null;
  return bytes;
}

/** Returns a Node KeyObject for a base64 raw Ed25519 public key, or null if malformed. */
function parsePublicKey(publicKeyBase64) {
  const raw = decodeBase64(publicKeyBase64, 32, 64);
  if (!raw) return null;
  try {
    return crypto.createPublicKey({
      key: Buffer.concat([ED25519_SPKI_PREFIX, raw]),
      format: "der",
      type: "spki",
    });
  } catch {
    return null;
  }
}

function verifyOfflineSignature(publicKeyBase64, message, signatureBase64) {
  const key = parsePublicKey(publicKeyBase64);
  const signature = decodeBase64(signatureBase64, 64, 128);
  if (!key || !signature) return false;
  try {
    return crypto.verify(null, Buffer.from(message, "utf8"), key, signature);
  } catch {
    return false;
  }
}

module.exports = { SIGNATURE_VERSION, buildSigningMessage, parsePublicKey, verifyOfflineSignature };
