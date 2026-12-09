const express = require('express');
const router = express.Router();
const crypto = require('crypto');
const prisma = require('../config/db');
const authMiddleware = require('../middleware/authMiddleware');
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
// ENDPOINT 2: GET /api/users/:id/notify-info
// Called by the gateway after HMAC verification, to SMS the receiver
// that a payment was *initiated*. Does not move money.
// ─────────────────────────────────────────────────────────────
router.get('/users/:id/notify-info', internalLimiter, requireInternalKey, async (req, res) => {
  try {
    const { id } = req.params;
    const user = await prisma.user.findUnique({
      where: { id },
      select: { id: true, name: true, phone: true },
    });

    if (!user) {
      return res.status(404).json({ success: false, message: 'User not found' });
    }

    return res.json({
      success: true,
      id: user.id,
      name: user.name ?? null,
      phone: user.phone ?? null,
    });
  } catch (err) {
    logger.error('GET /users/:id/notify-info failed', err);
    return res.status(500).json({ success: false, message: 'Server error' });
  }
});

// Old gateway builds called this to settle. Settlement is only
// POST /api/sync/transactions. Keep the route so a stale gateway cannot
// move money; it gets a clear 410.
router.post('/wallet/sms-transfer', internalLimiter, requireInternalKey, (_req, res) => {
  return res.status(410).json({
    success: false,
    message: 'SMS does not settle wallets. Settlement happens on POST /api/sync/transactions.',
  });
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