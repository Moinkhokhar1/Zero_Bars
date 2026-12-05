require('dotenv').config();
const express = require('express');
const bodyParser = require('body-parser');
const twilio = require('twilio');
const axios = require('axios');
const crypto = require('crypto');
const Redis = require('ioredis');

const app = express();
app.use(bodyParser.urlencoded({ extended: false }));
app.use(bodyParser.json());

const BACKEND_URL = process.env.BACKEND_API_URL;
const BACKEND_KEY = process.env.BACKEND_API_KEY;
const PUBLIC_BASE_URL = process.env.PUBLIC_BASE_URL;
const GATEWAY_NUMBER = process.env.GATEWAY_NUMBER || process.env.TWILIO_PHONE_NUMBER;
// A payment SMS is accepted if its timestamp is within this many seconds of
// now. Double-settlement is prevented by the txId in the database, not by
// this window, so it can be generous enough to survive slow SMS delivery.
const SMS_MAX_AGE_SECONDS = parseInt(process.env.SMS_MAX_AGE_SECONDS || '600', 10);

if (!PUBLIC_BASE_URL) {
  console.error('FATAL: PUBLIC_BASE_URL is not set — Twilio signature verification cannot work without it.');
  process.exit(1);
}

const twilioClient = twilio(process.env.TWILIO_ACCOUNT_SID, process.env.TWILIO_AUTH_TOKEN);

// ─── Redis-backed nonce store (replaces in-memory Set) ────────
const redis = new Redis(process.env.REDIS_URL);
redis.on('error', (err) => console.error('[REDIS ERROR]', err.message));

/**
 * Atomically claims a nonce. Returns true if this is the first time we've
 * seen it (caller should proceed), false if it's a duplicate (caller should
 * reject). SET ... NX is atomic at the Redis level, so two near-simultaneous
 * webhook deliveries for the same nonce cannot both succeed.
 */
async function claimNonce(nonce) {
  const key = `sms:nonce:${nonce}`;
  const result = await redis.set(key, '1', 'EX', 300, 'NX'); // 5 min TTL
  return result === 'OK';
}

async function releaseNonce(nonce) {
  try {
    await redis.del(`sms:nonce:${nonce}`);
  } catch (err) {
    console.error('[NONCE RELEASE ERROR]', err.message);
  }
}

// ─── Twilio signature verification middleware ─────────────────
function verifyTwilioSignature(req, res, next) {
  const signature = req.headers['x-twilio-signature'];
  const url = `${PUBLIC_BASE_URL}${req.originalUrl}`;

  const valid =
    !!signature &&
    twilio.validateRequest(process.env.TWILIO_AUTH_TOKEN, signature, url, req.body);

  if (!valid) {
    console.warn(`[SMS] Rejected request with invalid/missing Twilio signature from ${req.ip}`);
    return res.status(403).send('<Response></Response>');
  }
  next();
}

// ─── Main SMS webhook ─────────────────────────────────────────
app.post('/sms/incoming', verifyTwilioSignature, async (req, res) => {
  const from = req.body.From || '';   // sender's phone number
  const body = (req.body.Body || '').trim();

  console.log(`[SMS] From: ${from} | Body: ${body}`);

  // Only process PAY# messages
  if (!body.startsWith('PAY#')) {
    return res.status(200).send('<Response></Response>');
  }

  try {
    const result = await processPaymentSms(from, body);

    if (result.success) {
      // Send confirmation to receiver (the money is already in their account
      // even if they have no phone registered)
      if (result.receiverPhone) {
        await sendSms(result.receiverPhone, `PAY_CONFIRM#${result.amount}#${result.senderName}`);
      }
      // Send receipt to sender
      await sendSms(from, `RECEIPT#Payment of Rs.${result.amount} sent to ${result.receiverName} successfully.`);
      console.log(`[OK] Payment processed: ${result.amount} from ${result.senderName} to ${result.receiverName}`);
    } else {
      // Notify sender of failure
      await sendSms(from, `FAILED#${result.error}`);
      console.log(`[FAIL] ${result.error}`);
    }
  } catch (err) {
    console.error('[ERROR]', err.message);
    await sendSms(from, 'FAILED#Server error. Please try again.');
  }

  // Always respond 200 to Twilio
  res.status(200).send('<Response></Response>');
});

