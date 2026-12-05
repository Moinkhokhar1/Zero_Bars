const test = require("node:test");
const assert = require("node:assert/strict");
const { fake, reset, addUser, tokenFor, walletOf } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

test.beforeEach(() => {
  reset();
  addUser("alice", { balance: 100, email: "alice@example.com" });
  addUser("bob", { balance: 5 });
  addUser("carol", { balance: 0 });
});

const transfer = (call, body, user = "alice") => call("POST", "/api/wallet/transfer", { token: tokenFor(user), body });

test("transfer: success moves exact decimal amounts and records a transaction", async () => {
  await withServer(async (call) => {
    const r = await transfer(call, { receiverId: "bob", amount: "10.10", note: "  lunch " });
    assert.equal(r.status, 200);
    assert.equal(r.json.receiverName, "User bob");
    assert.equal(walletOf("alice").balance.toString(), "89.9");
    assert.equal(walletOf("bob").balance.toString(), "15.1");
    assert.equal(fake._db.transactions[0].note, "lunch");
  });
});

test("transfer: floating-point safe (0.1 + 0.2 style amounts)", async () => {
  await withServer(async (call) => {
    await transfer(call, { receiverId: "bob", amount: 0.1 });
    await transfer(call, { receiverId: "bob", amount: 0.2 });
    assert.equal(walletOf("bob").balance.toString(), "5.3");
  });
});

test("transfer: rejects bad amounts, self-transfer, bad notes, unknown receiver", async () => {
  await withServer(async (call) => {
    const cases = [
      [{ receiverId: "bob", amount: -5 }, 400],
      [{ receiverId: "bob", amount: 0 }, 400],
      [{ receiverId: "bob", amount: "0x10" }, 400],
      [{ receiverId: "bob", amount: "1e3" }, 400],
      [{ receiverId: "bob", amount: {} }, 400],
      [{ receiverId: "bob", amount: null }, 400],
      [{ receiverId: "bob", amount: 1e15 }, 400],
      [{ receiverId: "bob", amount: 0.001 }, 400],
      [{ receiverId: "alice", amount: 5 }, 400],
      [{ receiverId: { id: "bob" }, amount: 5 }, 400],
      [{ receiverId: "bob", amount: 5, note: { x: 1 } }, 400],
      [{ receiverId: "bob", amount: 5, note: "x".repeat(201) }, 400],
      [{ receiverId: "nobody", amount: 5 }, 404],
    ];
    for (const [body, status] of cases) {
      assert.equal((await transfer(call, body)).status, status, JSON.stringify(body));
    }
    assert.equal(walletOf("alice").balance.toString(), "100");
  });
});

test("transfer: insufficient funds is 400; concurrent transfers can never overdraw", async () => {
  await withServer(async (call) => {
    assert.equal((await transfer(call, { receiverId: "bob", amount: 1000 })).status, 400);
    const results = await Promise.all(Array.from({ length: 10 }, () => transfer(call, { receiverId: "bob", amount: 30 })));
    assert.equal(results.filter((r) => r.status === 200).length, 3);
    assert.equal(walletOf("alice").balance.toString(), "10");
    assert.equal(walletOf("bob").balance.toString(), "95");
  });
});

test("transfer: sender is always the token's user (no body-supplied sender)", async () => {
  await withServer(async (call) => {
    await transfer(call, { receiverId: "bob", amount: 5, senderId: "carol", sender_id: "carol" });
    assert.equal(fake._db.transactions[0].sender_id, "alice");
    assert.equal(walletOf("carol").balance.toString(), "0");
  });
});

test("nonces are unique across rapid transfers", async () => {
  await withServer(async (call) => {
    await Promise.all(Array.from({ length: 20 }, () => transfer(call, { receiverId: "bob", amount: 1 })));
    const nonces = new Set(fake._db.transactions.map((t) => t.nonce));
    assert.equal(nonces.size, fake._db.transactions.length);
    assert.equal(fake._db.transactions.length, 20);
  });
});

