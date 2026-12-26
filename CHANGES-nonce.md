# Nonce collisions no longer drop payments

Before: the app's nonce had only 32 random bits and `Transaction.nonce` was globally unique, so two
unrelated users' payments could collide (likely once tens of thousands of payments exist). The server
reported that as `duplicate`, and the app treats `duplicate` as final: it deleted the payment and unlocked
the funds, so the receiver was never paid.

Now
- App: `generateOfflineNonce()` gives a random 63-bit positive integer. The sync upload sends it as a decimal
  string (a JSON number above 2^53 would lose digits in JavaScript and break the signature).
- Database: uniqueness is per sender, `@@unique([sender_id, nonce])`, instead of global. Migration
  `20261221000000_nonce_unique_per_sender` drops `Transaction_nonce_key` and adds
  `Transaction_sender_id_nonce_key`. No data change is needed: global uniqueness already implies per-sender.
- Server: `toNonce` accepts only plain digits or a safe integer, within 0..2^63-1. Hex strings, whitespace,
  negatives, fractions, and numbers JavaScript cannot represent exactly are `invalid_transaction`.

Deploy: run `npx prisma migrate deploy`, then deploy the server, then release the app. Old app versions keep
working: they send small numeric nonces, which are still accepted.
