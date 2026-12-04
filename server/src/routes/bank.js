const express = require('express');
const router = express.Router();
const prisma = require('../config/db');
const authMiddleware = require('../middleware/authMiddleware');
const { moneyLimiter } = require('../middleware/rateLimit');
const { parseAmount } = require('../utils/money');
const { HttpError } = require('../utils/httpError');
const logger = require('../utils/logger');

const MIN_WITHDRAWAL = 10;
const IFSC_PATTERN = /^[A-Z]{4}0[A-Z0-9]{6}$/;
const ACCOUNT_NUMBER_PATTERN = /^[A-Za-z0-9]{9,18}$/;

// ── GET /api/bank-account ────────────────────────────────────────────────────
router.get('/bank-account', authMiddleware, async (req, res) => {
  try {
    const account = await prisma.bankAccount.findUnique({
      where: { user_id: req.user.id },
    });

    if (!account) {
      return res.status(404).json({ detail: 'No bank account linked' });
    }

    return res.json({
      account_number:       account.accountNumber,
      ifsc_code:            account.ifscCode,
      account_holder_name:  account.accountHolderName,
      created_at:           account.createdAt,
    });
  } catch (err) {
    logger.error('GET /bank-account failed', err);
    return res.status(500).json({ detail: 'Server error' });
  }
});

// ── POST /api/bank-account ───────────────────────────────────────────────────
router.post('/bank-account', authMiddleware, async (req, res) => {
  const { account_number, ifsc_code, account_holder_name } = req.body ?? {};

  if (!account_number || !ifsc_code || !account_holder_name) {
    return res.status(400).json({ detail: 'All fields are required' });
  }

  if (
    typeof account_number !== 'string' ||
    typeof ifsc_code !== 'string' ||
    typeof account_holder_name !== 'string' ||
    account_holder_name.trim().length === 0 ||
    account_holder_name.length > 100
  ) {
    return res.status(400).json({ detail: 'Invalid input' });
  }

  const ifsc = ifsc_code.trim().toUpperCase();
  if (!IFSC_PATTERN.test(ifsc)) {
    return res.status(400).json({ detail: 'Invalid IFSC code' });
  }

  const accountNumber = account_number.trim();
  if (!ACCOUNT_NUMBER_PATTERN.test(accountNumber)) {
    return res.status(400).json({ detail: 'Invalid account number' });
  }

  const holderName = account_holder_name.trim();

  try {
    const account = await prisma.bankAccount.upsert({
      where:  { user_id: req.user.id },
      update: {
        accountNumber,
        ifscCode:          ifsc,
        accountHolderName: holderName,
      },
      create: {
        user_id:           req.user.id,
        accountNumber,
        ifscCode:          ifsc,
        accountHolderName: holderName,
      },
    });

    return res.json({ message: 'Bank account saved', id: account.id });
  } catch (err) {
    logger.error('POST /bank-account failed', err);
    return res.status(500).json({ detail: 'Server error' });
  }
});

// ── DELETE /api/bank-account ─────────────────────────────────────────────────
router.delete('/bank-account', authMiddleware, async (req, res) => {
  try {
    await prisma.bankAccount.delete({
      where: { user_id: req.user.id },
    });
    return res.json({ message: 'Bank account removed' });
  } catch (err) {
    // P2025 = record not found
    if (err.code === 'P2025') {
      return res.status(404).json({ detail: 'No bank account found' });
    }
    logger.error('DELETE /bank-account failed', err);
    return res.status(500).json({ detail: 'Server error' });
  }
});

// ── POST /api/withdraw ───────────────────────────────────────────────────────
router.post('/withdraw', authMiddleware, moneyLimiter, async (req, res) => {
  const rawAmount = req.body?.amount;

  // The existing client sends a JSON number; keep rejecting anything else.
  if (typeof rawAmount !== 'number') {
    return res.status(400).json({ detail: 'Invalid amount' });
  }
  const parsed = parseAmount(rawAmount);
  if (parsed.error) {
    return res.status(400).json({ detail: 'Invalid amount' });
  }
  const { amount } = parsed;
  if (amount.lt(MIN_WITHDRAWAL)) {
    return res.status(400).json({ detail: 'Minimum withdrawal is ₹10' });
  }

  const userId = req.user.id;

  try {
    // Everything happens in one transaction, and the debit is conditional on
    // the balance still covering the amount, so concurrent withdrawals cannot
    // overdraw the wallet (the old read-then-decrement could).
    const { updatedWallet, withdrawal } = await prisma.$transaction(async (db) => {
      const wallet = await db.wallet.findUnique({ where: { user_id: userId } });
      if (!wallet) throw new HttpError(404, 'Wallet not found');

      const available = wallet.balance.minus(wallet.locked_balance);
      const insufficient = new HttpError(
        400,
        `Insufficient balance. Available: ₹${available.toFixed(2)}`
      );
      if (amount.gt(available)) throw insufficient;

      const bankAccount = await db.bankAccount.findUnique({ where: { user_id: userId } });
      if (!bankAccount) throw new HttpError(400, 'No bank account linked');

      const debit = await db.wallet.updateMany({
        where: { user_id: userId, balance: { gte: amount.plus(wallet.locked_balance) } },
        data:  { balance: { decrement: amount } },
      });
      if (debit.count === 0) throw insufficient;

      const created = await db.withdrawal.create({
        data: { user_id: userId, amount, status: 'pending' },
      });
      const refreshed = await db.wallet.findUnique({ where: { user_id: userId } });
      return { updatedWallet: refreshed, withdrawal: created };
    });

    // TODO: Trigger Razorpay Payout API here in production
    // const payout = await razorpay.payouts.create({ ... })
    // await prisma.withdrawal.update({ where: { id: withdrawal.id }, data: { status: 'processing' } })

    return res.json({
      withdrawal_id: withdrawal.id,
      status:        withdrawal.status,
      amount:        withdrawal.amount,
      new_balance:   updatedWallet.balance,
    });
  } catch (err) {
    if (err instanceof HttpError) {
      return res.status(err.status).json({ detail: err.message });
    }
    logger.error('POST /withdraw failed', err);
    return res.status(500).json({ detail: 'Server error' });
  }
});

// ── GET /api/withdrawals ─────────────────────────────────────────────────────
router.get('/withdrawals', authMiddleware, async (req, res) => {
  try {
    const withdrawals = await prisma.withdrawal.findMany({
      where:   { user_id: req.user.id },
      orderBy: { createdAt: 'desc' },
      take:    20,
    });

    return res.json(withdrawals.map(w => ({
      id:           w.id,
      amount:       w.amount,
      status:       w.status,
      created_at:   w.createdAt,
      processed_at: w.processedAt,
    })));
  } catch (err) {
    logger.error('GET /withdrawals failed', err);
    return res.status(500).json({ detail: 'Server error' });
  }
});

module.exports = router;
