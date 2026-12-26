# SMS gateway (Twilio)

Receives the "PAY#..." text an offline sender's phone sends, checks its HMAC, and texts the receiver
"PAY_PENDING#..." plus a receipt to the sender. It never moves money: wallets settle when the app syncs.

This guide is for **testing with a free Twilio trial account**. A trial is fine for a demo, not for real users.

## What a trial can and cannot do (from Twilio's docs)
- Free for 30 days, with 100 free SMS units, and no credit card to sign up.
- It can only text **verified** numbers (up to 5; the number you signed up with is verified automatically).
- Every message Twilio sends starts with "Sent from your Twilio trial account -". The app is built to cope with that.
- Unknown to me: whether Twilio trial messages reach Indian numbers, since India requires DLT registration for
  business SMS. Check this first (step 4) before spending time on anything else.

## Setup
1. Create a trial account at twilio.com.
2. In the Console, get your trial phone number (Phone Numbers). This is your `GATEWAY_NUMBER`.
3. Verify every phone you will test with (Phone Numbers -> Verified Caller IDs -> Add): the receiver's phone
   and the sender's phone, so the gateway's replies can reach them.
4. Check Twilio can text your phone at all: use "Try SMS" in the Console to message your own verified number.
   If it never arrives, the gateway cannot work on this trial; use `npm test` and the simulator below to test the logic.
5. Start Redis (it only stops duplicate notifications). Locally: `docker run -p 6379:6379 redis`, or a free hosted
   Redis. Then set `REDIS_URL`.
6. Give the gateway a public HTTPS address. For local testing, run a tunnel (ngrok or cloudflared) to port 3000 and
   use its https URL as `PUBLIC_BASE_URL` (no trailing slash).
7. `cp .env.example .env` and fill it in. `BACKEND_API_KEY` must equal `BACKEND_API_KEY` in `server/.env`, and
   `BACKEND_API_URL` must end in `/api`.
8. In the Console open your number -> Messaging -> "A message comes in": Webhook, HTTP POST,
   `https://<your PUBLIC_BASE_URL>/sms/incoming`.
9. `npm install`, then `npm start`. Open `/health`: it should say `"status":"ok"`.
10. Build the app with your number: `flutter run --dart-define=GATEWAY_NUMBER=+1XXXXXXXXXX`
    (the app no longer has a number built in; without this it skips the notification text).
    The sender's SIM texts that number, which may count as an international SMS on your plan.

## Test without sending a real text
`node scripts/simulate-incoming.js --from +91SENDERPHONE --sender <senderId> --receiver <receiverId> --amount 10 --secret <sender's sms_secret_key>`
sends the gateway a correctly signed incoming message, exactly as Twilio would. The gateway will then really
text the receiver and sender through Twilio (using trial units).

## Automated tests
`npm test` runs the gateway against fakes for Twilio, Redis and the backend: signature checking, HMAC checking,
duplicates, expiry, rate limiting, and name sanitising. No Twilio account is needed.
