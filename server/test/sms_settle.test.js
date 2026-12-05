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

// Scenario from the bug report: sender moved ₹100 into the offline wallet
// (main balance is now 0), then paid ₹10 offline.
const seed = () => {
  addUser("alice", { balance: 0, offline: 100 });
  addUser("bob", { balance: 0, phone: "+919000000001" });
  addUser("mallory", { balance: 0 });
};

const smsPay = (call, body = {}) =>
  call("POST", "/api/wallet/sms-transfer", {
    headers: gw,
    body: { txId: "tx-sms-1", senderId: "alice", receiverId: "bob", amount: "10.00", timestamp: Date.now() - 60_000, ...body },
  });

// Mirrors the mobile client's sync signing.
function signed(fields, secret = process.env.OFFLINE_TX_SECRET) {
  const tx = { txId: "tx-sms-1", sender: "alice", receiver: "bob", amount: 10, timestamp: Date.now() - 60_000, nonce: 777, status: "pending", ...fields };
  const payload = { txId: tx.txId, sender: tx.sender, receiver: tx.receiver, amount: tx.amount, timestamp: tx.timestamp, nonce: tx.nonce, status: tx.status, synced: false };
  tx.signature = crypto.createHash("sha256").update(JSON.stringify(payload) + secret).digest("hex");
  return tx;
}
const appSync = (call, user, transactions) =>
  call("POST", "/api/sync/transactions", { token: tokenFor(user), body: { transactions } });

test("SMS payment is paid from the OFFLINE wallet, so it works when main balance is 0", async () => {
  seed();
  await withServer(async (call) => {
    const r = await smsPay(call);
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.success, true);
    assert.equal(r.json.duplicate, false);
    assert.equal(r.json.receiverPhone, "+919000000001");
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal(walletOf("alice").balance.toString(), "0");       // main balance untouched
    assert.equal(walletOf("bob").balance.toString(), "10");
    assert.equal(fake._db.transactions.length, 1);
    assert.equal(fake._db.transactions[0].id, "tx-sms-1");
  });
});

test("receiver is paid even though the sender's app (and its pending queue) is gone", async () => {
  seed();
  await withServer(async (call) => {
    // Only the SMS ever reaches the server; the app was deleted before it could sync.
    assert.equal((await smsPay(call)).status, 200);
    assert.equal(walletOf("bob").balance.toString(), "10");
    // After reinstall the server still reports the unspent offline balance.
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
  });
});

test("replayed SMS is idempotent: no second debit or credit", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await smsPay(call)).json.duplicate, false);
    const again = await smsPay(call);
    assert.equal(again.status, 200);
    assert.equal(again.json.duplicate, true);
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal(walletOf("bob").balance.toString(), "10");
    assert.equal(fake._db.transactions.length, 1);
  });
});

test("SMS first, then the app syncs the same payment: settled once, app is told 'duplicate'", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await smsPay(call)).json.duplicate, false);
    const r = await appSync(call, "alice", [signed({})]);
    assert.equal(r.json.results[0].status, "duplicate");
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal(walletOf("bob").balance.toString(), "10");
  });
});

test("app syncs first, then the SMS arrives: settled once, SMS reports duplicate", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await appSync(call, "alice", [signed({})])).json.results[0].status, "synced");
    const r = await smsPay(call);
    assert.equal(r.status, 200);
    assert.equal(r.json.duplicate, true);
    assert.equal(walletOf("alice").offline_balance.toString(), "90");
    assert.equal(walletOf("bob").balance.toString(), "10");
  });
});

test("SMS payment larger than the offline balance is rejected and moves nothing", async () => {
  seed();
  await withServer(async (call) => {
    const r = await smsPay(call, { amount: "150" });
    assert.equal(r.status, 400);
    assert.equal(r.json.message, "Insufficient offline balance");
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
    assert.equal(walletOf("alice").balance.toString(), "0");
    assert.equal(walletOf("bob").balance.toString(), "0");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("SMS payment never touches the sender's main balance", async () => {
  addUser("alice", { balance: 500, offline: 20 });
  addUser("bob", { balance: 0, phone: "+919000000001" });
  await withServer(async (call) => {
    assert.equal((await smsPay(call, { amount: "10" })).status, 200);
    assert.equal(walletOf("alice").balance.toString(), "500");
    assert.equal(walletOf("alice").offline_balance.toString(), "10");
    // 30 is more than the offline wallet even though main balance could cover it
    assert.equal((await smsPay(call, { txId: "tx-2", amount: "30" })).status, 400);
    assert.equal(walletOf("alice").balance.toString(), "500");
  });
});

test("unknown receiver: nothing is debited", async () => {
  seed();
  await withServer(async (call) => {
    const r = await smsPay(call, { receiverId: "ghost" });
    assert.equal(r.status, 400);
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
  });
});

test("receiver without a phone is still paid (gateway just gets receiverPhone: null)", async () => {
  seed();
  await withServer(async (call) => {
    const r = await smsPay(call, { receiverId: "mallory" });
    assert.equal(r.status, 200);
    assert.equal(r.json.receiverPhone, null);
    assert.equal(walletOf("mallory").balance.toString(), "10");
  });
});
