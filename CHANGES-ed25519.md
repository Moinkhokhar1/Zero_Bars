# Per-user Ed25519 signatures for offline payments

Fixes the critical issue where every offline payment was signed with one hardcoded
secret (`'offline-payment-secret'`) that ships inside the APK, so a malicious receiver could
forge "victim -> me" payments up to the victim's offline balance.

## What changed

Server
- `src/utils/offlineSignature.js` (new): builds the signed text and verifies Ed25519 signatures.
- `src/controllers/syncController.js`: verifies each transaction against the SENDER's
  `User.public_key`. New per-transaction status `no_public_key`. The shared secret and the
  503 "secret not configured" path are gone.
- `POST /api/auth/device-key` (new, `userController.setDeviceKey`): the app registers its public key.
- `OFFLINE_TX_SECRET` removed from `config/env.js`, `.env.example` and the README.
- No database migration: `User.public_key` already exists in the schema.

App
- `lib/offline/tx_signing.dart`: builds the same signed text, signs with the device key.
- `lib/services/key_management_service.dart`: now actually used; rebuilds the key pair from the
  stored seed, serialises first-time creation, and registers the public key with the server.
- `lib/offline/transaction_engine.dart`: signs with the device key.
- `lib/offline/sync_engine.dart`: registers the key before syncing; no longer re-signs everything
  (only old shared-secret signatures are upgraded once, so queued payments survive the update).
- `lib/providers/auth_provider.dart`: registers the key after a wallet refresh; resets on logout.

Signed text (must match on both sides):

    ZB-OFFLINE-v2|txId|sender|receiver|amount (2 decimals)|timestamp ms|nonce

A known-answer vector in `server/test/offlineSignature.test.js` and `zerobars/test/tx_signing_test.dart`
keeps the two implementations in lockstep.

## Rollout order

1. Deploy the server. Remove `OFFLINE_TX_SECRET` from the environment. The old value is public
   (it is in every APK and in git history), so treat it as burned.
2. Release the app. Old app versions never register a key, so their queued payments return
   `no_public_key` and stay queued; they settle after the user updates (if still within 48 hours).

## Known limits (not part of this change)

- One public key per user: if the same account is used on two phones, the last one to register
  wins and the other phone's queued payments are rejected. Multi-device needs a device-keys table.
- Rejected payments (`no_public_key`, `invalid_signature`, `insufficient_offline_balance`, ...)
  still stay in the app's queue forever. That is a separate fix (queue cleanup).
- Nonces are still 32-bit and globally unique (separate fix).
