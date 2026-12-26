const test = require("node:test");
const assert = require("node:assert/strict");
const { fake, reset, addUser, tokenFor, walletOf } = require("./helpers/setup");
const { withServer } = require("./helpers/http");
const { signed } = require("./helpers/signing");

test.beforeEach(() => {
  reset();
});

const seed = () => { addUser("alice", { balance: 100, offline: 50 }); addUser("bob", { balance: 10 }); addUser("mallory", { balance: 0 }); };
const sync = (call, user, transactions) => call("POST", "/api/sync/transactions", { token: tokenFor(user), body: { transactions } });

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

test("FORGERY (outsider): a third party cannot settle a transfer between two other users", async () => {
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

// Closed by per-user Ed25519 signatures: the signature must verify against the
// SENDER's registered public key, so a receiver cannot sign "alice -> me".
test("FORGERY (malicious receiver) is rejected", async () => {
  seed();
  await withServer(async (call) => {
    const forged = signed({ txId: "steal", sender: "alice", receiver: "mallory", amount: 50 }, "mallory");
    const r = await sync(call, "mallory", [forged]);
    assert.equal(r.json.results[0].status, "invalid_signature");
    assert.equal(walletOf("alice").offline_balance.toString(), "50");
    assert.equal(walletOf("mallory").balance.toString(), "0");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("a sender without a registered public key cannot settle anything", async () => {
  seed();
  fake._db.users.find((u) => u.id === "alice").public_key = null;
  await withServer(async (call) => {
    const r = await sync(call, "bob", [signed({})]);
    assert.equal(r.json.results[0].status, "no_public_key");
    assert.equal(walletOf("alice").offline_balance.toString(), "50");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("tampered fields / wrong key / malformed or missing signature are rejected", async () => {
  seed();
  await withServer(async (call) => {
    const base = signed({});
    const tampered = { ...base, amount: 50 };
    const wrongKey = signed({ txId: "tx-3", nonce: 3 }, "mallory");
    const missing = { ...signed({ txId: "tx-4", nonce: 4 }), signature: undefined };
    const garbage = { ...signed({ txId: "tx-5", nonce: 5 }), signature: "not-base64-!!" };
    const legacyHex = { ...signed({ txId: "tx-6", nonce: 6 }), signature: "a".repeat(64) };
    const r = await sync(call, "bob", [tampered, wrongKey, missing, garbage, legacyHex]);
    assert.deepEqual(r.json.results.map((x) => x.status), Array(5).fill("invalid_signature"));

    // Redirecting alice's signed payment to mallory invalidates the signature.
    const retargeted = { ...base, txId: "tx-2", nonce: 2, receiver: "mallory" };
    const r2 = await sync(call, "mallory", [retargeted]);
    assert.equal(r2.json.results[0].status, "invalid_signature");
    assert.equal(walletOf("bob").balance.toString(), "10");
    assert.equal(fake._db.transactions.length, 0);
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

test("nonces are per sender: two users may use the same nonce, one user may not reuse theirs", async () => {
  seed();
  addUser("carol", { balance: 0, offline: 50 });
  await withServer(async (call) => {
    const fromAlice = signed({ txId: "n-a", nonce: 555, amount: 5 });
    const fromCarol = signed({ txId: "n-c", sender: "carol", nonce: 555, amount: 5 });
    const r = await sync(call, "bob", [fromAlice, fromCarol]);
    assert.deepEqual(r.json.results.map((x) => x.status), ["synced", "synced"]);

    const reused = signed({ txId: "n-a2", nonce: 555, amount: 5 });
    assert.equal((await sync(call, "bob", [reused])).json.results[0].status, "duplicate");
    assert.equal(walletOf("bob").balance.toString(), "20");
  });
});

test("a 63-bit nonce sent as a string settles, and its exact digits are what was signed", async () => {
  seed();
  await withServer(async (call) => {
    const big = "9223372036854775807"; // 2^63 - 1, far beyond JS's safe integer range
    const tx = signed({ txId: "big-1", nonce: big });
    assert.equal((await sync(call, "bob", [tx])).json.results[0].status, "synced");
    assert.equal(fake._db.transactions[0].nonce, 9223372036854775807n);
  });
});

test("nonces JavaScript cannot represent exactly, or the column cannot hold, are rejected", async () => {
  seed();
  await withServer(async (call) => {
    const r = await sync(call, "bob", [
      signed({ txId: "n1", nonce: 9007199254740993 }),            // number > 2^53: digits already lost
      signed({ txId: "n2", nonce: "9223372036854775808" }),       // 2^63: too big for BigInt column
      signed({ txId: "n3", nonce: "0x10" }),                      // BigInt() would accept hex
      signed({ txId: "n4", nonce: " 5 " }),                       // ...and whitespace
      signed({ txId: "n5", nonce: -1 }),
      signed({ txId: "n6", nonce: 1.5 }),
      signed({ txId: "n7", nonce: "" }),
    ]);
    assert.deepEqual(r.json.results.map((x) => x.status), Array(7).fill("invalid_transaction"));
    assert.equal(fake._db.transactions.length, 0);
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

test("signatures are never written to logs during sync", async () => {
  seed();
  const lines = [];
  const orig = [console.log, console.error];
  console.log = (...a) => lines.push(a.join(" "));
  console.error = (...a) => lines.push(a.join(" "));
  const good = signed({});
  const bad = signed({ txId: "bad", nonce: 9 }, "mallory");
  try {
    await withServer((call) => sync(call, "bob", [good, bad]));
  } finally {
    [console.log, console.error] = orig;
  }
  const out = lines.join("\n");
  assert.ok(!out.includes(good.signature));
  assert.ok(!out.includes(bad.signature));
});
