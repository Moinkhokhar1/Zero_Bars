const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('crypto');
const Module = require('module');
const express = require('express');
const path = require('path');
const os = require('os');
const { spawnSync } = require('child_process');
const realTwilio = require('twilio');

const AUTH_TOKEN = 'test-auth-token';
const PUBLIC = 'https://gateway.example.com';
const GATEWAY_NUMBER = '+15005550006';
const API_KEY = 'test-backend-key';

// ---- fakes: no Redis server, no Twilio network -----------------------------
const sent = [];
const failFor = new Map(); // recipient -> Twilio error code to simulate
const redisData = new Map();

class FakeRedis {
  on() {}
  async set(key, value, _ex, _ttl, nx) {
    if (nx === 'NX' && redisData.has(key)) return null;
    redisData.set(key, value);
    return 'OK';
  }
  async del(key) { redisData.delete(key); }
  async incr(key) {
    const n = (Number(redisData.get(key)) || 0) + 1;
    redisData.set(key, String(n));
    return n;
  }
  async expire() {}
  async ping() { return 'PONG'; }
}

const originalLoad = Module._load;
Module._load = function (request, ...rest) {
  if (request === 'ioredis') return FakeRedis;
  if (request === 'twilio') {
    // Real signature validation, fake message sending.
    const factory = () => ({
      messages: {
        create: async (message) => {
          if (failFor.has(message.to)) {
            const err = new Error('simulated Twilio failure');
            err.code = failFor.get(message.to);
            throw err;
          }
          sent.push(message);
          return { sid: 'SM_TEST' };
        },
      },
    });
    factory.validateRequest = realTwilio.validateRequest;
    return factory;
  }
  return originalLoad.call(this, request, ...rest);
};

// ---- fake ZeroBars backend -------------------------------------------------
const users = {};
const resetUsers = () => {
  users.alice = { name: 'Alice', phone: '+919000000001', key: 'alice-secret' };
  users.bob = { name: 'Bob', phone: '+919000000002', key: 'bob-secret' };
};

let backendServer;
let gatewayServer;
let gatewayPort;

test.before(async () => {
  const backend = express();
  backend.use((req, res, next) =>
    req.headers['x-api-key'] === API_KEY ? next() : res.status(401).json({ success: false }));
  backend.get('/users/:id/sms-key', (req, res) => {
    const u = users[req.params.id];
    return u ? res.json({ secretKey: u.key }) : res.status(404).json({ success: false });
  });
  backend.get('/users/:id/notify-info', (req, res) => {
    const u = users[req.params.id];
    return u ? res.json({ success: true, name: u.name, phone: u.phone }) : res.status(404).json({ success: false });
  });
  backendServer = await new Promise((resolve) => { const s = backend.listen(0, () => resolve(s)); });

  Object.assign(process.env, {
    TWILIO_ACCOUNT_SID: 'AC' + '0'.repeat(32),
    TWILIO_AUTH_TOKEN: AUTH_TOKEN,
    PUBLIC_BASE_URL: PUBLIC,
    GATEWAY_NUMBER,
    BACKEND_API_URL: `http://127.0.0.1:${backendServer.address().port}`,
    BACKEND_API_KEY: API_KEY,
  });

  const { app } = require('../gateway');
  gatewayServer = await new Promise((resolve) => { const s = app.listen(0, () => resolve(s)); });
  gatewayPort = gatewayServer.address().port;
});

test.after(() => {
  backendServer?.close();
  gatewayServer?.close();
  Module._load = originalLoad;
  setImmediate(() => process.exit(0)); // the gateway leaves no handles to close
});

test.beforeEach(() => {
  sent.length = 0;
  failFor.clear();
  redisData.clear();
  resetUsers();
});

// ---- helpers ---------------------------------------------------------------
function payload({ txId = 'tx-1', sender = 'alice', receiver = 'bob', amount = '10.00', ts = Math.floor(Date.now() / 1000), key = 'alice-secret', hmac } = {}) {
  const raw = `${txId}:${sender}:${receiver}:${amount}:${ts}`;
  const mac = hmac ?? crypto.createHmac('sha256', key).update(raw).digest('hex').substring(0, 32);
  return `PAY#${txId}#${sender}#${receiver}#${amount}#${ts}#${mac}`;
}

