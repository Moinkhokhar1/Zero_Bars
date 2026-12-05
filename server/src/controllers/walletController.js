const prisma = require("../config/db");
const logger = require("../utils/logger");
const { parseAmount, generateNonce } = require("../utils/money");
const { offlineTxMaxAgeMs } = require("../services/offlineSettlement");

const MAX_NOTE_LENGTH = 200;
const DEFAULT_HISTORY_LIMIT = 500;
const MAX_HISTORY_LIMIT = 1000;

const getWallet = async (req, res) => {
  try {
    const wallet = await prisma.wallet.findUnique({
      where: { user_id: req.user.id },
    });

    res.status(200).json(wallet);
  } catch (error) {
    logger.error("getWallet failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

const getTransactions = async (req, res) => {
  try {
    const requested = Number.parseInt(req.query.limit, 10);
    const take = Number.isInteger(requested) && requested > 0
      ? Math.min(requested, MAX_HISTORY_LIMIT)
      : DEFAULT_HISTORY_LIMIT;

    const transactions = await prisma.transaction.findMany({
      where: {
        OR: [
          { sender_id: req.user.id },
          { receiver_id: req.user.id },
        ],
      },
      include: {
        sender: { select: { id: true, name: true, phone: true } },
        receiver: { select: { id: true, name: true, phone: true } },
      },
      orderBy: { created_at: "desc" },
      take,
    });

    const safeTransactions = transactions.map((tx) => ({
      ...tx,
      nonce: tx.nonce.toString(),
      senderName: tx.sender?.name || null,
      receiverName: tx.receiver?.name || null,
    }));

    res.status(200).json(safeTransactions);
  } catch (error) {
    logger.error("getTransactions failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

const transferMoney = async (req, res) => {
  try {
    const { receiverId, amount: rawAmount, note } = req.body ?? {};
    const senderId = req.user.id;

    if (!receiverId || typeof receiverId !== "string" || receiverId.length > 64) {
      return res.status(400).json({
        success: false,
        message: "receiverId is required",
      });
    }

    if (receiverId === senderId) {
      return res.status(400).json({
        success: false,
        message: "Cannot transfer to yourself",
      });
    }

    const parsed = parseAmount(rawAmount);
    if (parsed.error) {
      return res.status(400).json({ success: false, message: parsed.error });
    }
    const { amount } = parsed;

    if (note !== undefined && note !== null && (typeof note !== "string" || note.length > MAX_NOTE_LENGTH)) {
      return res.status(400).json({
        success: false,
        message: `note must be a string of at most ${MAX_NOTE_LENGTH} characters`,
      });
    }

    const receiverWallet = await prisma.wallet.findUnique({
      where: { user_id: receiverId },
      select: { user: { select: { name: true } } },
    });

    if (!receiverWallet) {
      return res.status(404).json({
        success: false,
        message: "Receiver not found",
      });
    }

    let createdTransaction;

    // One retry covers a nonce collision with another server instance.
    for (let attempt = 0; attempt < 2 && !createdTransaction; attempt += 1) {
      try {
        createdTransaction = await prisma.$transaction(async (tx) => {
          // Atomic, conditional debit: succeeds only if the balance covers it,
          // so concurrent transfers can never overdraw the wallet.
          const debit = await tx.wallet.updateMany({
            where: { user_id: senderId, balance: { gte: amount } },
            data: { balance: { decrement: amount } },
          });

          if (debit.count === 0) {
            throw new Error("INSUFFICIENT_FUNDS");
          }

          await tx.wallet.update({
            where: { user_id: receiverId },
            data: { balance: { increment: amount } },
          });

          return tx.transaction.create({
            data: {
              sender_id: senderId,
              receiver_id: receiverId,
              amount,
              status: "completed",
              nonce: generateNonce(),
              signature: "online-transfer",
              note: note?.trim() || null,
              is_offline: false,
            },
          });
        });
      } catch (err) {
        if (err.message === "INSUFFICIENT_FUNDS") {
          return res.status(400).json({
            success: false,
            message: "Insufficient balance",
          });
        }
        const nonceCollision = err.code === "P2002" && attempt === 0;
        if (!nonceCollision) throw err;
      }
    }

    res.json({
      success: true,
      receiverName: receiverWallet.user.name,
      transactionId: createdTransaction.id,
      createdAt: createdTransaction.created_at,
    });
  } catch (error) {
    logger.error("transferMoney failed", error);

    res.status(500).json({
      success: false,
      message: "Transfer failed",
    });
  }
};

const getLatestIncoming = async (req, res) => {
  try {
    const userId = req.user.id;
    const { after } = req.query;

    let afterDate;
    if (after !== undefined) {
      afterDate = typeof after === "string" ? new Date(after) : new Date(NaN);
      if (Number.isNaN(afterDate.getTime())) {
        return res.status(400).json({ error: "Invalid 'after' timestamp" });
      }
    }

    const transactions = await prisma.transaction.findMany({
      where: {
        receiver_id: userId,
        status: "completed",
        ...(afterDate ? { created_at: { gt: afterDate } } : {}),
      },
      orderBy: { created_at: "desc" },
      take: 10,
      include: { sender: { select: { name: true } } },
    });

    res.json({
      transactions: transactions.map((tx) => ({
        id: tx.id,
        amount: tx.amount,
        senderName: tx.sender?.name || null,
        createdAt: tx.created_at.toISOString(),
      })),
    });
  } catch (error) {
    logger.error("getLatestIncoming failed", error);

    res.status(500).json({
      error: "Server error",
    });
  }
};

/// Moves real money from the user's main balance into their offline
/// spending pool. This happens ONLINE, server-side, atomically — by the
/// time the app goes offline, the server has already debited the main
/// balance. That's what makes offline spending's worst-case loss bounded
/// and never a platform accounting error: `balance` is correct the
/// instant this completes, regardless of what happens to the device
/// afterward (lost, uninstalled, never synced).
const rechargeOfflineWallet = async (req, res) => {
  try {
    const userId = req.user.id;

    const parsed = parseAmount(req.body?.amount);
    if (parsed.error) {
      return res.status(400).json({ success: false, message: parsed.error });
    }
    const { amount } = parsed;

    let updatedWallet;

    for (let attempt = 0; attempt < 2 && !updatedWallet; attempt += 1) {
      try {
        updatedWallet = await prisma.$transaction(async (tx) => {
          // Money added now would be swept back by the pending release.
          const current = await tx.wallet.findUnique({
            where: { user_id: userId },
            select: { offline_release_requested_at: true },
          });
          if (current?.offline_release_requested_at) throw new Error("RELEASE_PENDING");

          // Atomic + conditional: only succeeds if balance actually covers
          // it, same pattern as transferMoney — prevents a race between
          // two concurrent recharge requests over-debiting the balance.
          const debit = await tx.wallet.updateMany({
            where: { user_id: userId, balance: { gte: amount } },
            data: { balance: { decrement: amount } },
          });

          if (debit.count === 0) {
            throw new Error("INSUFFICIENT_FUNDS");
          }

          const wallet = await tx.wallet.update({
            where: { user_id: userId },
            data: { offline_balance: { increment: amount } },
          });

          // Audit trail — a self-transfer record so recharge shows up in
          // transaction history same as any other movement of funds.
          await tx.transaction.create({
            data: {
              sender_id: userId,
              receiver_id: userId,
              amount,
              status: "completed",
              nonce: generateNonce(),
              signature: "offline-wallet-recharge",
              note: "Offline wallet recharge",
              is_offline: false,
            },
          });

          return wallet;
        });
      } catch (err) {
        if (err.message === "RELEASE_PENDING") {
          return res.status(409).json({
            success: false,
            message: "An offline wallet release is in progress. Cancel it to recharge.",
          });
        }
        if (err.message === "INSUFFICIENT_FUNDS") {
          return res.status(400).json({
            success: false,
            message: "Insufficient balance",
          });
        }
        const nonceCollision = err.code === "P2002" && attempt === 0;
        if (!nonceCollision) throw err;
      }
    }

    res.json({
      success: true,
      wallet: updatedWallet,
    });
  } catch (error) {
    logger.error("rechargeOfflineWallet failed", error);
    res.status(500).json({
      success: false,
      message: "Recharge failed",
    });
  }
};

/// Moves the unspent offline wallet back to the main balance, safely.
///
/// Offline payments are valid for 48h (OFFLINE_TX_MAX_AGE_HOURS) from the
/// moment the sender's device created them, and the server cannot know about
/// one it has not received yet (the app may have been deleted before it
/// synced). So the release is two steps with one endpoint:
///
///   1st call: records the request. From then on the server only settles
///             payments created BEFORE the request. Responds 202 `pending`
///             with `releaseAt` (= request + 48h). Repeat calls stay 202.
///   after releaseAt: every payment created before the request has expired,
///             so nothing can still be in flight. The call moves the whole
///             offline balance to `balance` atomically and responds 200.
const releaseOfflineWallet = async (req, res) => {
  try {
    const userId = req.user.id;
    const maxAgeMs = offlineTxMaxAgeMs();

    let outcome;
    for (let attempt = 0; attempt < 2 && !outcome; attempt += 1) {
      try {
        outcome = await prisma.$transaction(async (tx) => {
          const wallet = await tx.wallet.findUnique({
            where: { user_id: userId },
            select: { offline_balance: true, offline_release_requested_at: true },
          });
          if (!wallet) return { kind: "no_wallet" };

          const now = new Date();
          const requestedAt = wallet.offline_release_requested_at;

          if (!requestedAt) {
            if (wallet.offline_balance.lte(0)) return { kind: "nothing" };
            await tx.wallet.update({
              where: { user_id: userId },
              data: { offline_release_requested_at: now },
            });
            return {
              kind: "pending",
              requestedAt: now,
              releaseAt: new Date(now.getTime() + maxAgeMs),
              amount: wallet.offline_balance,
            };
          }

          const releaseAt = new Date(requestedAt.getTime() + maxAgeMs);
          if (now < releaseAt) {
            return { kind: "pending", requestedAt, releaseAt, amount: wallet.offline_balance };
          }

          // Window elapsed: complete the release. The balance condition
          // makes it a no-op if anything touched the wallet since we read it.
          const amount = wallet.offline_balance;
          const claim = await tx.wallet.updateMany({
            where: {
              user_id: userId,
              offline_release_requested_at: { lte: new Date(now.getTime() - maxAgeMs) },
              offline_balance: amount,
            },
            data: {
              offline_balance: 0,
              locked_balance: 0,
              offline_release_requested_at: null,
              balance: { increment: amount },
            },
          });
          if (claim.count === 0) return { kind: "conflict" };

          if (amount.gt(0)) {
            await tx.transaction.create({
              data: {
                sender_id: userId,
                receiver_id: userId,
                amount,
                status: "completed",
                nonce: generateNonce(),
                signature: "offline-wallet-release",
                note: "Offline wallet release",
                is_offline: false,
              },
            });
          }
          return { kind: "released", amount };
        });
      } catch (err) {
        const nonceCollision = err.code === "P2002" && attempt === 0;
        if (!nonceCollision) throw err;
      }
    }

    switch (outcome?.kind) {
      case "no_wallet":
        return res.status(404).json({ success: false, message: "Wallet not found" });
      case "nothing":
        return res.status(400).json({ success: false, message: "Nothing to release" });
      case "conflict":
        return res.status(409).json({ success: false, message: "Wallet changed, try again" });
      case "pending":
        return res.status(202).json({
          success: true,
          status: "pending",
          requestedAt: outcome.requestedAt,
          releaseAt: outcome.releaseAt,
          offlineBalance: outcome.amount.toString(),
        });
      case "released": {
        const wallet = await prisma.wallet.findUnique({ where: { user_id: userId } });
        return res.json({
          success: true,
          status: "released",
          released: outcome.amount.toString(),
          wallet,
        });
      }
      default:
        return res.status(500).json({ success: false, message: "Release failed" });
    }
  } catch (error) {
    logger.error("releaseOfflineWallet failed", error);
    res.status(500).json({ success: false, message: "Release failed" });
  }
};

/// Cancels a pending release so the offline wallet can be used again.
const cancelOfflineRelease = async (req, res) => {
  try {
    await prisma.wallet.updateMany({
      where: { user_id: req.user.id },
      data: { offline_release_requested_at: null },
    });
    res.json({ success: true });
  } catch (error) {
    logger.error("cancelOfflineRelease failed", error);
    res.status(500).json({ success: false, message: "Cancel failed" });
  }
};

module.exports = {
  getWallet,
  getTransactions,
  transferMoney,
  getLatestIncoming,
  rechargeOfflineWallet,
  releaseOfflineWallet,
  cancelOfflineRelease,
};
