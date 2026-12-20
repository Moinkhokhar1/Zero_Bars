/** Installs the fake Prisma client in place of src/config/db and sets a test env. */
const path = require("path");
const { createFake } = require("./fakePrisma");

process.env.JWT_SECRET = "test-jwt-secret-that-is-long-enough-1234567890";
process.env.BACKEND_API_KEY = "test-gateway-key";
delete process.env.NODE_ENV;
delete process.env.TWILIO_ACCOUNT_SID;
delete process.env.TWILIO_AUTH_TOKEN;
delete process.env.TWILIO_PHONE_NUMBER;

const dbPath = require.resolve(path.join(__dirname, "../../src/config/db"));
const fake = createFake();
require.cache[dbPath] = { id: dbPath, filename: dbPath, loaded: true, exports: fake };

const jwt = require("jsonwebtoken");
const { D } = require("./fakePrisma");
const { keyPairFor } = require("./signing");

function reset() {
  for (const key of Object.keys(fake._db)) fake._db[key] = [];
  // clear in-memory rate limiter state between tests
  const rl = require("../../src/middleware/rateLimit");
  for (const l of [rl.apiLimiter, rl.authIpLimiter, rl.loginLimiter, rl.otpSendPhoneLimiter, rl.otpSendIpLimiter, rl.moneyLimiter]) l.reset();
}

function addUser(id, { phone, balance = 0, offline = 0, locked = 0, email = `${id}@example.com`, password = "x" } = {}) {
  fake._db.users.push({ id, name: `User ${id}`, email, password, phone: phone ?? null, sms_secret_key: "secret-key-for-" + id, public_key: keyPairFor(id).publicKeyBase64, created_at: new Date() });
  fake._db.wallets.push({ id: `w-${id}`, user_id: id, balance: D(balance), locked_balance: D(locked), offline_balance: D(offline), offline_release_requested_at: null, updated_at: new Date() });
}

const tokenFor = (id) => jwt.sign({ id }, process.env.JWT_SECRET, { algorithm: "HS256", expiresIn: "1h" });
const walletOf = (id) => fake._db.wallets.find((w) => w.user_id === id);

module.exports = { fake, reset, addUser, tokenFor, walletOf };
