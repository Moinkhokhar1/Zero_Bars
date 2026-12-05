const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const { fake, reset, addUser, tokenFor, walletOf } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

test.beforeEach(() => {
  reset();
  process.env.OFFLINE_TX_SECRET = "test-offline-secret";
});

// Mirrors the mobile client's signing exactly.
function signed(fields, secret = process.env.OFFLINE_TX_SECRET) {
  const tx = { txId: "tx-1", sender: "alice", receiver: "bob", amount: 40, timestamp: new Date(Date.now() - 60_000).toISOString(), nonce: 1001, status: "pending", ...fields };
  const payload = { txId: tx.txId, sender: tx.sender, receiver: tx.receiver, amount: tx.amount, timestamp: tx.timestamp, nonce: tx.nonce, status: tx.status, synced: false };
  tx.signature = crypto.createHash("sha256").update(JSON.stringify(payload) + secret).digest("hex");
  return tx;
}

const seed = () => { addUser("alice", { balance: 100, offline: 50 }); addUser("bob", { balance: 10 }); addUser("mallory", { balance: 0 }); };
const sync = (call, user, transactions) => call("POST", "/api/sync/transactions", { token: tokenFor(user), body: { transactions } });

let CryptoJS = null;
try { CryptoJS = require("crypto-js"); } catch { /* removed dependency; only used to prove equivalence */ }

test("signature algorithm is byte-identical to the original CryptoJS implementation", { skip: !CryptoJS && "crypto-js no longer installed" }, () => {
  const payload = '{"txId":"a1","sender":"u1","receiver":"u2","amount":100.5,"timestamp":"2026-12-01T10:00:00.000Z","nonce":123456789,"status":"pending","synced":false}';
  assert.equal(
    crypto.createHash("sha256").update(payload + "k", "utf8").digest("hex"),
    CryptoJS.SHA256(payload + "k").toString()
  );
});

test("valid transaction settles: offline balance down, receiver credited, record stored", async () => {
  seed();
  await withServer(async (call) => {
    const r = await sync(call, "bob", [signed({})]);   // receiver syncs it
    assert.equal(r.status, 200);
    assert.deepEqual(r.json.results, [{ txId: "tx-1", status: "synced" }]);
    assert.equal(walletOf("alice").offline_balance.toString(), "10");
    assert.equal(walletOf("alice").balance.toString(), "100");
    assert.equal(walletOf("bob").balance.toString(), "50");
    assert.equal(fake._db.transactions.length, 1);
    assert.equal(fake._db.transactions[0].is_offline, true);
  });
});

test("the sender may sync too", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await sync(call, "alice", [signed({})])).json.results[0].status, "synced");
  });
});

test("FORGERY (outsider): a third party who knows the secret cannot settle a transfer between two other users", async () => {
  seed();
  await withServer(async (call) => {
    // mallory is neither sender nor receiver of this perfectly-signed alice -> bob transfer
    const r = await sync(call, "mallory", [signed({ txId: "outsider", sender: "alice", receiver: "bob", amount: 50 })]);
    assert.equal(r.json.results[0].status, "forbidden");
    assert.equal(walletOf("alice").offline_balance.toString(), "50");
    assert.equal(fake._db.transactions.length, 0);
    // and outsiders learn nothing about which ids exist
    await sync(call, "bob", [signed({ txId: "known", nonce: 77, amount: 5 })]);
    const probe = await sync(call, "mallory", [signed({ txId: "known", nonce: 77, amount: 5 })]);
    assert.equal(probe.json.results[0].status, "forbidden");
  });
});

// KNOWN, UNFIXED: the signature is SHA-256(payload + one shared secret) and that
// secret ships inside the mobile client. A malicious *receiver* can therefore
// sign "alice -> me" themselves and sync it. Closing this needs per-user
// asymmetric signatures (User.public_key already exists) and a client change.
test("FORGERY (malicious receiver) must be rejected", { todo: "needs per-user asymmetric signatures + client change" }, async () => {
  seed();
  await withServer(async (call) => {
    const r = await sync(call, "mallory", [signed({ txId: "steal", sender: "alice", receiver: "mallory", amount: 50 })]);
    assert.notEqual(r.json.results[0].status, "synced");
  });
});

test("tampered amount / bad signature / wrong secret are rejected", async () => {
  seed();
  await withServer(async (call) => {
    const tampered = { ...signed({}), amount: 50 };
    const wrongSecret = signed({ txId: "tx-2", nonce: 2 }, "not-the-secret");
    const missing = { ...signed({ txId: "tx-3", nonce: 3 }), signature: undefined };
    const r = await sync(call, "bob", [tampered, wrongSecret, missing]);
    assert.deepEqual(r.json.results.map((x) => x.status), ["invalid_signature", "invalid_signature", "invalid_signature"]);
    assert.equal(walletOf("bob").balance.toString(), "10");
  });
});

