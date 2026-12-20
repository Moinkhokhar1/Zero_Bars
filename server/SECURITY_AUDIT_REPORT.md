# Security Audit & Hardening Report — NextPay Backend

> **Update: R1 / C1 (shared-secret signatures) is fixed.** Offline payments are now signed with a per-user
> Ed25519 key on the device and verified against the sender's registered public key (`User.public_key`,
> `POST /api/auth/device-key`). `OFFLINE_TX_SECRET` no longer exists, so the notes below that tell you to set
> it (summary item 5, the pre-deploy checklist, the sync row of the behaviour-changes table) are obsolete, and
> the forgery test is now a normal passing test. Everything else in this report is unchanged.

**Scope:** full backend source (`src/`, `prisma/`, `package.json`, config files) of `server.zip`
**Stack (unchanged):** Node.js, Express 5, Prisma 6, PostgreSQL, bcrypt, JWT, Twilio
**Prisma schema and migrations:** untouched (verified byte-identical to the upload)

> No secret values appear in this report. Where a secret is discussed, it is identified by file and variable name only.

---

## 0. Read this first

| # | What you need to know |
|---|---|
| 1 | **One CRITICAL issue is only partially fixed.** Offline sync signs transactions with a single shared secret that ships inside the mobile client. I closed the "any logged-in user can spend anyone's offline balance" hole, but **a malicious *receiver* can still forge a transfer from any sender to themselves.** This cannot be fixed server-side alone; it needs per-user asymmetric signatures and a client change (see R1). A `todo` test documents it. |
| 2 | **Not verified against a real database.** The sandbox has no PostgreSQL, no network, and the bundled Prisma engine is macOS-only. All logic is tested against an in-memory fake of Prisma. Real-DB concurrency/isolation, the unchanged raw SQL in `sms-transfer`, and Twilio delivery are **unverified** (see §10). |
| 3 | **`npm audit` could not be run** (no network). Dependency CVEs are unchecked. Run it before deploying. |
| 4 | **Rotate secrets.** The uploaded archive contained `.env` (database URL, JWT secret), a second commented-out connection string for a remote managed Postgres, and `backup.sql` with real rows (2 users incl. password hashes, 8 transactions, 3 withdrawals). Treat them as exposed if the archive was shared. |
| 5 | **Deployment will fail until you set `OFFLINE_TX_SECRET`** (production) and OTP echo now needs `NODE_ENV=development` (see §11). |

---

## 1. Vulnerabilities discovered

Status key: ✅ fixed & tested · ⚠️ partially fixed · 📋 not fixed (needs your decision/client change/infra)

### CRITICAL

| ID | Finding | Impact | Status |
|----|---------|--------|--------|
| C1 | **Offline sync trusted the request body.** `sender` came from the payload, not the authenticated user; signature was `SHA-256(payload + hardcoded shared secret)` with the secret in source and in the client. | Any logged-in user could craft a validly signed transaction and move money out of *any* user's offline balance into their own wallet. | ⚠️ Outsider vector fixed (submitter must be sender or receiver). **Malicious-receiver forgery remains** → R1. |
| C2 | **OTP echoed in the API response** whenever Twilio was unconfigured and `NODE_ENV != "production"`. The supplied `.env` has neither Twilio vars nor `NODE_ENV`. | `POST /send-otp` then read `devOtp` → log in as any user whose phone number is known. Full account takeover. | ✅ |
| C3 | **Secrets written to logs.** `registerUser` logged `req.body` (plaintext passwords). The sync handler logged the signing payload, the signing secret concatenated into the raw string, and valid signatures. | Anyone with log access obtains user passwords and can forge offline transactions. | ✅ |

### HIGH

