const crypto = require("crypto");
const prisma = require("../config/db");
const logger = require("../utils/logger");
const { parseAmount } = require("../utils/money");
const { settleOffline, toTimestampMs } = require("../services/offlineSettlement");

const MAX_BATCH_SIZE = 200;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,100}$/;

/**
 * Signature scheme shared with the mobile client (unchanged so existing
 * clients keep working): SHA-256 over the JSON payload followed by the
 * shared secret, hex encoded.
 */
function expectedSignature(tx, secret) {
  const payload = {
    txId: tx.txId,
    sender: tx.sender,
    receiver: tx.receiver,
    amount: tx.amount,
    timestamp: tx.timestamp,
    nonce: tx.nonce,
    status: tx.status,
    synced: false,
  };
  return crypto.createHash("sha256").update(JSON.stringify(payload) + secret, "utf8").digest("hex");
}

function signatureMatches(expectedHex, provided) {
  if (typeof provided !== "string") return false;
  const a = Buffer.from(expectedHex, "utf8");
  const b = Buffer.from(provided, "utf8");
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function toNonce(value) {
  if (typeof value !== "string" && typeof value !== "number") return null;
  try {
    return BigInt(value);
  } catch {
    return null;
  }
}

/**
 * Validates and authenticates one offline transaction submitted by the app,
 * then settles it through the shared settleOffline() (also used by the SMS
 * path, so the two can never settle the same txId twice). Returns the status
 * string reported to the client.
 */
async function settle(tx, userId, secret, alreadySynced) {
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

  if (!signatureMatches(expectedSignature(tx, secret), tx.signature)) return "invalid_signature";

  const parsed = parseAmount(tx.amount);
  const nonce = toNonce(tx.nonce);
  const timestampMs = toTimestampMs(tx.timestamp);
  if (parsed.error || nonce === null || timestampMs === null) return "invalid_transaction";
  const { amount } = parsed;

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
  const secret = process.env.OFFLINE_TX_SECRET;
  if (!secret) {
    logger.error("OFFLINE_TX_SECRET is not configured; refusing to sync");
    return res.status(503).json({ message: "Sync is temporarily unavailable" });
  }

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

    const results = [];
    for (const tx of transactions) {
      const status = await settle(tx, req.user.id, secret, alreadySynced);
      results.push({ txId: tx?.txId, status });
    }

    res.status(200).json({ success: true, results });
  } catch (error) {
    logger.error("syncTransactions failed", error);
    res.status(500).json({ message: "Sync failed" });
  }
};

module.exports = { syncTransactions };
