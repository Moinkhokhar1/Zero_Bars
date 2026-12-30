# Review of the Twilio workflow (offline payment -> SMS to Twilio -> gateway -> SMS to receiver)

Found and fixed
1. App (AndroidManifest.xml): the plugin's `IncomingSmsReceiver` was not registered. The another_telephony README
   requires it, and without it the receiver's app never sees any incoming SMS, so the receiver was never told.
   (Needs a device test; I could not run Android here.)
2. Gateway: if Twilio could not text the receiver (the usual case on a trial: unverified number, error 21608) the
   gateway still told the sender "was notified", and kept the 24h duplicate lock, so a retry was refused as "already
   notified". It now tells the sender the truth and releases the lock so the same payment can be retried.
3. Gateway: a receiver with no phone number on file got the same false "was notified" receipt. Now the sender is told
   the receiver was not texted (the payment still settles on sync).
4. Gateway: replies are now TwiML (`text/xml`), as Twilio expects, instead of `text/html`.
5. Gateway: startup validation. It now names every missing variable, requires an E.164 `GATEWAY_NUMBER`, and strips a
   trailing "/" from `PUBLIC_BASE_URL` (which would make every request fail signature validation).
6. Gateway: failed Twilio sends now log the error code with its meaning (21608, 21408, 21211, 21610, 21614).
7. App: ignoring a notification because of the sender number now prints why, to help debug operator sender rewriting.
8. README: troubleshooting table.

Checked and fine
- HMAC: the app (`SmsCryptoUtil`) and the gateway build the same string, `txId:senderId:receiverId:amount:timestamp`,
  use HMAC-SHA256, hex, first 32 characters, timestamp in seconds. Amount is sent as text so both sides agree.
- Server: `/users/:id/sms-key` and `/notify-info` require the gateway key (constant-time compare) and are rate limited;
  phone numbers are stored as E.164, which Twilio needs.
- Multipart: the payload is about 164 characters with UUID ids, so the app sends it as a multipart SMS.

Not fixed / unverifiable here
- Whether operators rewrite the sender of Twilio's international SMS to India (the app only trusts the gateway number).
- The app does not resend the SMS if the first attempt or the gateway notification fails.
- The first offline payment before the SMS key has ever synced online will be "unverified".
- `twilio-trial.patch` in the repo root is a leftover and can be deleted.
