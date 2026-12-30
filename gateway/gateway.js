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
// No trailing slash: Twilio signs the exact URL, and a stray "/" makes every request fail validation.
const PUBLIC_BASE_URL = (process.env.PUBLIC_BASE_URL || '').replace(/\/+$/, '');
const GATEWAY_NUMBER = process.env.GATEWAY_NUMBER || process.env.TWILIO_PHONE_NUMBER;
const SMS_MAX_AGE_SECONDS = parseInt(process.env.SMS_MAX_AGE_SECONDS || '600', 10);
const UNVERIFIED_MAX_PER_FROM = parseInt(process.env.UNVERIFIED_SMS_MAX_PER_FROM || '3', 10);
const UNVERIFIED_WINDOW_SECONDS = parseInt(process.env.UNVERIFIED_SMS_WINDOW_SECONDS || '600', 10);

// Fail at startup with the full list, instead of failing later on the first payment.
const missing = [
  ['TWILIO_ACCOUNT_SID', process.env.TWILIO_ACCOUNT_SID],
  ['TWILIO_AUTH_TOKEN', process.env.TWILIO_AUTH_TOKEN],
  ['GATEWAY_NUMBER (or TWILIO_PHONE_NUMBER)', GATEWAY_NUMBER],
  ['PUBLIC_BASE_URL', PUBLIC_BASE_URL],
  ['BACKEND_API_URL', BACKEND_URL],
  ['BACKEND_API_KEY', BACKEND_KEY],
]
  .filter(([, value]) => !value)
  .map(([name]) => name);

if (missing.length > 0) {
  console.error(`FATAL: missing environment variables: ${missing.join(', ')}. See .env.example.`);
  process.exit(1);
}
if (!/^\+[1-9]\d{7,14}$/.test(GATEWAY_NUMBER)) {
  console.error(`FATAL: GATEWAY_NUMBER must be in E.164 format, like +14155550123 (got "${GATEWAY_NUMBER}").`);
  process.exit(1);
}
if (!process.env.REDIS_URL) {
  console.warn('[WARN] REDIS_URL is not set; using redis://localhost:6379');
}

const twilioClient = twilio(process.env.TWILIO_ACCOUNT_SID, process.env.TWILIO_AUTH_TOKEN);

const redis = new Redis(process.env.REDIS_URL);
redis.on('error', (err) => console.error('[REDIS ERROR]', err.message));

const backendHeaders = { 'x-api-key': BACKEND_KEY };

/**
 * Atomically claims a txId for a verified notify. Prevents duplicate
 * PAY_PENDING texts; does not move money.
 */
async function claimNotify(txId) {
  const result = await redis.set(`sms:notify:${txId}`, '1', 'EX', 86400, 'NX');
  return result === 'OK';
}

async function releaseNotify(txId) {
  try {
    await redis.del(`sms:notify:${txId}`);
  } catch (err) {
    console.error('[NOTIFY RELEASE ERROR]', err.message);
  }
}

async function allowUnverifiedReply(fromPhone) {
  const key = `sms:unverified:${fromPhone}`;
  const count = await redis.incr(key);
  if (count === 1) await redis.expire(key, UNVERIFIED_WINDOW_SECONDS);
  return count <= UNVERIFIED_MAX_PER_FROM;
}

function verifyTwilioSignature(req, res, next) {
  const signature = req.headers['x-twilio-signature'];
  const url = `${PUBLIC_BASE_URL}${req.originalUrl}`;

  const valid =
    !!signature &&
    twilio.validateRequest(process.env.TWILIO_AUTH_TOKEN, signature, url, req.body);

  if (!valid) {
    console.warn(`[SMS] Rejected request with invalid/missing Twilio signature from ${req.ip}`);
    return twiml(res, 403);
  }
  next();
}

// Twilio expects TwiML (XML) back from a messaging webhook.
function twiml(res, status = 200) {
  return res.status(status).type('text/xml').send('<Response></Response>');
}