| ID | Finding | Impact | Status |
|----|---------|--------|--------|
| H1 | **Withdrawal race / float math.** Balance was read, checked in JS using floating-point on Decimal values, then decremented unconditionally outside any guard. | Concurrent withdrawals could overdraw the wallet (negative balance). | ✅ logic verified; ⚠️ real-DB concurrency unverified |
| H2 | **Sync double-spend race.** Offline balance checked with a separate read, then decremented in a batch `$transaction`; a transaction row was created last. | Parallel syncs could spend the same offline balance twice. | ✅ logic verified; ⚠️ real-DB concurrency unverified |
| H3 | **Password hash and `sms_secret_key` returned** by register, login, profile and OTP login (`res.json(user)`). | Credential material leaves the server on every login; ends up in client logs/caches/crash reports. | ✅ |
| H4 | **No rate limiting anywhere.** | Unlimited password guessing, OTP guessing, SMS-cost abuse ("SMS pumping"), message spam. | ✅ (per-process, see R5) |
| H5 | **OTP weaknesses:** `Math.random()` generation, plaintext storage, attempt counter raceable (parallel guesses could exceed 5). | Predictable/leaked codes; brute force beyond the cap. | ✅ |
| H6 | **Exposed secrets in the deliverable** (`.env`, remote DB string, `backup.sql` with real rows). | Credential and personal-data exposure. | 📋 rotate (R2) |

### MEDIUM

| ID | Finding | Status |
|----|---------|--------|
| M1 | Prisma operator injection: `email` taken from JSON without a type check, so `{"email":{"contains":""}}` reached `findFirst` (user probing, 500s). Same pattern in phone/receiver/amount fields. | ✅ |
| M2 | JWT: algorithm not pinned; `JWT_SECRET` in the supplied `.env` is 23 chars; 7-day tokens, no revocation, deleted users keep valid tokens until expiry. | ⚠️ algorithm pinned + startup warning; rotation/revocation → R3 |
| M3 | Login timing oracle (unknown email returned without running bcrypt). | ✅ |
| M4 | Amount handling: hex/exponent strings (`"0x10"`), values beyond `Decimal(12,2)` (DB error → 500), non-string `note` crash. | ✅ |
| M5 | Nonce = `ms*1000 + random(1000)` collides under load (unique constraint → 500 on legitimate transfers). | ✅ |
| M6 | Unbounded result sets: transaction history, message thread, sync batch size. | ✅ |
| M7 | No security headers; `X-Powered-By` exposed; responses with balances cacheable. | ✅ |
| M8 | No centralized error handler: malformed JSON / unexpected errors produced default Express output; several handlers logged whole error objects (Prisma errors can embed query values). | ✅ |
| M9 | **Phone ownership is never verified** (register and `register-phone` accept any number). An attacker can register a victim's number first; the victim's later OTP login would land in the attacker's account. | 📋 R4 |
| M10 | **SMS-gateway `sms-transfer` has no idempotency key.** A replayed gateway request transfers twice. (Endpoint is API-key protected, timing-safe, and fails closed when the key is unset.) | 📋 R6 |
| M11 | CORS `origin: "*"`. Impact is limited (bearer tokens, no cookies), so the default is kept for compatibility, but it is now configurable. | ⚠️ `CORS_ORIGINS` |
| M12 | Bank account numbers stored in plaintext. | 📋 R7 |

### LOW / INFORMATIONAL

| ID | Finding | Status |
|----|---------|--------|
| L1 | Bad input caused 500s: `by-phone` null dereference (`normalizeIndianPhone` returns null then `.startsWith`), `new Date(after)` invalid, non-string `phone`, non-array `transactions`. | ✅ → 400 |
| L2 | `routes/bank.js` created a second `PrismaClient` (second connection pool). | ✅ |
| L3 | Registration check-then-create race (unique violation → 500). | ✅ |
| L4 | Two different phone normalizers plus an inline one; inconsistent storage format broke OTP login for numbers saved without `+91`. | ✅ unified |
| L5 | bcrypt cost 10; no password policy. | ✅ cost 12, 8–72 chars |
| L6 | `.gitignore` had a wrong firebase path, no `.DS_Store`; `.DS_Store` files and an empty misspelled `src/middlewere/` dir in the archive. | ✅ |
| I1 | Account enumeration remains in `send-otp` ("No account found") and `register` ("already exists"). Kept to preserve the API contract; now rate-limited. Login is generic. | 📋 |
| I2 | `SyncLog` model is never referenced. Kept (schema changes are out of scope). | info |
| I3 | `locked_balance` is never increased anywhere (always 0), but is read by withdraw/sms-transfer and released by sync. Preserved. | info |
| I4 | Withdrawals are debited and stay `pending`; the payout call is a TODO and there is no refund/failure path. | info |
| I5 | Response shapes are inconsistent across modules (`{message}`, `{detail}`, `{success,message}`, `{error}`). **Preserved deliberately** to avoid breaking the client. | info |

