/** Test-side stand-in for a phone: one Ed25519 key pair per user id. */
const crypto = require("crypto");
const { buildSigningMessage } = require("../../src/utils/offlineSignature");
const { Prisma } = require("@prisma/client");

const pairs = new Map();

function keyPairFor(id) {
  if (!pairs.has(id)) {
    const { publicKey, privateKey } = crypto.generateKeyPairSync("ed25519");
    pairs.set(id, {
      privateKey,
      publicKeyBase64: publicKey.export({ format: "der", type: "spki" }).subarray(-32).toString("base64"),
    });
  }
  return pairs.get(id);
}

/**
 * Builds a transaction the way the app does, signed by `signer` (default: the
 * sender). Fields a test deliberately makes invalid (negative amount, junk
 * nonce...) get a throwaway signature, because the server rejects those
 * before it ever looks at the signature.
 */
const makeSigned = (defaults = {}) => (fields = {}, signer) => {
  const tx = {
    txId: "tx-1", sender: "alice", receiver: "bob", amount: 40,
    timestamp: Date.now() - 60_000, nonce: 1001, status: "pending", ...defaults, ...fields,
  };
  let message;
  try {
    message = buildSigningMessage({
      txId: tx.txId, sender: tx.sender, receiver: tx.receiver,
      amount: new Prisma.Decimal(tx.amount), timestampMs: tx.timestamp, nonce: BigInt(tx.nonce),
    });
  } catch {
    message = "invalid";
  }
  const key = keyPairFor(signer ?? tx.sender).privateKey;
  tx.signature = crypto.sign(null, Buffer.from(message), key).toString("base64");
  return tx;
};
const signed = makeSigned();

module.exports = { keyPairFor, signed, makeSigned };
