const express = require('express');
const router = express.Router();
const crypto = require('crypto');
const prisma = require('../config/db');
const authMiddleware = require('../middleware/authMiddleware');
const { parseAmount, generateNonce } = require('../utils/money');
const { normalizePhone } = require('../utils/phoneUtils');
const { createRateLimiter } = require('../middleware/rateLimit');
const logger = require('../utils/logger');
const { settleOffline, toTimestampMs } = require('../services/offlineSettlement');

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
//
// Settles an OFFLINE payment: the sender's offline wallet pays, exactly as
// the app's /sync/transactions does, and through the same settleOffline().
// The txId (generated on the sender's device, covered by the SMS HMAC) is the
// idempotency key shared with the sync path: if the app already synced this
// payment (or the SMS is delivered twice) the result is `duplicate: true`
// and no money moves. This endpoint never touches the sender's main balance.
// ─────────────────────────────────────────────────────────────
const TX_ID_PATTERN = /^[A-Za-z0-9_-]{1,100}$/;

const SMS_ERRORS = {
  insufficient_offline_balance: 'Insufficient offline balance',
  invalid_transaction: 'Invalid transaction',
  expired: 'Payment expired',
  release_pending: 'Offline wallet is being released',
};

router.post('/wallet/sms-transfer', internalLimiter, requireInternalKey, async (req, res) => {
  const { txId, senderId, receiverId, amount, timestamp } = req.body ?? {};

  if (!txId || !senderId || !receiverId || !amount || !timestamp) {
    return res.status(400).json({ success: false, message: 'Missing fields' });
  }

  if (typeof txId !== 'string' || typeof senderId !== 'string' || typeof receiverId !== 'string') {
    return res.status(400).json({ success: false, message: 'Missing fields' });
  }

  if (!TX_ID_PATTERN.test(txId)) {
    return res.status(400).json({ success: false, message: 'Invalid transaction id' });
  }

  const parsedAmount = parseAmount(amount);
  if (parsedAmount.error) {
    return res.status(400).json({ success: false, message: 'Invalid amount' });
  }
  const numericAmount = parsedAmount.amount;

  // When the sender's device created the payment, in epoch milliseconds
  // (the gateway took it from the HMAC-verified SMS).
  const timestampMs = toTimestampMs(timestamp);
  if (timestampMs === null) {
    return res.status(400).json({ success: false, message: 'Invalid timestamp' });
  }

  if (senderId === receiverId) {
    return res.status(400).json({ success: false, message: 'Cannot transfer to yourself' });
  }

  try {
    const status = await settleOffline({
      txId,
      senderId,
      receiverId,
      amount: numericAmount,
      nonce: generateNonce(),
      signature: 'sms-gateway',
      timestampMs,
    });

    if (status !== 'synced' && status !== 'duplicate') {
      if (status === 'failed') {
        return res.status(500).json({ success: false, message: 'Transfer failed' });
      }
      return res.status(400).json({ success: false, message: SMS_ERRORS[status] || 'Transfer failed' });
    }

    const [sender, receiver] = await Promise.all([
      prisma.user.findUnique({ where: { id: senderId }, select: { name: true, phone: true } }),
      prisma.user.findUnique({ where: { id: receiverId }, select: { name: true, phone: true } }),
    ]);

    return res.json({
      success: true,
      duplicate: status === 'duplicate',
      senderName: sender?.name ?? null,
      senderPhone: sender?.phone ?? null,
      receiverName: receiver?.name ?? null,
      // May be null: the money is settled either way; the gateway just can't
      // text the receiver, who will see the payment in the app.
      receiverPhone: receiver?.phone ?? null,
      amount: numericAmount.toFixed(2),
    });
  } catch (err) {
    logger.error('POST /wallet/sms-transfer failed', err);
    return res.status(500).json({ success: false, message: 'Transfer failed' });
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