---

## 2. Vulnerabilities fixed — how, and how it was verified

| ID | Fix | Verification |
|----|-----|--------------|
| C1 (partial) | `syncController`: submitter must equal `sender` or `receiver` (checked *before* duplicate lookup so outsiders learn nothing); sender≠receiver; strict id/amount/nonce parsing; timing-safe signature comparison; secret read from `OFFLINE_TX_SECRET` (503 if unset). Signature algorithm unchanged (proven byte-identical to the CryptoJS original). | Outsider-forgery test; mutation test (removing the check fails it). Receiver-forgery test is `todo` and **fails by design**. |
| C2 | OTP echo only when `NODE_ENV === "development"` *and* Twilio is unset. Otherwise 503 when SMS isn't configured. OTP no longer logged outside development. | Tests for unset / production / development; mutation test reproduces the original behavior and is caught. |
| C3 | Removed all body/secret/signature logging. New `utils/logger.js` logs structured JSON, never bodies, and omits DB-client error messages in production. | Tests capture console output and assert no password, secret or 64-hex signature appears. |
| H1 | Withdraw runs in one interactive transaction; Decimal math; debit is conditional (`balance >= amount + locked`). Original error messages and ordering preserved. | 8 parallel withdrawals ⇒ exactly 1 succeeds (fake DB). |
| H2 | Sync settlement is one transaction: insert row (unique `id`/`nonce` reject replays) → conditional `offline_balance >= amount` debit → credit receiver (rolls back if missing). Failures roll back everything. | Replay, same-nonce, in-batch duplicate, concurrent double-spend, missing-receiver-wallet tests. |
| H3 | `sanitizeUser()` strips `password` and `sms_secret_key` from every auth response. | Register/login/profile/verify-otp tests; mutation caught. |
| H4 | In-memory rate limiter (no new dependency): global 300/min/IP; login & verify 10/15 min per IP+identifier, 60/15 min per IP; OTP sends 5/hour/phone and 20/hour/IP; money endpoints 30/min/user; messages 30/min/user; gateway 120/min. | 429 + `Retry-After` tests for login, OTP sends and global limit. |
| H5 | `crypto.randomInt`; OTP stored as HMAC-SHA256; attempt claimed atomically *before* comparing; single-use enforced by `deleteMany` count; timing-safe compare. | Parallel-guess and parallel-correct-code tests. |
| M1/M4 | Type/format validation on all inputs; one shared `parseAmount` (numbers or plain decimal strings only, ≤ `9,999,999,999.99`, rounded to 2 dp as before). | Injection/hex/huge/negative/object cases across register, login, transfer, sync, sms-transfer, OTP. |
| M2 | `algorithms: ["HS256"]` on sign and verify; `Bearer` scheme required; startup warning for secrets < 32 chars. | Tests for wrong secret, expired, `alg:none`, missing id, wrong scheme. |
| M3 | Dummy bcrypt compare when the email is unknown. | Identical responses test (timing not benchmarked). |
| M5 | `generateNonce()` strictly increasing per process, plus one retry on unique-collision. | 20 parallel transfers → 20 unique nonces. |
| M6 | History capped (default 500, `?limit` ≤ 1000); messages = latest 500; sync ≤ 200 per call; JSON body ≤ 200 kB. | Covered by request-validation tests. |
| M7/M8 | Security headers, `x-powered-by` off, `Cache-Control: no-store` on `/api`, JSON 404, centralized error handler (400 for bad JSON, 413 for large bodies, generic 500). | HTTP tests + real boot test. |