function sanitizeSmsField(value) {
  return String(value ?? '')
    .replace(/#/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 80);
}

app.post('/sms/incoming', verifyTwilioSignature, async (req, res) => {
  const from = req.body.From || '';
  const body = (req.body.Body || '').trim();

  console.log(`[SMS] From: ${from} | Body: ${body}`);

  if (!body.startsWith('PAY#')) {
    return twiml(res);
  }

  try {
    const result = await processPaymentSms(from, body);

    if (result.kind === 'verified') {
      // The receipt must only say "notified" if the receiver really was texted.
      let notified = false;
      let problem = null;

      if (!result.receiverPhone) {
        problem = 'no_phone';
      } else {
        const sentToReceiver = await sendSms(
          result.receiverPhone,
          `PAY_PENDING#${result.txId}#${result.amount}#${sanitizeSmsField(result.senderName)}`
        );
        notified = sentToReceiver.ok;
        if (!notified) problem = 'send_failed';
      }

      if (notified) {
        await sendSms(
          from,
          `RECEIPT#Offline payment of Rs.${result.amount} to ${sanitizeSmsField(result.receiverName)} was notified. Money moves when you reconnect and the app syncs.`
        );
        console.log(`[OK] Pending notify: ${result.amount} ${result.senderName} → ${result.receiverName}`);
      } else {
        // Nobody was told, so let the sender try again instead of being refused
        // as a "duplicate" for the next 24 hours.
        await releaseNotify(result.txId);
        await sendSms(
          from,
          problem === 'no_phone'
            ? `RECEIPT#Your payment of Rs.${result.amount} is saved, but ${sanitizeSmsField(result.receiverName)} has no phone number on file so they were not texted. Money still moves when you reconnect and the app syncs.`
            : 'FAILED#Could not text the receiver right now. Please try again. No money has moved.'
        );
        console.log(`[NOT NOTIFIED] ${problem} for tx ${result.txId}`);
      }
    } else if (result.kind === 'duplicate_notify') {
      await sendSms(from, 'RECEIPT#This payment was already notified. No money has moved yet.');
    } else if (result.kind === 'expired') {
      await sendSms(from, 'FAILED#Payment expired. Please retry.');
    } else if (result.kind === 'unverified') {
      let allowed = false;
      try {
        allowed = await allowUnverifiedReply(from);
      } catch (err) {
        console.error('[UNVERIFIED RATE LIMIT ERROR]', err.message);
      }
      if (allowed) {
        await sendSms(
          from,
          'UNVERIFIED#We could not verify this payment. Nobody else was notified as verified. No money was moved.'
        );
      }
      console.log(`[UNVERIFIED] ${result.reason || 'signature'} from ${from}`);
    } else {
      await sendSms(from, `FAILED#${result.error || 'Could not notify receiver.'}`);
      console.log(`[FAIL] ${result.error}`);
    }
  } catch (err) {
    console.error('[ERROR]', err.message);
    await sendSms(from, 'FAILED#Server error. Please try again.');
  }

  twiml(res);
});

async function fetchNotifyInfo(userId) {
  const res = await axios.get(`${BACKEND_URL}/users/${encodeURIComponent(userId)}/notify-info`, {
    headers: backendHeaders,
  });
  return res.data;
}

async function processPaymentSms(fromPhone, smsBody) {
  const parts = smsBody.split('#');
  if (parts.length === 6) {
    return { kind: 'unverified', reason: 'legacy_payload' };
  }
  if (parts.length !== 7) return { kind: 'unverified', reason: 'invalid_format' };

  const [, txId, senderId, receiverId, amountStr, timestampStr, receivedHmac] = parts;
  const amount = parseFloat(amountStr);
  const timestamp = parseInt(timestampStr, 10);

  if (!/^[A-Za-z0-9_-]{1,100}$/.test(txId || '')) return { kind: 'unverified', reason: 'invalid_txid' };
  if (!senderId || !receiverId) return { kind: 'unverified', reason: 'invalid_ids' };
  if (senderId === receiverId) return { kind: 'fail', error: 'Cannot pay yourself.' };
  if (isNaN(amount) || amount <= 0) return { kind: 'unverified', reason: 'invalid_amount' };
  if (isNaN(timestamp)) return { kind: 'unverified', reason: 'invalid_timestamp' };

  const now = Math.floor(Date.now() / 1000);
  if (Math.abs(now - timestamp) > SMS_MAX_AGE_SECONDS) {
    return { kind: 'expired' };
  }

  let senderSecretKey;
  try {
    const keyRes = await axios.get(`${BACKEND_URL}/users/${encodeURIComponent(senderId)}/sms-key`, {
      headers: backendHeaders,
    });
    senderSecretKey = keyRes.data.secretKey;
  } catch {
    return { kind: 'unverified', reason: 'missing_key' };
  }

  if (!senderSecretKey) {
    return { kind: 'unverified', reason: 'missing_key' };
  }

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
    return { kind: 'unverified', reason: 'bad_hmac' };
  }

  let notifyIsNew;
  try {
    notifyIsNew = await claimNotify(txId);
  } catch (err) {
    console.error('[NOTIFY STORE ERROR]', err.message);
    return { kind: 'fail', error: 'Server temporarily unavailable. Please retry.' };
  }
  if (!notifyIsNew) {
    return { kind: 'duplicate_notify' };
  }

  let senderInfo;
  let receiverInfo;
  try {
    [senderInfo, receiverInfo] = await Promise.all([
      fetchNotifyInfo(senderId),
      fetchNotifyInfo(receiverId),
    ]);
  } catch {
    await releaseNotify(txId);
    return { kind: 'fail', error: 'Could not look up users.' };
  }

  if (!receiverInfo?.success) {
    await releaseNotify(txId);
    return { kind: 'fail', error: 'Receiver not found.' };
  }

  return {
    kind: 'verified',
    txId,
    amount: amount.toFixed(2),
    senderName: senderInfo?.name ?? 'A ZeroBars user',
    receiverName: receiverInfo?.name ?? 'the receiver',
    receiverPhone: receiverInfo?.phone ?? null,
  };
}