test("REPLAY: same txId twice, and same nonce under a new txId, only settle once", async () => {
  seed();
  await withServer(async (call) => {
    const first = signed({});
    assert.equal((await sync(call, "bob", [first])).json.results[0].status, "synced");
    assert.equal((await sync(call, "bob", [first])).json.results[0].status, "duplicate");
    const sameNonce = signed({ txId: "tx-other", nonce: first.nonce });
    assert.equal((await sync(call, "bob", [sameNonce])).json.results[0].status, "duplicate");
    assert.equal(walletOf("bob").balance.toString(), "50");
    assert.equal(walletOf("alice").offline_balance.toString(), "10");
  });
});

test("duplicate txIds inside one batch settle once", async () => {
  seed();
  await withServer(async (call) => {
    const t = signed({});
    const r = await sync(call, "bob", [t, t]);
    assert.deepEqual(r.json.results.map((x) => x.status), ["synced", "duplicate"]);
    assert.equal(walletOf("bob").balance.toString(), "50");
  });
});

test("DOUBLE-SPEND: concurrent syncs that together exceed the offline balance cannot both succeed", async () => {
  seed(); // alice has 50 offline; two 40 spends
  await withServer(async (call) => {
    const a = signed({ txId: "ds-1", nonce: 11 });
    const b = signed({ txId: "ds-2", nonce: 12 });
    const [r1, r2] = await Promise.all([sync(call, "bob", [a]), sync(call, "bob", [b])]);
    const statuses = [r1.json.results[0].status, r2.json.results[0].status].sort();
    assert.deepEqual(statuses, ["insufficient_offline_balance", "synced"]);
    assert.equal(walletOf("alice").offline_balance.toString(), "10");
    assert.equal(walletOf("bob").balance.toString(), "50");
    assert.equal(fake._db.transactions.length, 1, "failed settlement must roll back its transaction row");
  });
});

test("insufficient offline balance leaves no partial state", async () => {
  seed();
  await withServer(async (call) => {
    const r = await sync(call, "bob", [signed({ amount: 500 })]);
    assert.equal(r.json.results[0].status, "insufficient_offline_balance");
    assert.equal(fake._db.transactions.length, 0);
    assert.equal(walletOf("alice").offline_balance.toString(), "50");
  });
});

test("receiver without a wallet: whole settlement rolls back, sender not debited", async () => {
  seed();
  fake._db.wallets = fake._db.wallets.filter((w) => w.user_id !== "bob");
  await withServer(async (call) => {
    const r = await sync(call, "alice", [signed({})]);
    assert.equal(r.json.results[0].status, "invalid_transaction");
    assert.equal(walletOf("alice").offline_balance.toString(), "50");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("invalid shapes are reported per-transaction and do not abort the rest of the batch", async () => {
  seed();
  await withServer(async (call) => {
    const r = await sync(call, "bob", [
      null, "str", { txId: 5 },
      signed({ txId: "neg", nonce: 5, amount: -5 }),
      signed({ txId: "hex", nonce: 6, amount: "0x10" }),
      signed({ txId: "self", nonce: 7, sender: "bob", receiver: "bob" }),
      signed({ txId: "badnonce", nonce: {} }),
      signed({ txId: "good", nonce: 8, amount: 5 }),
    ]);
    assert.equal(r.status, 200);
    assert.deepEqual(r.json.results.map((x) => x.status), [
      "invalid_transaction", "invalid_transaction", "invalid_transaction",
      "invalid_transaction", "invalid_transaction", "invalid_transaction", "invalid_transaction",
      "synced",
    ]);
  });
});

test("request-level validation: not an array / too many / unauthenticated", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await call("POST", "/api/sync/transactions", { token: tokenFor("bob"), body: {} })).status, 400);
    assert.equal((await call("POST", "/api/sync/transactions", { token: tokenFor("bob"), body: { transactions: "x" } })).status, 400);
    assert.equal((await sync(call, "bob", Array.from({ length: 201 }, (_, i) => ({ txId: "t" + i })))).status, 400);
    assert.equal((await call("POST", "/api/sync/transactions", { body: { transactions: [] } })).status, 401);
    assert.equal((await sync(call, "bob", [])).status, 200);
  });
});

test("fails closed (503) when OFFLINE_TX_SECRET is not configured", async () => {
  seed();
  delete process.env.OFFLINE_TX_SECRET;
  await withServer(async (call) => {
    const r = await sync(call, "bob", [signed({}, "anything")]);
    assert.equal(r.status, 503);
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("secrets and signatures are never written to logs during sync", async () => {
  seed();
  const lines = [];
  const orig = [console.log, console.error];
  console.log = (...a) => lines.push(a.join(" "));
  console.error = (...a) => lines.push(a.join(" "));
  try {
    await withServer((call) => sync(call, "bob", [signed({}), signed({ txId: "bad", nonce: 9 }, "wrong")]));
  } finally {
    [console.log, console.error] = orig;
  }
  const out = lines.join("\n");
  assert.ok(!out.includes("test-offline-secret"));
  assert.ok(!/[0-9a-f]{64}/.test(out));
});
