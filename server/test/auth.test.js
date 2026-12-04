const test = require("node:test");
const assert = require("node:assert/strict");
const jwt = require("jsonwebtoken");
const { fake, reset, addUser, tokenFor } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

test.beforeEach(reset);

const validBody = { name: "Asha", email: "asha@example.com", password: "correct-horse-1", phone: "9876543210" };

test("register: success never returns password hash or sms key, normalises phone", async () => {
  await withServer(async (call) => {
    const r = await call("POST", "/api/auth/register", { body: validBody });
    assert.equal(r.status, 201);
    assert.ok(r.json.token);
    assert.equal(r.json.user.password, undefined);
    assert.equal(r.json.user.sms_secret_key, undefined);
    assert.equal(r.json.user.phone, "+919876543210");
    assert.ok(r.json.user.wallet);
    assert.ok(!r.text.includes("$2b$"), "bcrypt hash must not appear in response");
    assert.match(fake._db.users[0].password, /^\$2[aby]\$12\$/);
  });
});

test("register: never writes the request body (passwords) to the logs", async () => {
  const lines = [];
  const orig = [console.log, console.error];
  console.log = (...a) => lines.push(a.join(" "));
  console.error = (...a) => lines.push(a.join(" "));
  try {
    await withServer((call) => call("POST", "/api/auth/register", { body: { ...validBody, password: "SuperSecretPw123" } }));
  } finally {
    [console.log, console.error] = orig;
  }
  assert.ok(!lines.join("\n").includes("SuperSecretPw123"));
});

test("register: rejects malformed / malicious input with 400 (no 500)", async () => {
  await withServer(async (call) => {
    const bad = [
      { ...validBody, email: { contains: "" } },          // operator-object injection
      { ...validBody, email: "not-an-email" },
      { ...validBody, password: "short" },
      { ...validBody, password: "x".repeat(100) },
      { ...validBody, name: "" },
      { ...validBody, name: ["a"] },
      { ...validBody, phone: "12" },
      {},
    ];
    for (const body of bad) {
      const r = await call("POST", "/api/auth/register", { body });
      assert.equal(r.status, 400, JSON.stringify(body));
    }
    assert.equal(fake._db.users.length, 0);
  });
});

test("register: duplicate email or phone gets the same 400 message", async () => {
  await withServer(async (call) => {
    await call("POST", "/api/auth/register", { body: validBody });
    const dupEmail = await call("POST", "/api/auth/register", { body: { ...validBody, phone: "9123456780" } });
    const dupPhone = await call("POST", "/api/auth/register", { body: { ...validBody, email: "other@example.com" } });
    assert.equal(dupEmail.status, 400);
    assert.equal(dupPhone.status, 400);
    assert.equal(dupEmail.json.message, dupPhone.json.message);
  });
});

test("login: success, no secrets in response; wrong password and unknown email are indistinguishable", async () => {
  await withServer(async (call) => {
    await call("POST", "/api/auth/register", { body: validBody });
    const ok = await call("POST", "/api/auth/login", { body: { email: validBody.email, password: validBody.password } });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.user.password, undefined);
    assert.equal(ok.json.user.sms_secret_key, undefined);

    const wrong = await call("POST", "/api/auth/login", { body: { email: validBody.email, password: "nope-nope-nope" } });
    const unknown = await call("POST", "/api/auth/login", { body: { email: "ghost@example.com", password: "nope-nope-nope" } });
    assert.equal(wrong.status, 400);
    assert.equal(unknown.status, 400);
    assert.deepEqual(wrong.json, unknown.json);
  });
});

test("login: non-string credentials are rejected cleanly", async () => {
  await withServer(async (call) => {
    for (const body of [{ email: { contains: "a" }, password: "x" }, { email: "a@b.co", password: { $ne: 1 } }, {}]) {
      const r = await call("POST", "/api/auth/login", { body });
      assert.equal(r.status, 400);
    }
  });
});

test("login: brute force is throttled with 429 + Retry-After", async () => {
  await withServer(async (call) => {
    let last;
    for (let i = 0; i < 12; i++) {
      last = await call("POST", "/api/auth/login", { body: { email: "victim@example.com", password: "guess-" + i } });
    }
    assert.equal(last.status, 429);
    assert.ok(last.headers.get("retry-after"));
  });
});

test("auth middleware: missing, malformed, wrong-secret, expired, alg=none and wrong-scheme tokens are all 401", async () => {
  addUser("u1");
  await withServer(async (call) => {
    const forged = jwt.sign({ id: "u1" }, "some-other-secret", { algorithm: "HS256" });
    const expired = jwt.sign({ id: "u1" }, process.env.JWT_SECRET, { algorithm: "HS256", expiresIn: -10 });
    const none = Buffer.from('{"alg":"none","typ":"JWT"}').toString("base64url") + "." + Buffer.from('{"id":"u1"}').toString("base64url") + ".";
    const noId = jwt.sign({ foo: 1 }, process.env.JWT_SECRET, { algorithm: "HS256" });

    assert.equal((await call("GET", "/api/auth/profile")).status, 401);
    for (const token of [forged, expired, none, noId, "garbage"]) {
      assert.equal((await call("GET", "/api/auth/profile", { token })).status, 401, token.slice(0, 20));
    }
    const basic = await call("GET", "/api/auth/profile", { headers: { Authorization: `Basic ${tokenFor("u1")}` } });
    assert.equal(basic.status, 401);

    const ok = await call("GET", "/api/auth/profile", { token: tokenFor("u1") });
    assert.equal(ok.status, 200);
    assert.equal(ok.json.password, undefined);
    assert.equal(ok.json.sms_secret_key, undefined);
  });
});

test("profile: token for a deleted user yields 404, not null/500", async () => {
  await withServer(async (call) => {
    const r = await call("GET", "/api/auth/profile", { token: tokenFor("ghost") });
    assert.equal(r.status, 404);
  });
});

test("user lookup: invalid phone is 400 (previously crashed with 500); valid lookups only expose id/name/phone", async () => {
  addUser("u1");
  addUser("u2", { phone: "+919876543210" });
  await withServer(async (call) => {
    const token = tokenFor("u1");
    assert.equal((await call("GET", "/api/auth/users/by-phone/abc", { token })).status, 400);
    assert.equal((await call("GET", "/api/auth/users/by-phone/9000000000", { token })).status, 404);
    const hit = await call("GET", "/api/auth/users/by-phone/98765-43210", { token });
    assert.equal(hit.status, 200);
    assert.deepEqual(Object.keys(hit.json).sort(), ["id", "name", "phone"]);
    const byId = await call("GET", "/api/auth/users/by-id/u2", { token });
    assert.deepEqual(Object.keys(byId.json).sort(), ["id", "name", "phone"]);
    assert.equal((await call("GET", "/api/auth/users/by-phone/9876543210")).status, 401);
  });
});