// What the usual Twilio errors mean for this gateway.
const SMS_ERROR_HINTS = {
  21608: 'trial account: this number is not verified in the Twilio console',
  21408: 'SMS geo-permissions: enable this country in the Twilio console',
  21211: 'not a valid phone number (must be E.164, e.g. +919876543210)',
  21610: 'the recipient replied STOP to this Twilio number',
  21614: 'not a mobile number that can receive SMS',
};

/** Sends an SMS. Never throws; returns { ok, code } so callers can react. */
async function sendSms(to, message) {
  try {
    await twilioClient.messages.create({
      body: message,
      from: GATEWAY_NUMBER,
      to: to,
    });
    console.log(`[SMS SENT] To: ${to} | ${message}`);
    return { ok: true };
  } catch (err) {
    const hint = SMS_ERROR_HINTS[err.code];
    console.error(`[SMS FAIL] To: ${to} | ${err.code ?? ''} ${err.message}${hint ? ` (${hint})` : ''}`);
    return { ok: false, code: err.code };
  }
}

app.get('/health', async (_, res) => {
  let redisOk = true;
  try {
    await redis.ping();
  } catch {
    redisOk = false;
  }
  res.json({ status: redisOk ? 'ok' : 'degraded', gateway: GATEWAY_NUMBER, redis: redisOk });
});

// Only listen when run directly (`npm start`); tests import `app` instead.
if (require.main === module) {
  const PORT = process.env.PORT || 3000;
  app.listen(PORT, () => {
    console.log(`OfflinePay SMS Gateway running on port ${PORT}`);
    console.log(`Gateway number: ${GATEWAY_NUMBER}`);
    console.log(`Twilio webhook URL: POST /sms/incoming (notify only; wallets settle on app sync)`);
  });
}

module.exports = { app };
