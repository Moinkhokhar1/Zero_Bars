const express = require('express');
const router = express.Router();
const crypto = require('crypto');
const prisma = require('../config/db');
const authMiddleware = require('../middleware/authMiddleware');
const { parseAmount, generateNonce } = require('../utils/money');
const { normalizePhone } = require('../utils/phoneUtils');
const { createRateLimiter } = require('../middleware/rateLimit');
const logger = require('../utils/logger');

// Gateway traffic is authenticated by API key; the limiter only caps abuse
// of a leaked key and failed-auth floods.
const internalLimiter = createRateLimiter({ windowMs: 60 * 1000, max: 120 });

// ── Internal API key middleware (constant-time comparison) ────
function requireInternalKey(req, res, next) {
  const provided = Buffer.from(req.headers['x-api-key'] ?? '', 'utf8');
  const expected = Buffer.from(process.env.BACKEND_API_KEY ?? '', 'utf8');

  const valid =
    provided.length === expected.length &&
    expected.length > 0 &&
    crypto.timingSafeEqual(provided, expected);

  if (!valid) {
    return res.status(401).json({ success: false, message: 'Unauthorized' });
  }
  next();
}

// ─────────────────────────────────────────────────────────────
// ENDPOINT 1: GET /api/users/:id/sms-key
// Called by the gateway to fetch a sender's key for HMAC verification.
// Does NOT generate one — the client must have synced it first.
// ─────────────────────────────────────────────────────────────
router.get('/users/:id/sms-key', internalLimiter, requireInternalKey, async (req, res) => {
  try {
    const { id } = req.params;

    const user = await prisma.user.findUnique({
      where: { id },
      select: { id: true, sms_secret_key: true },
    });

    if (!user) {
      return res.status(404).json({ success: false, message: 'User not found' });
    }

    if (!user.sms_secret_key) {
      // Do NOT generate a key here — the client owns key generation.
      // A server-generated fallback would never match the client's copy.
      return res.status(409).json({
        success: false,
        message: 'SMS key not yet synced for this user. Ask the app to sync it first.',
      });
    }

    return res.json({ success: true, secretKey: user.sms_secret_key });
  } catch (err) {
    logger.error('GET /users/:id/sms-key failed', err);
    return res.status(500).json({ success: false, message: 'Server error' });
  }
});

