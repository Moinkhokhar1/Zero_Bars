const prisma = require("../config/db");
const logger = require("../utils/logger");
const { parseAmount } = require("../utils/money");
const { settleOffline, toTimestampMs } = require("../services/offlineSettlement");
const { buildSigningMessage, verifyOfflineSignature } = require("../utils/offlineSignature");

const MAX_BATCH_SIZE = 200;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,100}$/;

// Largest value the BigInt (64-bit signed) nonce column can hold.
const MAX_NONCE = 2n ** 63n - 1n;

/**
 * Accepts a non-negative integer that fits the column. The app sends the nonce
 * as a decimal STRING because it is a 63-bit number: a JSON number above 2^53
 * loses digits in JavaScript, which would silently change the signed message.
 * Unsafe numbers are therefore rejected rather than rounded, and strings must
 * be plain digits (BigInt("0x10") or BigInt(" 5 ") would otherwise be accepted).
 */
function toNonce(value) {
  let nonce;
  if (typeof value === "string" && /^\d{1,19}$/.test(value)) {
    nonce = BigInt(value);
  } else if (typeof value === "number" && Number.isSafeInteger(value) && value >= 0) {
    nonce = BigInt(value);
  } else {
    return null;
  }
  return nonce <= MAX_NONCE ? nonce : null;
}

/**
 * Validates and authenticates one offline transaction submitted by the app
 * (Ed25519 signature checked against the sender's registered public key),
 * then settles it through settleOffline(). SMS never settles. Returns the
 * status string reported to the client.
 */
async function settle(tx, userId, publicKeys, alreadySynced) {
  if (!tx || typeof tx !== "object") return "invalid_transaction";
  if (typeof tx.txId !== "string" || !ID_PATTERN.test(tx.txId)) return "invalid_transaction";
  if (!ID_PATTERN.test(String(tx.sender)) || !ID_PATTERN.test(String(tx.receiver))) {
    return "invalid_transaction";
  }

  // Only a party to the transaction may submit it. Without this, any logged-in
  // user could settle a transfer out of someone else's offline balance.
  // Checked before the duplicate lookup so outsiders learn nothing about ids.
  if (userId !== tx.sender && userId !== tx.receiver) return "forbidden";
  if (tx.sender === tx.receiver) return "invalid_transaction";

  if (alreadySynced.has(tx.txId)) return "duplicate";

  const parsed = parseAmount(tx.amount);
  const nonce = toNonce(tx.nonce);
  const timestampMs = toTimestampMs(tx.timestamp);
  if (parsed.error || nonce === null || timestampMs === null) return "invalid_transaction";
  const { amount } = parsed;

  // The signature must verify against the SENDER's registered public key, no
  // matter who submits the transaction. A receiver cannot sign for someone else.
  const publicKey = publicKeys.get(tx.sender);
  if (!publicKey) return "no_public_key";
  const message = buildSigningMessage({
    txId: tx.txId,
    sender: tx.sender,
    receiver: tx.receiver,
    amount,
    timestampMs,
    nonce,
  });
  if (!verifyOfflineSignature(publicKey, message, tx.signature)) return "invalid_signature";

  return settleOffline({
    txId: tx.txId,
    senderId: tx.sender,
    receiverId: tx.receiver,
    amount,
    nonce,
    signature: tx.signature,
    timestampMs,
  });
}

const syncTransactions = async (req, res) => {
  const transactions = req.body?.transactions;
  if (!Array.isArray(transactions) || transactions.length > MAX_BATCH_SIZE) {
    return res
      .status(400)
      .json({ message: `transactions must be an array of at most ${MAX_BATCH_SIZE} items` });
  }

  try {
    // One query for the whole batch instead of one per transaction.
    const ids = transactions
      .map((tx) => tx?.txId)
      .filter((id) => typeof id === "string" && ID_PATTERN.test(id));
    const existing = await prisma.transaction.findMany({
      where: { id: { in: ids } },
      select: { id: true },
    });
    const alreadySynced = new Set(existing.map((row) => row.id));

    // One query for every sender's registered public key.
    const senderIds = [
      ...new Set(
        transactions
          .map((tx) => tx?.sender)
          .filter((id) => typeof id === "string" && ID_PATTERN.test(id))
      ),
    ];
    const senders = await prisma.user.findMany({
      where: { id: { in: senderIds } },
      select: { id: true, public_key: true },
    });
    const publicKeys = new Map(senders.filter((u) => u.public_key).map((u) => [u.id, u.public_key]));

    const results = [];
    for (const tx of transactions) {
      const status = await settle(tx, req.user.id, publicKeys, alreadySynced);
      results.push({ txId: tx?.txId, status });
    }

    res.status(200).json({ success: true, results });
  } catch (error) {
    logger.error("syncTransactions failed", error);
    res.status(500).json({ message: "Sync failed" });
  }
};

module.exports = { syncTransactions };
