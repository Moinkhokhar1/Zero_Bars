const test = require("node:test");
const assert = require("node:assert/strict");
const { fake, reset, addUser, tokenFor } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

test.beforeEach(reset);

test("security headers present, x-powered-by removed, API responses not cacheable", async () => {
  await withServer(async (call) => {
    const r = await call("GET", "/api/wallet");
    assert.equal(r.headers.get("x-powered-by"), null);
    assert.equal(r.headers.get("x-content-type-options"), "nosniff");
    assert.equal(r.headers.get("x-frame-options"), "DENY");
    assert.equal(r.headers.get("referrer-policy"), "no-referrer");
    assert.match(r.headers.get("content-security-policy"), /default-src 'none'/);
    assert.equal(r.headers.get("cache-control"), "no-store");
  });
});

test("root, liveness and readiness endpoints", async () => {
  await withServer(async (call) => {
    assert.equal((await call("GET", "/")).text, "Offline Payment Backend Running");
    assert.deepEqual((await call("GET", "/health")).json, { status: "ok" });
    assert.deepEqual((await call("GET", "/health/ready")).json, { status: "ready" });

    const original = fake.$queryRaw;
    fake.$queryRaw = async () => { throw new Error("connection refused postgres://user:pw@host/db"); };
    const down = await call("GET", "/health/ready");
    fake.$queryRaw = original;
    assert.equal(down.status, 503);
    assert.ok(!down.text.includes("postgres://"), "DB details must not leak");
  });
});

test("unknown routes -> JSON 404; malformed JSON -> 400; oversized body -> 413", async () => {
  await withServer(async (call) => {
    const nf = await call("GET", "/api/definitely-not-a-route");
    assert.equal(nf.status, 404);
    assert.deepEqual(nf.json, { message: "Not found" });

    const bad = await call("POST", "/api/auth/login", { raw: "{not json" });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.message, "Invalid JSON body");
    assert.ok(!/SyntaxError|at /.test(bad.text), "no stack traces");

    const big = await call("POST", "/api/auth/login", { raw: JSON.stringify({ email: "a".repeat(300_000) }) });
    assert.equal(big.status, 413);
  });
});

test("unexpected errors return a generic 500 with no internals, and are logged without the secret data", async () => {
  addUser("alice", { balance: 10 });
  const orig = fake.wallet.findUnique;
  fake.wallet.findUnique = async () => { throw new Error("secret-internal-detail postgres://u:p@h/db"); };
  const lines = [];
  const origErr = console.error;
  console.error = (...a) => lines.push(a.join(" "));
  try {
    await withServer(async (call) => {
      const r = await call("GET", "/api/wallet", { token: tokenFor("alice") });
      assert.equal(r.status, 500);
      assert.deepEqual(r.json, { message: "Server Error" });
      assert.ok(!r.text.includes("secret-internal-detail"));
    });
  } finally {
    fake.wallet.findUnique = orig;
    console.error = origErr;
  }
  assert.ok(lines.length > 0, "error must be logged");
});

test("production error logs omit database-client error messages (which can embed query values)", async () => {
  process.env.NODE_ENV = "production";
  const logger = require("../src/utils/logger");
  const lines = [];
  const origErr = console.error;
  console.error = (...a) => lines.push(a.join(" "));
  try {
    const err = new Error("Invalid `prisma.user.findFirst()` where email: 'victim@example.com'");
    err.name = "PrismaClientValidationError";
    logger.error("x", err);
  } finally {
    console.error = origErr;
    delete process.env.NODE_ENV;
  }
  assert.ok(!lines.join("").includes("victim@example.com"));
});

test("global API rate limit returns 429", async () => {
  await withServer(async (call) => {
    let last;
    for (let i = 0; i < 305; i++) last = await call("GET", "/api/nope");
    assert.equal(last.status, 429);
    assert.equal(last.headers.get("ratelimit-remaining"), "0");
  });
});

test("CORS: allowed methods/headers advertised; preflight answered", async () => {
  await withServer(async (call) => {
    const r = await call("OPTIONS", "/api/wallet", { headers: { Origin: "https://x.example", "Access-Control-Request-Method": "GET", "Access-Control-Request-Headers": "authorization" } });
    assert.ok(r.status === 204 || r.status === 200);
    assert.match(r.headers.get("access-control-allow-headers"), /Authorization/i);
  });
});

test("startup validation: missing required env fails fast; weak/absent optional values warn", () => {
  const { validateEnv } = require("../src/config/env");
  const saved = { ...process.env };
  const warns = [];
  const log = { warn: (m) => warns.push(m) };
  try {
    delete process.env.JWT_SECRET;
    assert.throws(() => validateEnv(log), /JWT_SECRET/);
    process.env.JWT_SECRET = "short";
    process.env.DATABASE_URL = "postgresql://x";
    validateEnv(log);
    assert.ok(warns.some((w) => /JWT_SECRET/.test(w)));
    // No shared signing secret exists any more, so production needs none.
    process.env.NODE_ENV = "production";
    assert.doesNotThrow(() => validateEnv(log));
    assert.ok(!warns.some((w) => /OFFLINE_TX_SECRET/.test(w)));
  } finally {
    for (const k of Object.keys(process.env)) if (!(k in saved)) delete process.env[k];
    Object.assign(process.env, saved);
  }
});
