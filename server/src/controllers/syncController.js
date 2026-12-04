const crypto = require("crypto");
const { Prisma } = require("@prisma/client");
const prisma = require("../config/db");
const logger = require("../utils/logger");
const { parseAmount } = require("../utils/money");

const MAX_BATCH_SIZE = 200;
const ID_PATTERN = /^[A-Za-z0-9_-]{1,100}$/;

class SettlementError extends Error {
  constructor(status) {
    super(status);
    this.status = status;
  }
}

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
 * Settles one offline transaction. Returns the status string reported to the
 * client. Everything that changes money happens in a single database
 * transaction, guarded by conditional updates, so concurrent syncs cannot
 * double-spend an offline balance and a failure leaves no partial state.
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
  if (parsed.error || nonce === null) return "invalid_transaction";
  const { amount } = parsed;

  try {
    await prisma.$transaction(async (db) => {
      // Insert first: the unique id/nonce constraints reject replays before
      // any balance is touched.
      await db.transaction.create({
        data: {
          id: tx.txId,
          sender_id: tx.sender,
          receiver_id: tx.receiver,
          amount,
          status: "completed",
          nonce,
          signature: tx.signature,
          is_offline: true,
        },
      });

      // The sender's main `balance` was already debited when they recharged
      // their offline wallet. Here we spend from the offline pool, atomically
      // and only if it covers the amount.
      const debit = await db.wallet.updateMany({
        where: { user_id: tx.sender, offline_balance: { gte: amount } },
        data: { offline_balance: { decrement: amount } },
      });
      if (debit.count === 0) throw new SettlementError("insufficient_offline_balance");

      // The debit above holds the row lock, so this read is stable.
      const wallet = await db.wallet.findUnique({
        where: { user_id: tx.sender },
        select: { locked_balance: true },
      });
      const lockedRelease = Prisma.Decimal.min(amount, wallet.locked_balance);
      if (lockedRelease.gt(0)) {
        await db.wallet.update({
          where: { user_id: tx.sender },
          data: { locked_balance: { decrement: lockedRelease } },
        });
      }

      const credit = await db.wallet.updateMany({
        where: { user_id: tx.receiver },
        data: { balance: { increment: amount } },
      });
      if (credit.count === 0) throw new SettlementError("invalid_transaction");
    });

    return "synced";
  } catch (err) {
    if (err instanceof SettlementError) return err.status;
    if (err.code === "P2002") return "duplicate";
    // Foreign-key failure: sender or receiver user does not exist.
    if (err.code === "P2003") return "invalid_transaction";
    logger.error("Offline transaction settlement failed", err);
    return "failed";
  }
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
