const { Prisma } = require("@prisma/client");
const prisma = require("../config/db");
const logger = require("../utils/logger");

const DEFAULT_MAX_AGE_HOURS = 48;

/** How long an offline payment stays valid, counted from its own timestamp. */
function offlineTxMaxAgeMs() {
  const hours = Number(process.env.OFFLINE_TX_MAX_AGE_HOURS);
  return (Number.isFinite(hours) && hours > 0 ? hours : DEFAULT_MAX_AGE_HOURS) * 60 * 60 * 1000;
}

/** Epoch milliseconds from a number, a numeric string or an ISO date string; else null. */
function toTimestampMs(value) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim() !== "") {
    if (/^\d+$/.test(value.trim())) return Number(value.trim());
    const parsed = Date.parse(value);
    return Number.isNaN(parsed) ? null : parsed;
  }
  return null;
}

class SettlementError extends Error {
  constructor(status) {
    super(status);
    this.status = status;
  }
}

/**
 * The ONE place an offline payment moves money. Both settlement paths call
 * it: the app's /sync/transactions and the SMS gateway's /wallet/sms-transfer.
 *
 * The Transaction row is inserted with id = txId. That primary key is the
 * idempotency key shared by both paths, so whichever path arrives second
 * gets "duplicate" and moves no money. A payment can therefore be reported
 * by the sender's app, by the SMS, or by both, and is settled exactly once.
 *
 * Money moves only inside one database transaction:
 *   sender.offline_balance -= amount   (conditional: must cover it)
 *   sender.locked_balance  -= min(amount, locked_balance)
 *   receiver.balance       += amount
 *
 * Validity rules (timestampMs is when the sender's device created the payment):
 *   - expired:         older than the 48h validity window (OFFLINE_TX_MAX_AGE_HOURS)
 *   - release_pending: created after the sender asked to release their offline
 *                      wallet. Only payments created before that request can
 *                      settle, and they all expire by the time the release
 *                      completes, so the release can never be double-spent.
 *
 * Returns one of: "synced" | "duplicate" | "insufficient_offline_balance"
 *                 | "expired" | "release_pending" | "invalid_transaction" | "failed"
 */
async function settleOffline({ txId, senderId, receiverId, amount, nonce, signature, timestampMs }) {
  try {
    await prisma.$transaction(async (db) => {
      // Insert first: the unique id/nonce constraints reject replays before
      // any balance is touched.
      await db.transaction.create({
        data: {
          id: txId,
          sender_id: senderId,
          receiver_id: receiverId,
          amount,
          status: "completed",
          nonce,
          signature,
          is_offline: true,
        },
      });

      if (Date.now() - timestampMs > offlineTxMaxAgeMs()) throw new SettlementError("expired");

      const senderWallet = await db.wallet.findUnique({
        where: { user_id: senderId },
        select: { offline_release_requested_at: true },
      });
      const releaseRequestedAt = senderWallet?.offline_release_requested_at;
      if (releaseRequestedAt && timestampMs >= releaseRequestedAt.getTime()) {
        throw new SettlementError("release_pending");
      }

      // The sender's main `balance` was already debited when they recharged
      // their offline wallet. Spend from the offline pool, atomically and
      // only if it covers the amount.
      const debit = await db.wallet.updateMany({
        where: { user_id: senderId, offline_balance: { gte: amount } },
        data: { offline_balance: { decrement: amount } },
      });
      if (debit.count === 0) throw new SettlementError("insufficient_offline_balance");

      // The debit above holds the row lock, so this read is stable.
      const wallet = await db.wallet.findUnique({
        where: { user_id: senderId },
        select: { locked_balance: true },
      });
      const lockedRelease = Prisma.Decimal.min(amount, wallet.locked_balance);
      if (lockedRelease.gt(0)) {
        await db.wallet.update({
          where: { user_id: senderId },
          data: { locked_balance: { decrement: lockedRelease } },
        });
      }

      const credit = await db.wallet.updateMany({
        where: { user_id: receiverId },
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

module.exports = { settleOffline, offlineTxMaxAgeMs, toTimestampMs };