async function postSms(params, signature = 'valid') {
  const headers = { 'content-type': 'application/x-www-form-urlencoded' };
  if (signature === 'valid') {
    headers['x-twilio-signature'] = realTwilio.getExpectedTwilioSignature(AUTH_TOKEN, `${PUBLIC}/sms/incoming`, params);
  } else if (signature === 'bad') {
    headers['x-twilio-signature'] = 'AAAAAAAAAAAAAAAAAAAAAAAAAAA=';
  }
  return fetch(`http://127.0.0.1:${gatewayPort}/sms/incoming`, {
    method: 'POST', headers, body: new URLSearchParams(params),
  });
}

const textsTo = (to) => sent.filter((m) => m.to === to).map((m) => m.body);

// ---- tests -----------------------------------------------------------------
test('rejects a request with a missing or wrong Twilio signature, sends nothing', async () => {
  const params = { From: '+919000000001', Body: payload() };
  assert.equal((await postSms(params, 'none')).status, 403);
  assert.equal((await postSms(params, 'bad')).status, 403);
  assert.equal(sent.length, 0);
});

test('a signature made for a different body is rejected', async () => {
  const signed = { From: '+919000000001', Body: payload() };
  const headers = {
    'content-type': 'application/x-www-form-urlencoded',
    'x-twilio-signature': realTwilio.getExpectedTwilioSignature(AUTH_TOKEN, `${PUBLIC}/sms/incoming`, signed),
  };
  const res = await fetch(`http://127.0.0.1:${gatewayPort}/sms/incoming`, {
    method: 'POST', headers,
    body: new URLSearchParams({ From: '+919000000001', Body: payload({ amount: '9999.00' }) }),
  });
  assert.equal(res.status, 403);
  assert.equal(sent.length, 0);
});

test('texts that do not start with PAY# are ignored', async () => {
  const res = await postSms({ From: '+919000000001', Body: 'hello' });
  assert.equal(res.status, 200);
  assert.equal(sent.length, 0);
});