// ─────────────────────────────────────────────────────────────
// ENDPOINT 2: POST /api/wallet/sms-transfer
// Called by the gateway after it has independently verified the HMAC.
// ─────────────────────────────────────────────────────────────
router.post('/wallet/sms-transfer', internalLimiter, requireInternalKey, async (req, res) => {
  const { senderId, receiverId, amount } = req.body ?? {};

  if (!senderId || !receiverId || !amount) {
    return res.status(400).json({ success: false, message: 'Missing fields' });
  }

  if (typeof senderId !== 'string' || typeof receiverId !== 'string') {
    return res.status(400).json({ success: false, message: 'Missing fields' });
  }

  const parsedAmount = parseAmount(amount);
  if (parsedAmount.error) {
    return res.status(400).json({ success: false, message: 'Invalid amount' });
  }
  const numericAmount = parsedAmount.amount;

  if (senderId === receiverId) {
    return res.status(400).json({ success: false, message: 'Cannot transfer to yourself' });
  }

  try {
    const result = await prisma.$transaction(async (tx) => {
      const sender = await tx.user.findUnique({
        where: { id: senderId },
        select: { id: true, name: true, phone: true },
      });
      const receiver = await tx.user.findUnique({
        where: { id: receiverId },
        select: { id: true, name: true, phone: true },
      });

      if (!sender) throw new Error('Sender not found');
      if (!receiver) throw new Error('Receiver not found');
      if (!receiver.phone) throw new Error('Receiver has no phone number registered');

      const receiverWallet = await tx.wallet.findUnique({ where: { user_id: receiverId } });
      if (!receiverWallet) throw new Error('Receiver wallet not found');

      // Atomic, conditional debit in one statement: Postgres checks
      // (balance - locked_balance) >= amount as part of the same write
      // that performs it, so two concurrent SMS transfers from the same
      // sender can't both read a "sufficient" balance and both succeed.
      // Prisma's query builder can't express a column-vs-column
      // comparison in a WHERE clause, hence the raw SQL here.
      const debited = await tx.$executeRaw`
        UPDATE "Wallet"
        SET balance = balance - ${numericAmount}
        WHERE user_id = ${senderId}
          AND (balance - locked_balance) >= ${numericAmount}
      `;

      if (debited === 0) {
        // Either the sender has no wallet row, or balance was insufficient.
        const senderWallet = await tx.wallet.findUnique({ where: { user_id: senderId } });
        if (!senderWallet) throw new Error('Sender wallet not found');
        throw new Error('Insufficient balance');
      }

      await tx.wallet.update({
        where: { user_id: receiverId },
        data: { balance: { increment: numericAmount } },
      });

      const nonce = generateNonce();
      const signature = crypto
        .createHash('sha256')
        .update(`${senderId}:${receiverId}:${numericAmount.toString()}:${nonce}`)
        .digest('hex');

      await tx.transaction.create({
        data: {
          sender_id: senderId,
          receiver_id: receiverId,
          amount: numericAmount,
          status: 'completed',
          nonce,
          signature,
          is_offline: true,
        },
      });

      return {
        senderName: sender.name,
        senderPhone: sender.phone,
        receiverName: receiver.name,
        receiverPhone: receiver.phone,
      };
    });

    return res.json({
      success: true,
      senderName: result.senderName,
      senderPhone: result.senderPhone,
      receiverName: result.receiverName,
      receiverPhone: result.receiverPhone,
      amount: numericAmount.toFixed(2),
    });
  } catch (err) {
    // Client-facing message stays generic-ish; full error only in logs.
    logger.error('POST /wallet/sms-transfer failed', err);
    const knownErrors = [
      'Sender not found',
      'Receiver not found',
      'Receiver has no phone number registered',
      'Sender wallet not found',
      'Receiver wallet not found',
      'Insufficient balance',
    ];
    const message = knownErrors.includes(err.message) ? err.message : 'Transfer failed';
    return res.status(400).json({ success: false, message });
  }
});

// ─────────────────────────────────────────────────────────────
// ENDPOINT 3: POST /api/users/sync-sms-key   (requires login)
// ─────────────────────────────────────────────────────────────
router.post('/users/sync-sms-key', authMiddleware, async (req, res) => {
  try {
    const userId = req.user.id;

    const { secretKey } = req.body ?? {};
    if (!secretKey || typeof secretKey !== 'string' || secretKey.length < 16 || secretKey.length > 512) {
      return res.status(400).json({ success: false, message: 'Invalid secret key' });
    }

    await prisma.user.update({
      where: { id: userId },
      data: { sms_secret_key: secretKey },
    });

    return res.json({ success: true, message: 'SMS key synced' });
  } catch (err) {
    logger.error('POST /users/sync-sms-key failed', err);
    return res.status(500).json({ success: false, message: 'Server error' });
  }
});

// ─────────────────────────────────────────────────────────────
// ENDPOINT 4: POST /api/users/register-phone   (requires login)
// ─────────────────────────────────────────────────────────────
router.post('/users/register-phone', authMiddleware, async (req, res) => {
  try {
    const userId = req.user.id;

    const { phone } = req.body ?? {};
    if (!phone) return res.status(400).json({ success: false, message: 'Phone required' });

    const normalized = normalizePhone(phone);
    if (!normalized) return res.status(400).json({ success: false, message: 'Invalid phone number' });

    await prisma.user.update({
      where: { id: userId },
      data: { phone: normalized },
    });

    return res.json({ success: true, message: 'Phone registered' });
  } catch (err) {
    if (err.code === 'P2002') {
      return res.status(400).json({ success: false, message: 'Phone already registered to another account' });
    }
    logger.error('POST /users/register-phone failed', err);
    return res.status(500).json({ success: false, message: 'Server error' });
  }
});

module.exports = router;