---

## 3. Security improvements implemented (beyond fixes)

- Startup validation (`config/env.js`): fails fast on missing `DATABASE_URL`/`JWT_SECRET` (and `OFFLINE_TX_SECRET` in production); warns on weak/missing optional settings.
- `/health` (liveness) and `/health/ready` (DB check, no detail leakage).
- Graceful shutdown on SIGTERM/SIGINT (drains connections, disconnects Prisma, 10 s hard stop); `uncaughtException` exits, `unhandledRejection` is logged.
- `trust proxy` handling (default 1 hop in production) so rate limits key on the real client IP behind a proxy.
- `app.js` exports the app and only listens when run directly, so tests can import it; `npm start` / `npm run dev` unchanged in behavior.
- Registration normalizes and validates phone numbers; unique-race handled.
- Per-user isolation re-verified for wallet, transactions, messages, bank account and withdrawals (all keyed on the token's user id; no body-supplied user ids).

---

## 4. Unused files and code removed

| Item | Verification before removal |
|------|-----------------------------|
| `src/middlewere/` (empty, misspelled directory) | Directory empty; no references in code or `package.json`. |
| `firebase-admin` dependency | `grep` shows no `require`/import anywhere in `src`; only `.gitignore` mentioned a service-account file. |
| `uuid` dependency | No references (Prisma generates ids). |
| `crypto-js` dependency | Replaced by Node `crypto`; outputs proven identical (ASCII, Unicode, undefined fields). |
| Debug `console.log`s (33 `console.*` calls) | Replaced by the structured logger or removed. |
| Commented-out debug lines in `authMiddleware`/`syncController` | Removed. |
| Duplicate `normalizeIndianPhone` and inline phone logic | Consolidated into `utils/phoneUtils.js`. |
| Duplicate `PrismaClient` in `routes/bank.js` | Uses shared `config/db.js`. |
| Unused `prisma`/`Prisma` imports in routes | Removed. |

Not deleted (intentionally): `SyncLog` model, `locked_balance`, the `backup.sql` file in your copy (data you may need — see R2), all routes and features. No endpoint was removed.

---

## 5. Dependencies removed or updated

- **Removed:** `firebase-admin`, `uuid`, `crypto-js` (also removed from `package-lock.json`).
- **Added:** none (rate limiter, headers, validation and tests use only Node built-ins).
- **Updated:** none. **Not checked:** CVEs — `npm audit` requires network. Run `npm audit` and review `twilio`, `express`, `jsonwebtoken`, `bcrypt`, `@prisma/client`.
- `prisma` CLI stays in `dependencies` because `postinstall` runs `prisma generate`.

## 6. Performance improvements

- Sync: one `IN` query for duplicate detection instead of one query per transaction; no per-transaction pre-reads of wallets.
- Transfer: receiver lookup selects only `name` (previously loaded the whole user row, including the password hash, into memory).
- Single shared Prisma connection pool (was two).
- Bounded history/message/sync responses; global JSON size limit.
- Trade-off: bcrypt cost 12 makes register/login ~4× slower per hash than cost 10 (still well under a second); existing hashes keep verifying.
- Not done (needs a migration, see §11): indexes on `Transaction(sender_id)`, `(receiver_id)`, `created_at`.

---

## 7. API endpoints reviewed (27)

| Endpoint | Auth | Limits / notes |
|----------|------|----------------|
| `GET /` | public | unchanged |
| `GET /health`, `GET /health/ready` | public | **new** |
| `POST /api/auth/register` | public | IP limit; validated; no secrets returned |
| `POST /api/auth/login` | public | IP + IP/email limits; timing-equalized |
| `POST /api/auth/send-otp` | public | 5/h/phone, 20/h/IP, 60 s cooldown |
| `POST /api/auth/verify-otp` | public | attempt cap, single-use |
| `GET /api/auth/profile` | JWT | 404 if user deleted |
| `GET /api/auth/users/by-phone/:phone` | JWT | 400 on invalid; returns id/name/phone only (lets any user look up any phone — needed for payments; rate-limited) |
| `GET /api/auth/users/by-id/:id` | JWT | id/name/phone only |
| `GET /api/wallet` | JWT | own wallet |
| `GET /api/wallet/transactions` | JWT | own only; capped |
| `GET /api/wallet/transactions/latest-incoming` | JWT | validated `after` |
| `POST /api/wallet/transfer` | JWT | atomic conditional debit; 30/min/user |
| `POST /api/wallet/offline-wallet/recharge` | JWT | atomic; 30/min/user |
| `POST /api/sync/transactions` | JWT | see C1; ≤200 items; 503 if secret unset |
| `GET/POST/DELETE /api/bank-account` | JWT | validated; per-user |
| `POST /api/withdraw` | JWT | atomic; 30/min/user |
| `GET /api/withdrawals` | JWT | own, last 20 |
| `GET /api/users/:id/sms-key` | API key | timing-safe key check; fails closed |
| `POST /api/wallet/sms-transfer` | API key | atomic raw-SQL debit (unchanged); no idempotency (M10) |
| `POST /api/users/sync-sms-key` | JWT | own key only; length-capped |
| `POST /api/users/register-phone` | JWT | normalized/validated; phone not verified (M9) |
| `GET /api/messages/:contactId` | JWT | only the caller's thread; latest 500 |
| `POST /api/messages` | JWT | 30/min/user |

---

## 8. Files modified and purpose

| File | Change |
|------|--------|
| `src/app.js` | Hardened entry: headers, CORS config, body limit, health, error handlers, graceful shutdown, exports app |
| `src/config/env.js` *(new)* | Startup env validation |
| `src/utils/logger.js` *(new)* | Safe structured logging |
| `src/utils/money.js` *(new)* | `parseAmount`, `generateNonce` |
| `src/utils/serializers.js` *(new)* | `sanitizeUser` |
| `src/utils/httpError.js` *(new)* | Typed HTTP errors |
| `src/utils/phoneUtils.js` | Strict, unified E.164 normalization |
| `src/middleware/authMiddleware.js` | Pinned algorithm, strict `Bearer`, id check |
| `src/middleware/rateLimit.js` *(new)* | Rate limiters |
| `src/middleware/securityHeaders.js` *(new)* | Security headers |
| `src/middleware/errorHandler.js` *(new)* | 404 + central error handler |
| `src/controllers/authController.js` | Validation, no secret leakage, timing fix, safe logging |
| `src/controllers/userController.js` *(new)* | Lookup handlers moved out of the route file |
| `src/controllers/walletController.js` | Validation, nonce, caps, safe logging |
| `src/controllers/syncController.js` | Rewritten settlement (C1/C3/H2) |
| `src/controllers/messageController.js` | Validation, bounded thread |
| `src/routes/*.js` | Limiters wired in; `bank.js` withdraw rewritten; `sms_routes.js` validation/logging |
| `src/services/otpService.js` | CSPRNG, hashed OTPs, atomic attempts, dev-echo gate |
| `package.json` / `package-lock.json` | Removed 3 deps; added `test` script; `dev` sets `NODE_ENV=development` |
| `.gitignore`, `.env.example`, `README.md` | Corrected / new |
| `test/` *(new)* | 58 tests + in-memory Prisma fake |

---

## 9. Remaining security risks

| ID | Risk | Severity | Recommended action |
|----|------|----------|--------------------|
| **R1** | **Shared-secret offline signatures.** A malicious receiver (or anyone who extracts the secret from the app) can forge `sender → me` transfers up to each victim's offline balance. | **CRITICAL** | Client generates a per-user keypair (Ed25519/ECDSA); uploads the public key to the existing `User.public_key` column; signs each offline transaction; server verifies against the *sender's* public key. Remove the shared secret. Until then, keep offline recharge limits low. |
| R2 | Exposed secrets/data in the archive; possible git history exposure. | HIGH | Rotate `JWT_SECRET` (invalidates sessions), the local DB password and the remote DB credentials. Check `git log` for `.env`/`backup.sql`; purge history if present. Never zip `.env` or dumps. |
| R3 | No token revocation/refresh; deleted users' tokens work up to 7 days; `JWT_SECRET` is short. | MEDIUM | 32+ char secret, shorter access tokens + refresh, optional per-request user existence check. |
| R4 | Phone numbers are unverified at registration / `register-phone`. | MEDIUM | Require OTP verification before storing a phone. |
| R5 | Rate limits are per process. | MEDIUM | Behind multiple instances use a shared store (Redis) or edge limits. |
| R6 | `sms-transfer` replay. | MEDIUM | Add a gateway message id with a unique constraint (needs a schema change + gateway change). |
| R7 | Bank details plaintext at rest. | MEDIUM | Column-level encryption or KMS; mask in API responses. |
| R8 | Enumeration via `send-otp`/`register` messages and `by-phone`. | LOW | Return uniform responses (client change). |
| R9 | Transfers have no client idempotency key (double-tap = two transfers). | LOW | Accept an `Idempotency-Key` header backed by a unique table. |
| R10 | No DB-level `CHECK (balance >= 0)`; no indexes on transaction lookups. | LOW | See §11 SQL. |
| R11 | Withdrawals never processed or refunded. | INFO | Implement payout + failure refund. |

---

## 10. Tests executed and results

**Command:** `npm test` (Node built-in runner, no new packages) — **58 tests: 57 pass, 0 fail, 1 `todo`** (R1, expected to fail until fixed).

| Area | Examples |
|------|----------|
| Auth/JWT | secrets never returned; injection payloads → 400; duplicate handling; `alg:none`/expired/wrong-secret/missing-id tokens → 401; brute-force → 429 |
| OTP | no echo unless `development`; hashed at rest; single-use; 5-attempt cap incl. 20 parallel guesses; cooldown; hourly cap |
| Offline sync | valid settle; outsider forbidden; tampered/forged signatures; txId and nonce replay; in-batch duplicates; concurrent double-spend; rollback on failure; fails closed without secret; no secrets in logs |
| Wallet/IDOR | exact decimals; bad amounts/notes; concurrent overdraw; unique nonces; users cannot read others' transactions/messages; every protected route → 401 unauthenticated |
| Withdraw/bank/SMS | error ordering preserved; concurrent withdrawals; format validation; API-key enforcement; input validation |
| HTTP/ops | headers; 404/400/413; no stack/DB details in 500s; readiness; env validation |

**Mutation checks:** I re-introduced four original vulnerabilities (no participant check, OTP echo outside production, password hash in login response, unvalidated amounts). Each was caught by the suite; code was then restored and the baseline re-confirmed.

**Real boot (clean environment):** `/health` 200; `/health/ready` 503 with DB unreachable; unauthenticated 401; malformed JSON 400; unknown route 404; security headers present; SIGTERM → exit code 0; production start without `OFFLINE_TX_SECRET` → refuses to start.

**Static checks:** `node --check` on all files; scripted scan found no unused imports, no stray `console.log`, no hardcoded secret, no `Math.random`.

**NOT verified (be explicit about this):**
- Anything requiring PostgreSQL: true transaction isolation/row-lock behavior (the conditional-update guards rely on PostgreSQL re-evaluating the `WHERE` after a concurrent commit), the unchanged raw SQL in `sms-transfer`, migrations. The fake serializes transactions, so it validates logic, not isolation.
- Twilio delivery, load/performance, and compatibility with your actual mobile app.
- Linting/formatting (no ESLint/Prettier configured or installed) and `npm audit` (no network).

---

## 11. Production deployment recommendations

**Must do before deploying**
1. Set `OFFLINE_TX_SECRET` to the **same value your mobile client signs with** (the value currently hardcoded in the old `syncController.js`), or sync will return 503/fail to start. Plan R1.
2. Set `NODE_ENV=production`, Twilio variables, `BACKEND_API_KEY` (if the SMS gateway is used), `CORS_ORIGINS`, `TRUST_PROXY` (hops in front of the app).
3. Rotate secrets (R2). Use a 32+ char `JWT_SECRET` (`openssl rand -hex 48`); existing sessions will be invalidated.
4. For local dev, `npm run dev` sets `NODE_ENV=development`; if you run `npm start` locally and want OTPs echoed, set it yourself.
5. Run `npm ci && npm audit`, then run the app against a staging Postgres and replay your client's real flows (register, login, OTP, transfer, recharge, offline sync, withdraw).
6. Add a concurrency integration test against real Postgres (parallel transfers/withdrawals/syncs).

**Optional DB hardening (not applied — schema changes are out of scope).** First check for existing violations, e.g. negative balances from the old withdraw race:
```sql
SELECT id, user_id, balance, offline_balance, locked_balance FROM "Wallet"
WHERE balance < 0 OR offline_balance < 0 OR locked_balance < 0;
-- if empty:
ALTER TABLE "Wallet" ADD CONSTRAINT wallet_non_negative
  CHECK (balance >= 0 AND offline_balance >= 0 AND locked_balance >= 0);
CREATE INDEX "Transaction_sender_created_idx"   ON "Transaction" (sender_id, created_at DESC);
CREATE INDEX "Transaction_receiver_created_idx" ON "Transaction" (receiver_id, created_at DESC);
```

**Operations:** terminate TLS at the proxy; ship JSON logs to central logging and alert on 5xx / 429 spikes / `invalid_signature` spikes; encrypted, access-controlled DB backups (never in the repo); monitor `/health/ready`.

---

## 12. Behavior changes that could affect your app (risk disclosure)

| Change | Possible impact | If it breaks |
|--------|-----------------|--------------|
| Auth responses no longer include `password` / `sms_secret_key` | A client reading `sms_secret_key` from login/profile would stop getting it (the client generates and syncs the key, so this is unlikely). | Re-add only to the dedicated authenticated endpoint, never to shared responses. |
| Register: password 8–72 chars, valid email, phone validated and stored as `+91…` | Clients permitting shorter passwords get 400. | Lower the minimum in `authController.js`. |
| OTP: dev echo only in `NODE_ENV=development`; 503 if SMS unconfigured; OTPs issued before deploy become invalid | Dev flows without `NODE_ENV` stop echoing; users mid-login must request a new code. | Set `NODE_ENV=development` locally. |
| Sync: `forbidden` status, `OFFLINE_TX_SECRET` required, ≤ 200 tx/request, `txId`/`sender`/`receiver` must match `[A-Za-z0-9_-]{1,100}` | **If your client's transaction ids contain other characters (`:`, `.`), they will be rejected as `invalid_transaction`.** | Widen `ID_PATTERN` in `syncController.js`. |
| Bank account number must be 9–18 alphanumeric characters (no inner spaces/dashes) | Clients that send formatted numbers get 400. | Strip separators client-side or relax `ACCOUNT_NUMBER_PATTERN`. |
| History capped at 500 (`?limit` ≤ 1000); messages = latest 500 | Very large histories truncated. | Raise constants or add cursor pagination. |
| Rate limits / `trust proxy` default in production | Heavy legitimate use may be throttled; set `TRUST_PROXY=` (empty) only if the app is exposed directly with no proxy. | Tune `middleware/rateLimit.js` and `TRUST_PROXY`. |
