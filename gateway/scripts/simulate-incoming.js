#!/usr/bin/env node
/**
 * Sends the gateway a correctly signed "incoming SMS", exactly as Twilio would,
 * so you can test the gateway without texting a US number from an Indian SIM.
 *
 *   node scripts/simulate-incoming.js \
 *     --from +919000000001 --sender <senderUserId> --receiver <receiverUserId> \
 *     --amount 10 --secret <sender's sms_secret_key>
 *
 * Optional: --url http://localhost:3000   --tx my-tx-id
 *
 * Reads TWILIO_AUTH_TOKEN and PUBLIC_BASE_URL from gateway/.env. NOTE: the gateway
 * then really sends the receiver notification and the sender receipt through
 * Twilio, which uses trial units and needs both numbers verified in your trial.
 */
require('dotenv').config();
const crypto = require('crypto');
const twilio = require('twilio');

const args = {};
for (let i = 2; i < process.argv.length; i += 2) {
  args[process.argv[i].replace(/^--/, '')] = process.argv[i + 1];
}

for (const required of ['from', 'sender', 'receiver', 'amount', 'secret']) {
  if (!args[required]) {
    console.error(`Missing --${required}. See the usage at the top of this file.`);
    process.exit(1);
  }
}
const token = process.env.TWILIO_AUTH_TOKEN;
const publicBase = process.env.PUBLIC_BASE_URL;
if (!token || !publicBase) {
  console.error('Set TWILIO_AUTH_TOKEN and PUBLIC_BASE_URL in gateway/.env first.');
  process.exit(1);
}

const txId = args.tx || `sim-${Date.now()}`;
const amount = Number(args.amount).toFixed(2);
const timestamp = Math.floor(Date.now() / 1000);
const raw = `${txId}:${args.sender}:${args.receiver}:${amount}:${timestamp}`;
const hmac = crypto.createHmac('sha256', args.secret).update(raw).digest('hex').substring(0, 32);
const body = `PAY#${txId}#${args.sender}#${args.receiver}#${amount}#${timestamp}#${hmac}`;

const params = { From: args.from, Body: body };
// Twilio signs the PUBLIC url; we deliver to wherever the gateway actually listens.
const signature = twilio.getExpectedTwilioSignature(token, `${publicBase}/sms/incoming`, params);
const target = `${args.url || `http://localhost:${process.env.PORT || 3000}`}/sms/incoming`;

fetch(target, {
  method: 'POST',
  headers: { 'content-type': 'application/x-www-form-urlencoded', 'x-twilio-signature': signature },
  body: new URLSearchParams(params),
}).then(async (res) => {
  console.log(`tx ${txId}: gateway answered ${res.status}`);
  console.log('Check the gateway log and the phones for the notification texts.');
  if (res.status === 403) console.log('403 = signature rejected: PUBLIC_BASE_URL or TWILIO_AUTH_TOKEN differs from the running gateway.');
}).catch((err) => {
  console.error(`Could not reach ${target}: ${err.message}`);
  process.exit(1);
});