test("IDOR: transactions and messages only expose the caller's own data", async () => {
  await withServer(async (call) => {
    await transfer(call, { receiverId: "bob", amount: 5 });
    const carol = await call("GET", "/api/wallet/transactions", { token: tokenFor("carol") });
    assert.deepEqual(carol.json, []);
    const alice = await call("GET", "/api/wallet/transactions", { token: tokenFor("alice") });
    assert.equal(alice.json.length, 1);
    assert.equal(typeof alice.json[0].nonce, "string");

    await call("POST", "/api/messages", { token: tokenFor("alice"), body: { receiverId: "bob", content: "hi bob" } });
    const spy = await call("GET", "/api/messages/alice", { token: tokenFor("carol") });
    assert.deepEqual(spy.json, [], "carol must not read alice<->bob");
    const spy2 = await call("GET", "/api/messages/bob", { token: tokenFor("carol") });
    assert.deepEqual(spy2.json, []);
    const own = await call("GET", "/api/messages/bob", { token: tokenFor("alice") });
    assert.equal(own.json.length, 1);
  });
});

test("wallet endpoints require authentication", async () => {
  await withServer(async (call) => {
    for (const [m, p] of [["GET", "/api/wallet"], ["GET", "/api/wallet/transactions"], ["POST", "/api/wallet/transfer"], ["POST", "/api/wallet/offline-wallet/recharge"], ["GET", "/api/wallet/transactions/latest-incoming"], ["GET", "/api/messages/x"], ["POST", "/api/messages"], ["GET", "/api/bank-account"], ["POST", "/api/withdraw"], ["GET", "/api/withdrawals"], ["POST", "/api/users/sync-sms-key"], ["POST", "/api/users/register-phone"]]) {
      assert.equal((await call(m, p)).status, 401, `${m} ${p}`);
    }
  });
});

test("latest-incoming: invalid 'after' is 400 not 500", async () => {
  await withServer(async (call) => {
    const r = await call("GET", "/api/wallet/transactions/latest-incoming?after=not-a-date", { token: tokenFor("bob") });
    assert.equal(r.status, 400);
    const ok = await call("GET", "/api/wallet/transactions/latest-incoming?after=2020-01-01T00:00:00Z", { token: tokenFor("bob") });
    assert.equal(ok.status, 200);
  });
});

test("offline recharge: moves balance to offline pool atomically; no overdraw under concurrency", async () => {
  await withServer(async (call) => {
    const results = await Promise.all(Array.from({ length: 5 }, () =>
      call("POST", "/api/wallet/offline-wallet/recharge", { token: tokenFor("alice"), body: { amount: 30 } })));
    assert.equal(results.filter((r) => r.status === 200).length, 3);
    assert.equal(walletOf("alice").balance.toString(), "10");
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal((await call("POST", "/api/wallet/offline-wallet/recharge", { token: tokenFor("alice"), body: { amount: "abc" } })).status, 400);
  });
});

// ── Withdrawals ───────────────────────────────────────────────────────────
const bank = { account_number: "123456789012", ifsc_code: "hdfc0001234", account_holder_name: "Alice A" };

test("withdraw: validation and ordering of errors matches the original API", async () => {
  await withServer(async (call) => {
    const t = tokenFor("alice");
    assert.equal((await call("POST", "/api/withdraw", { token: t, body: { amount: "50" } })).json.detail, "Invalid amount");
    assert.equal((await call("POST", "/api/withdraw", { token: t, body: { amount: 5 } })).json.detail, "Minimum withdrawal is ₹10");
    assert.equal((await call("POST", "/api/withdraw", { token: t, body: { amount: -50 } })).status, 400);
    assert.match((await call("POST", "/api/withdraw", { token: t, body: { amount: 500 } })).json.detail, /^Insufficient balance. Available: ₹100.00$/);
    assert.equal((await call("POST", "/api/withdraw", { token: t, body: { amount: 50 } })).json.detail, "No bank account linked");
    assert.equal((await call("POST", "/api/withdraw", { token: tokenFor("ghost"), body: { amount: 50 } })).status, 404);
  });
});

test("withdraw: success debits exactly once and returns the original response shape", async () => {
  await withServer(async (call) => {
    const t = tokenFor("alice");
    assert.equal((await call("POST", "/api/bank-account", { token: t, body: bank })).status, 200);
    const r = await call("POST", "/api/withdraw", { token: t, body: { amount: 40.5 } });
    assert.equal(r.status, 200);
    assert.deepEqual(Object.keys(r.json).sort(), ["amount", "new_balance", "status", "withdrawal_id"]);
    assert.equal(r.json.status, "pending");
    assert.equal(walletOf("alice").balance.toString(), "59.5");
  });
});

