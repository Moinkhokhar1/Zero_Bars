const prisma = require("../config/db");
const logger = require("../utils/logger");
const { parseAmount, generateNonce } = require("../utils/money");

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

module.exports = {
  getWallet,
  getTransactions,
  transferMoney,
  getLatestIncoming,
  rechargeOfflineWallet,
};
