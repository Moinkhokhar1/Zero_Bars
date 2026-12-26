# Making the SMS gateway testable on a free Twilio trial

Why: a trial account adds "Sent from your Twilio trial account - " to every message it sends, and the receiver's app
only recognised texts that START with `PAY_PENDING#`, so every payment notification would have been silently ignored.

App
- `sms_notify_parser.dart` (new): finds `PAY_PENDING#...` anywhere in the text and validates it (non-empty txId,
  numeric amount). The sender number is still checked, so a text from anyone else is ignored.
- Bug fixed: with no gateway number configured the sender check was `from.contains('')`, which is always true, so ANY
  text containing the marker would have been announced. An unset gateway now matches nobody.
- `sms_config.dart`: the gateway number is no longer hardcoded (it was a personal-looking +91 number in source). Set it
  with `--dart-define=GATEWAY_NUMBER=+1...`. If unset, the app skips the notification SMS and the payment still
  queues and settles on sync.

Gateway
- `gateway.js` exports `app` and only listens when run directly, so it can be tested.
- `test/gateway.test.js` (12 tests, `npm test`): signature checks, HMAC, replay, expiry, injection via user names,
  rate limiting. Run against fakes, so no Twilio account or Redis is needed.
- `scripts/simulate-incoming.js`: sends a correctly signed incoming SMS, to test without texting a US number from an
  Indian SIM.
- `.env.example` and `README.md` (step-by-step Twilio trial setup).

Not verified: that Twilio trial messages are delivered to Indian numbers (DLT). README step 4 tells you to check first.
