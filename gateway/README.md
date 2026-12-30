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

## When something does not work
Read the gateway log first. Each failed Twilio send prints the error code and what it means.

| You see | Meaning and fix |
|---|---|
| `[SMS FAIL] ... 21608` | Trial account: that phone is not verified. Console -> Verified Caller IDs. |
| `[SMS FAIL] ... 21408` | Twilio is not allowed to text that country. Enable India in Messaging -> Settings -> Geo permissions. |
| `[SMS FAIL] ... 21211` | The phone number stored for the user is not valid E.164. |
| `[UNVERIFIED] missing_key` | The sender's app never uploaded its SMS key. Open the app once while online (it syncs the key). |
| `[UNVERIFIED] bad_hmac` | The key on the phone and on the server differ (reinstall or a second account). Open the app online to re-sync. |
| `Payment expired` reply | The phone's clock is more than 10 minutes off, or the text was delayed. |
| 403 from `/sms/incoming` in the log | `PUBLIC_BASE_URL` or `TWILIO_AUTH_TOKEN` does not match what Twilio is using. |
| The receiver's phone gets the text in the SMS app but the ZeroBars app says nothing | The app ignored it. Run `flutter run` and look for "Ignored a PAY_PENDING text from ...". Compare that sender with `GATEWAY_NUMBER` (operators can replace the sender of international SMS). Also check the app has SMS permission and the foreground service notification is showing. |
| The sender gets a `FAILED#` text | The receiver could not be texted (see the Twilio error above). Nothing is lost: the payment still settles when the app syncs. The app does not yet resend the SMS automatically. |