// ─── Core payment processor ───────────────────────────────────
async function processPaymentSms(fromPhone, smsBody) {
  // 1. Parse payload: PAY#txId#senderId#receiverId#amount#timestamp#hmac
  //    txId is generated on the sender's device and is the idempotency key
  //    shared with the app's own sync, so a payment is settled exactly once
  //    however many times / over however many channels it is reported.
  const parts = smsBody.split('#');
  if (parts.length === 6) {
    // Old app versions (no txId) cannot be settled safely.
    return { success: false, error: 'Please update the app and retry.' };
  }
  if (parts.length !== 7) return { success: false, error: 'Invalid payment format.' };

  const [, txId, senderId, receiverId, amountStr, timestampStr, receivedHmac] = parts;
  const amount = parseFloat(amountStr);
  const timestamp = parseInt(timestampStr, 10);

  if (!/^[A-Za-z0-9_-]{1,100}$/.test(txId || '')) return { success: false, error: 'Invalid payment format.' };
  if (!senderId || !receiverId) return { success: false, error: 'Invalid payment format.' };
  if (senderId === receiverId) return { success: false, error: 'Cannot pay yourself.' };
  if (isNaN(amount) || amount <= 0) return { success: false, error: 'Invalid amount.' };
  if (isNaN(timestamp)) return { success: false, error: 'Invalid payment format.' };

  // 2. Freshness check
  const now = Math.floor(Date.now() / 1000);
  if (Math.abs(now - timestamp) > SMS_MAX_AGE_SECONDS) {
    return { success: false, error: 'Payment expired. Please retry.' };
  }

  // 3. Fetch sender's secret key from backend
  let senderSecretKey;
  try {
    const keyRes = await axios.get(`${BACKEND_URL}/users/${encodeURIComponent(senderId)}/sms-key`, {
      headers: { 'x-api-key': BACKEND_KEY },
    });
    senderSecretKey = keyRes.data.secretKey;
  } catch {
    return { success: false, error: 'Could not verify sender identity.' };
  }

  if (!senderSecretKey) {
    return { success: false, error: 'Could not verify sender identity.' };
  }

  // 4. Verify HMAC (32 hex chars = 128 bits, constant-time compare).
  //    The Dart signer must use the same raw string and .substring(0, 32).
  const raw = `${txId}:${senderId}:${receiverId}:${amountStr}:${timestampStr}`;
  const expectedHmac = crypto
    .createHmac('sha256', senderSecretKey)
    .update(raw)
    .digest('hex')
    .substring(0, 32);

  const expectedBuf = Buffer.from(expectedHmac, 'hex');
  const receivedBuf = Buffer.from(receivedHmac ?? '', 'hex');

  const hmacValid =
    expectedBuf.length === receivedBuf.length &&
    crypto.timingSafeEqual(expectedBuf, receivedBuf);

  if (!hmacValid) {
    return { success: false, error: 'Invalid signature. Payment rejected.' };
  }

  // 5. Duplicate-delivery guard. Claimed only AFTER the signature is
  //    verified (so junk can't burn nonces) and released if the backend call
  //    fails, so a legitimate retry isn't rejected as a "duplicate".
  //    Fail closed if Redis is down. Correctness does not depend on this:
  //    the backend rejects a repeated txId with duplicate: true.
  const nonce = txId;
  let nonceIsNew;
  try {
    nonceIsNew = await claimNonce(nonce);
  } catch (err) {
    console.error('[NONCE STORE ERROR]', err.message);
    return { success: false, error: 'Server temporarily unavailable. Please retry.' };
  }
  if (!nonceIsNew) {
    return { success: false, error: 'Duplicate transaction detected.' };
  }

  // 6. Call backend to settle from the sender's OFFLINE wallet
  let transferRes;
  try {
    transferRes = await axios.post(
      `${BACKEND_URL}/wallet/sms-transfer`,
      // timestamp (ms) lets the backend enforce the 48h validity window
      { txId, senderId, receiverId, amount: amountStr, timestamp: timestamp * 1000 },
      { headers: { 'x-api-key': BACKEND_KEY } }
    );
  } catch (err) {
    await releaseNonce(nonce);
    const msg = err.response?.data?.message || 'Transfer failed.';
    return { success: false, error: msg };
  }

  if (!transferRes.data.success) {
    await releaseNonce(nonce);
    return { success: false, error: transferRes.data.message || 'Transfer failed.' };
  }

  return {
    success: true,
    duplicate: !!transferRes.data.duplicate,
    amount: amount.toFixed(2),
    senderName: transferRes.data.senderName,
    receiverName: transferRes.data.receiverName,
    receiverPhone: transferRes.data.receiverPhone,
  };
}

// ─── SMS sender helper ────────────────────────────────────────
async function sendSms(to, message) {
  try {
    await twilioClient.messages.create({
      body: message,
      from: GATEWAY_NUMBER,
      to: to,
    });
    console.log(`[SMS SENT] To: ${to} | ${message}`);
  } catch (err) {
    console.error(`[SMS FAIL] To: ${to} | ${err.message}`);
  }
}

// ─── Health check ─────────────────────────────────────────────
app.get('/health', async (_, res) => {
  let redisOk = true;
  try {
    await redis.ping();
  } catch {
    redisOk = false;
  }
  res.json({ status: redisOk ? 'ok' : 'degraded', gateway: GATEWAY_NUMBER, redis: redisOk });
});

// ─── Start ────────────────────────────────────────────────────
const PORT = process.env.PORT || 3000;
app.listen(PORT, () => {
  console.log(`OfflinePay SMS Gateway running on port ${PORT}`);
  console.log(`Gateway number: ${GATEWAY_NUMBER}`);
  console.log(`Twilio webhook URL: POST /sms/incoming`);
});