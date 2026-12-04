const test = require("node:test");
const assert = require("node:assert/strict");
const { fake, reset, addUser } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

test.beforeEach(() => { reset(); delete process.env.NODE_ENV; });
test.afterEach(() => { delete process.env.NODE_ENV; });

const PHONE = "+919876543210";

test("OTP: with NODE_ENV unset and no Twilio, the code is NOT returned and no OTP is issued (503)", async () => {
  addUser("u1", { phone: PHONE });
  await withServer(async (call) => {
    const r = await call("POST", "/api/auth/send-otp", { body: { phone: PHONE } });
    assert.equal(r.status, 503);
    assert.equal(r.json.devOtp, undefined);
    assert.equal(fake._db.otps.length, 0);
  });
});

test("OTP: NODE_ENV=production also refuses to echo a code", async () => {
  process.env.NODE_ENV = "production";
  addUser("u1", { phone: PHONE });
  await withServer(async (call) => {
    const r = await call("POST", "/api/auth/send-otp", { body: { phone: PHONE } });
    assert.equal(r.status, 503);
    assert.equal(r.json.devOtp, undefined);
  });
});

test("OTP: explicit NODE_ENV=development returns devOtp; stored value is hashed; login works once", async () => {
  process.env.NODE_ENV = "development";
  addUser("u1", { phone: PHONE });
  await withServer(async (call) => {
    const sent = await call("POST", "/api/auth/send-otp", { body: { phone: "9876543210" } });
    assert.equal(sent.status, 200);
    assert.match(sent.json.devOtp, /^\d{6}$/);
    assert.notEqual(fake._db.otps[0].code, sent.json.devOtp, "OTP must not be stored in plaintext");
    assert.match(fake._db.otps[0].code, /^[0-9a-f]{64}$/);

    const ok = await call("POST", "/api/auth/verify-otp", { body: { phone: PHONE, otp: sent.json.devOtp } });
    assert.equal(ok.status, 200);
    assert.ok(ok.json.token);
    assert.equal(ok.json.user.password, undefined);
    assert.equal(ok.json.user.sms_secret_key, undefined);

    const replay = await call("POST", "/api/auth/verify-otp", { body: { phone: PHONE, otp: sent.json.devOtp } });
    assert.equal(replay.status, 400, "an OTP must be single-use");
  });
});

test("OTP: wrong codes are capped at 5 attempts, after which even the right code fails", async () => {
  process.env.NODE_ENV = "development";
  addUser("u1", { phone: PHONE });
  await withServer(async (call) => {
    const { json } = await call("POST", "/api/auth/send-otp", { body: { phone: PHONE } });
    const wrong = json.devOtp === "000000" ? "111111" : "000000";
    for (let i = 0; i < 5; i++) {
      assert.equal((await call("POST", "/api/auth/verify-otp", { body: { phone: PHONE, otp: wrong } })).json.message, "Invalid OTP");
    }
    const after = await call("POST", "/api/auth/verify-otp", { body: { phone: PHONE, otp: json.devOtp } });
    assert.equal(after.status, 400);
    assert.match(after.json.message, /Too many attempts/);
  });
});

test("OTP: 20 parallel guesses cannot exceed the attempt budget", async () => {
  process.env.NODE_ENV = "development";
  addUser("u1", { phone: PHONE });
  const svc = require("../src/services/otpService");
  const sent = await svc.sendOtp(PHONE);
  const wrong = sent.devOtp === "123456" ? "654321" : "123456";
  const results = await Promise.all(Array.from({ length: 20 }, () => svc.verifyOtp(PHONE, wrong)));
  const evaluated = results.filter((r) => r.message === "Invalid OTP").length;
  assert.ok(evaluated <= 5, `only 5 guesses may be evaluated, got ${evaluated}`);
});

test("OTP: parallel verification with the correct code logs in at most once", async () => {
  process.env.NODE_ENV = "development";
  addUser("u1", { phone: PHONE });
  const svc = require("../src/services/otpService");
  const sent = await svc.sendOtp(PHONE);
  const results = await Promise.all(Array.from({ length: 5 }, () => svc.verifyOtp(PHONE, sent.devOtp)));
  assert.equal(results.filter((r) => r.ok).length, 1);
});

test("OTP: resend cooldown, invalid formats and rate limit on sends", async () => {
  process.env.NODE_ENV = "development";
  addUser("u1", { phone: PHONE });
  await withServer(async (call) => {
    assert.equal((await call("POST", "/api/auth/send-otp", { body: { phone: PHONE } })).status, 200);
    assert.equal((await call("POST", "/api/auth/send-otp", { body: { phone: PHONE } })).status, 429);
    assert.equal((await call("POST", "/api/auth/send-otp", { body: { phone: { $ne: 1 } } })).status, 400);
    assert.equal((await call("POST", "/api/auth/verify-otp", { body: { phone: PHONE, otp: "12ab56" } })).status, 400);
    assert.equal((await call("POST", "/api/auth/verify-otp", { body: { phone: PHONE, otp: { $gt: "" } } })).status, 400);
  });
});

test("OTP: per-phone hourly send cap (SMS cost / pumping protection)", async () => {
  process.env.NODE_ENV = "development";
  addUser("u1", { phone: PHONE });
  await withServer(async (call) => {
    let last;
    for (let i = 0; i < 7; i++) {
      fake._db.otps = []; // bypass the 60s cooldown to isolate the limiter
      last = await call("POST", "/api/auth/send-otp", { body: { phone: PHONE } });
    }
    assert.equal(last.status, 429);
  });
});