test('a valid payment notifies the receiver and sends the sender a receipt', async () => {
  const res = await postSms({ From: '+919000000001', Body: payload() });
  assert.equal(res.status, 200);

  assert.deepEqual(textsTo('+919000000002'), ['PAY_PENDING#tx-1#10.00#Alice']);
  const receipt = textsTo('+919000000001');
  assert.equal(receipt.length, 1);
  assert.match(receipt[0], /^RECEIPT#Offline payment of Rs\.10\.00 to Bob was notified\./);
  assert.ok(sent.every((m) => m.from === GATEWAY_NUMBER));
});

test('the same payment cannot notify the receiver twice', async () => {
  const params = { From: '+919000000001', Body: payload() };
  await postSms(params);
  sent.length = 0;
  await postSms(params);

  assert.deepEqual(textsTo('+919000000002'), []);
  assert.match(textsTo('+919000000001')[0], /already notified/);
});

test('a wrong HMAC is "unverified": only the sender hears, the receiver is never told', async () => {
  await postSms({ From: '+919000000001', Body: payload({ hmac: 'f'.repeat(32) }) });
  assert.deepEqual(textsTo('+919000000002'), []);
  assert.match(textsTo('+919000000001')[0], /^UNVERIFIED#/);
});

test('an HMAC made with someone else\'s key is rejected', async () => {
  await postSms({ From: '+919000000009', Body: payload({ key: 'bob-secret' }) });
  assert.deepEqual(textsTo('+919000000002'), []);
});

test('an old message is rejected as expired', async () => {
  const old = Math.floor(Date.now() / 1000) - 3600;
  await postSms({ From: '+919000000001', Body: payload({ ts: old }) });
  assert.deepEqual(textsTo('+919000000002'), []);
  assert.equal(textsTo('+919000000001')[0], 'FAILED#Payment expired. Please retry.');
});

test('malformed payloads, paying yourself, and an unknown receiver notify nobody', async () => {
  await postSms({ From: '+919000000001', Body: 'PAY#only#three#parts' });
  await postSms({ From: '+919000000001', Body: payload({ sender: 'alice', receiver: 'alice', txId: 'self-1' }) });
  await postSms({ From: '+919000000001', Body: payload({ receiver: 'nobody', txId: 'ghost-1' }) });
  assert.deepEqual(textsTo('+919000000002'), []);
});

test('a "#" or newline in a user name cannot inject extra fields into the notification', async () => {
  users.alice.name = 'Al#ice\nX#99.00';
  await postSms({ From: '+919000000001', Body: payload() });
  const notification = textsTo('+919000000002')[0];
  assert.equal(notification.split('#').length, 4);
  assert.ok(!notification.includes('\n'));
});

test('unverified replies are rate-limited per phone', async () => {
  for (let i = 0; i < 6; i++) {
    await postSms({ From: '+919000000001', Body: payload({ txId: `bad-${i}`, hmac: '0'.repeat(32) }) });
  }
  assert.equal(textsTo('+919000000001').length, 3); // default limit of 3 per window
});

test('if Twilio cannot text the receiver (trial: unverified number), the sender is told it FAILED and can retry', async () => {
  failFor.set('+919000000002', 21608); // Twilio error: unverified number on a trial account
  const params = { From: '+919000000001', Body: payload() };

  await postSms(params);
  assert.deepEqual(textsTo('+919000000002'), []);
  const reply = textsTo('+919000000001');
  assert.equal(reply.length, 1);
  assert.match(reply[0], /^FAILED#/);
  assert.ok(!/notified/.test(reply[0]), 'must not claim the receiver was notified');

  // Verify the number in Twilio, then the SAME payment must go through (not "already notified").
  failFor.clear();
  sent.length = 0;
  await postSms(params);
  assert.deepEqual(textsTo('+919000000002'), ['PAY_PENDING#tx-1#10.00#Alice']);
  assert.match(textsTo('+919000000001')[0], /^RECEIPT#Offline payment of Rs\.10\.00 to Bob was notified/);
});

test('a receiver with no phone on file is not texted, and the sender is told so honestly', async () => {
  users.bob.phone = null;
  await postSms({ From: '+919000000001', Body: payload() });

  assert.equal(sent.filter((m) => m.body.startsWith('PAY_PENDING')).length, 0);
  const reply = textsTo('+919000000001');
  assert.equal(reply.length, 1);
  assert.match(reply[0], /no phone number on file/);
  assert.ok(!/was notified/.test(reply[0]));
});

test('webhook answers are TwiML (text/xml), including the 403', async () => {
  const ok = await postSms({ From: '+919000000001', Body: 'hello' });
  const rejected = await postSms({ From: '+919000000001', Body: 'hello' }, 'bad');
  assert.match(ok.headers.get('content-type'), /xml/);
  assert.match(rejected.headers.get('content-type'), /xml/);
  assert.equal(await ok.text(), '<Response></Response>');
});

test('the gateway refuses to start with missing or malformed configuration', () => {
  const run = (env) =>
    spawnSync(process.execPath, [path.join(__dirname, '..', 'gateway.js')], {
      env: { PATH: process.env.PATH, ...env },
      cwd: os.tmpdir(), // so a developer's real .env is not picked up
      encoding: 'utf8',
      timeout: 15000,
    });

  const empty = run({});
  assert.equal(empty.status, 1);
  for (const name of ['TWILIO_ACCOUNT_SID', 'TWILIO_AUTH_TOKEN', 'GATEWAY_NUMBER', 'PUBLIC_BASE_URL', 'BACKEND_API_URL', 'BACKEND_API_KEY']) {
    assert.ok(empty.stderr.includes(name), `names ${name}`);
  }

  const badNumber = run({
    TWILIO_ACCOUNT_SID: 'AC' + '0'.repeat(32), TWILIO_AUTH_TOKEN: 'x', GATEWAY_NUMBER: '4155550123',
    PUBLIC_BASE_URL: PUBLIC, BACKEND_API_URL: 'http://localhost:1', BACKEND_API_KEY: 'k',
  });
  assert.equal(badNumber.status, 1);
  assert.match(badNumber.stderr, /E\.164/);
});

test('health endpoint reports ok', async () => {
  const res = await fetch(`http://127.0.0.1:${gatewayPort}/health`);
  assert.equal((await res.json()).status, 'ok');
});
