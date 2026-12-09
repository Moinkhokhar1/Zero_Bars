const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const { fake, reset, addUser, tokenFor, walletOf } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

test.beforeEach(() => {
  reset();
  process.env.OFFLINE_TX_SECRET = "test-offline-secret";
});

const gw = { "x-api-key": "test-gateway-key" };

const seed = () => {
  addUser("alice", { balance: 0, offline: 100 });
  addUser("bob", { balance: 0, phone: "+919000000001" });
  addUser("mallory", { balance: 0 });
};

function signed(fields, secret = process.env.OFFLINE_TX_SECRET) {
  const tx = { txId: "tx-sms-1", sender: "alice", receiver: "bob", amount: 10, timestamp: Date.now() - 60_000, nonce: 777, status: "pending", ...fields };
  const payload = { txId: tx.txId, sender: tx.sender, receiver: tx.receiver, amount: tx.amount, timestamp: tx.timestamp, nonce: tx.nonce, status: tx.status, synced: false };
  tx.signature = crypto.createHash("sha256").update(JSON.stringify(payload) + secret).digest("hex");
  return tx;
}
const appSync = (call, user, transactions) =>
  call("POST", "/api/sync/transactions", { token: tokenFor(user), body: { transactions } });

test("notify-info returns name and phone and does not move money", async () => {
  seed();
  await withServer(async (call) => {
    const r = await call("GET", "/api/users/bob/notify-info", { headers: gw });
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.success, true);
    assert.equal(r.json.phone, "+919000000001");
    assert.equal(r.json.name, "User bob");
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
    assert.equal(walletOf("bob").balance.toString(), "0");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("notify-info for a user without a phone still succeeds (gateway cannot text them)", async () => {
  seed();
  await withServer(async (call) => {
    const r = await call("GET", "/api/users/mallory/notify-info", { headers: gw });
    assert.equal(r.status, 200);
    assert.equal(r.json.phone, null);
    assert.equal(walletOf("mallory").balance.toString(), "0");
  });
});

test("notify-info 404s for an unknown user", async () => {
  seed();
  await withServer(async (call) => {
    const r = await call("GET", "/api/users/ghost/notify-info", { headers: gw });
    assert.equal(r.status, 404);
  });
});

test("legacy sms-transfer is gone: 410, wallets unchanged", async () => {
  seed();
  await withServer(async (call) => {
    const r = await call("POST", "/api/wallet/sms-transfer", {
      headers: gw,
      body: { txId: "tx-sms-1", senderId: "alice", receiverId: "bob", amount: "10.00", timestamp: Date.now() },
    });
    assert.equal(r.status, 410);
    assert.equal(r.json.success, false);
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
    assert.equal(walletOf("alice").balance.toString(), "0");
    assert.equal(walletOf("bob").balance.toString(), "0");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("only app sync credits the receiver from the offline wallet", async () => {
  seed();
  await withServer(async (call) => {
    await call("GET", "/api/users/bob/notify-info", { headers: gw });
    assert.equal(walletOf("bob").balance.toString(), "0");

    const r = await appSync(call, "alice", [signed({})]);
    assert.equal(r.json.results[0].status, "synced");
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal(walletOf("alice").balance.toString(), "0");
    assert.equal(walletOf("bob").balance.toString(), "10");
    assert.equal(fake._db.transactions.length, 1);
  });
});

test("a second sync of the same txId is duplicate and does not pay twice", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await appSync(call, "alice", [signed({})])).json.results[0].status, "synced");
    const again = await appSync(call, "alice", [signed({})]);
    assert.equal(again.json.results[0].status, "duplicate");
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal(walletOf("bob").balance.toString(), "10");
    assert.equal(fake._db.transactions.length, 1);
  });
});

test("calling the retired SMS settle endpoint after a real sync still moves nothing extra", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await appSync(call, "alice", [signed({})])).json.results[0].status, "synced");
    const r = await call("POST", "/api/wallet/sms-transfer", {
      headers: gw,
      body: { txId: "tx-sms-1", senderId: "alice", receiverId: "bob", amount: "10.00", timestamp: Date.now() },
    });
    assert.equal(r.status, 410);
    assert.equal(walletOf("bob").balance.toString(), "10");
  });
});