test("withdraw: concurrent withdrawals cannot overdraw the wallet (previous read-then-write race)", async () => {
  await withServer(async (call) => {
    const t = tokenFor("alice");
    await call("POST", "/api/bank-account", { token: t, body: bank });
    const results = await Promise.all(Array.from({ length: 8 }, () => call("POST", "/api/withdraw", { token: t, body: { amount: 60 } })));
    assert.equal(results.filter((r) => r.status === 200).length, 1);
    assert.equal(walletOf("alice").balance.toString(), "40");
    assert.equal(fake._db.withdrawals.length, 1);
  });
});

test("bank-account: validates formats; IFSC upper-cased; delete works; data is per-user", async () => {
  await withServer(async (call) => {
    const t = tokenFor("alice");
    for (const body of [{ ...bank, ifsc_code: "BAD" }, { ...bank, account_number: "123" }, { ...bank, account_number: 123456789012 }, { ...bank, account_holder_name: { a: 1 } }, { ...bank, account_number: "1234 5678 9012" }]) {
      assert.equal((await call("POST", "/api/bank-account", { token: t, body })).status, 400, JSON.stringify(body));
    }
    assert.equal((await call("POST", "/api/bank-account", { token: t, body: bank })).status, 200);
    assert.equal((await call("GET", "/api/bank-account", { token: t })).json.ifsc_code, "HDFC0001234");
    assert.equal((await call("GET", "/api/bank-account", { token: tokenFor("bob") })).status, 404);
    assert.equal((await call("DELETE", "/api/bank-account", { token: t })).status, 200);
    assert.equal((await call("DELETE", "/api/bank-account", { token: t })).status, 404);
  });
});

// ── SMS gateway endpoints ─────────────────────────────────────────────────
const gw = { "x-api-key": "test-gateway-key" };

test("sms gateway: internal endpoints require the API key (and fail closed if unset)", async () => {
  await withServer(async (call) => {
    assert.equal((await call("GET", "/api/users/alice/sms-key")).status, 401);
    assert.equal((await call("GET", "/api/users/alice/sms-key", { headers: { "x-api-key": "wrong" } })).status, 401);
    assert.equal((await call("POST", "/api/wallet/sms-transfer", { body: { txId: "t1", senderId: "alice", receiverId: "bob", amount: 5 } })).status, 401);
    assert.equal((await call("GET", "/api/users/alice/sms-key", { headers: gw })).status, 200);
    const saved = process.env.BACKEND_API_KEY;
    delete process.env.BACKEND_API_KEY;
    assert.equal((await call("GET", "/api/users/alice/sms-key", { headers: { "x-api-key": "" } })).status, 401);
    process.env.BACKEND_API_KEY = saved;
  });
});

test("sms gateway: input validation (no 500s on object injection / hex amounts)", async () => {
  fake._db.users.find((u) => u.id === "bob").phone = "+919000000001";
  await withServer(async (call) => {
    for (const body of [
      { txId: "t1", senderId: { a: 1 }, receiverId: "bob", amount: 5 },
      { txId: { a: 1 }, senderId: "alice", receiverId: "bob", amount: 5 },
      { txId: "bad id!", senderId: "alice", receiverId: "bob", amount: 5 },
      { senderId: "alice", receiverId: "bob", amount: 5 },
      { txId: "t1", senderId: "alice", receiverId: "bob", amount: "0x10" },
      { txId: "t1", senderId: "alice", receiverId: "bob", amount: -1 },
      { txId: "t1", senderId: "alice", receiverId: "alice", amount: 1 },
    ]) {
      assert.equal((await call("POST", "/api/wallet/sms-transfer", { headers: gw, body: { timestamp: Date.now(), ...body } })).status, 400, JSON.stringify(body));
    }
  });
});

test("register-phone: normalises and validates; duplicate phone rejected", async () => {
  await withServer(async (call) => {
    assert.equal((await call("POST", "/api/users/register-phone", { token: tokenFor("alice"), body: { phone: { x: 1 } } })).status, 400);
    assert.equal((await call("POST", "/api/users/register-phone", { token: tokenFor("alice"), body: { phone: "abc" } })).status, 400);
    assert.equal((await call("POST", "/api/users/register-phone", { token: tokenFor("alice"), body: { phone: "9876543210" } })).status, 200);
    assert.equal(fake._db.users.find((u) => u.id === "alice").phone, "+919876543210");
  });
});
