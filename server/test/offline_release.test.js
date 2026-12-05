const test = require("node:test");
const assert = require("node:assert/strict");
const crypto = require("crypto");
const { fake, reset, addUser, tokenFor, walletOf } = require("./helpers/setup");
const { withServer } = require("./helpers/http");

const HOUR = 60 * 60 * 1000;
const gw = { "x-api-key": "test-gateway-key" };

test.beforeEach(() => {
  reset();
  process.env.OFFLINE_TX_SECRET = "test-offline-secret";
  delete process.env.OFFLINE_TX_MAX_AGE_HOURS;
});

// alice moved ₹100 into the offline wallet (main balance 0)
const seed = () => {
  addUser("alice", { balance: 0, offline: 100 });
  addUser("bob", { balance: 0, phone: "+919000000001" });
};

function signed(fields, secret = process.env.OFFLINE_TX_SECRET) {
  const tx = { txId: "tx-1", sender: "alice", receiver: "bob", amount: 10, timestamp: Date.now() - 60_000, nonce: 4242, status: "pending", ...fields };
  const payload = { txId: tx.txId, sender: tx.sender, receiver: tx.receiver, amount: tx.amount, timestamp: tx.timestamp, nonce: tx.nonce, status: tx.status, synced: false };
  tx.signature = crypto.createHash("sha256").update(JSON.stringify(payload) + secret).digest("hex");
  return tx;
}
const appSync = (call, user, transactions) => call("POST", "/api/sync/transactions", { token: tokenFor(user), body: { transactions } });
const smsPay = (call, body = {}) =>
  call("POST", "/api/wallet/sms-transfer", { headers: gw, body: { txId: "tx-1", senderId: "alice", receiverId: "bob", amount: "10.00", timestamp: Date.now() - 60_000, ...body } });
const release = (call, user = "alice") => call("POST", "/api/wallet/offline-wallet/release", { token: tokenFor(user), body: {} });
const cancel = (call, user = "alice") => call("DELETE", "/api/wallet/offline-wallet/release", { token: tokenFor(user) });
const setRequestedAgo = (userId, ms) => { walletOf(userId).offline_release_requested_at = new Date(Date.now() - ms); };

// ── expiry (48h) ─────────────────────────────────────────────────────────

test("a payment older than 48h is rejected by the app sync and moves no money", async () => {
  seed();
  await withServer(async (call) => {
    const r = await appSync(call, "alice", [signed({ timestamp: Date.now() - 49 * HOUR })]);
    assert.equal(r.json.results[0].status, "expired");
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
    assert.equal(walletOf("bob").balance.toString(), "0");
    assert.equal(fake._db.transactions.length, 0);
  });
});

test("a payment just inside 48h still settles", async () => {
  seed();
  await withServer(async (call) => {
    const r = await appSync(call, "alice", [signed({ timestamp: Date.now() - 47 * HOUR })]);
    assert.equal(r.json.results[0].status, "synced");
    assert.equal(walletOf("bob").balance.toString(), "10");
  });
});

test("a payment older than 48h is rejected on the SMS path too", async () => {
  seed();
  await withServer(async (call) => {
    const r = await smsPay(call, { timestamp: Date.now() - 49 * HOUR });
    assert.equal(r.status, 400);
    assert.equal(r.json.message, "Payment expired");
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
  });
});

test("the validity window is configurable", async () => {
  seed();
  process.env.OFFLINE_TX_MAX_AGE_HOURS = "1";
  await withServer(async (call) => {
    assert.equal((await appSync(call, "alice", [signed({ timestamp: Date.now() - 2 * HOUR })])).json.results[0].status, "expired");
  });
});

test("an invalid timestamp is rejected, not treated as fresh", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await appSync(call, "alice", [signed({ timestamp: "not-a-date" })])).json.results[0].status, "invalid_transaction");
    assert.equal((await smsPay(call, { timestamp: "nope" })).status, 400);
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
  });
});

// ── release ──────────────────────────────────────────────────────────────

test("release step 1: records the request, 202 pending, nothing moves yet", async () => {
  seed();
  await withServer(async (call) => {
    const r = await release(call);
    assert.equal(r.status, 202, JSON.stringify(r.json));
    assert.equal(r.json.status, "pending");
    assert.equal(r.json.offlineBalance, "100");
    const hoursToRelease = (new Date(r.json.releaseAt) - new Date(r.json.requestedAt)) / HOUR;
    assert.equal(hoursToRelease, 48);
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
    assert.equal(walletOf("alice").balance.toString(), "0");
    assert.ok(walletOf("alice").offline_release_requested_at);
  });
});

test("release is not shortened or restarted by repeat calls inside the window", async () => {
  seed();
  await withServer(async (call) => {
    await release(call);
    const first = walletOf("alice").offline_release_requested_at.getTime();
    const again = await release(call);
    assert.equal(again.status, 202);
    assert.equal(walletOf("alice").offline_release_requested_at.getTime(), first);
    assert.equal(walletOf("alice").balance.toString(), "0");
  });
});

test("release step 2: after 48h the unspent offline wallet moves to the main balance, once", async () => {
  seed();
  await withServer(async (call) => {
    await release(call);
    setRequestedAgo("alice", 49 * HOUR);
    const r = await release(call);
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(r.json.status, "released");
    assert.equal(r.json.released, "100");
    assert.equal(walletOf("alice").balance.toString(), "100");
    assert.equal(walletOf("alice").offline_balance.toString(), "0");
    assert.equal(walletOf("alice").offline_release_requested_at, null);
    const audit = fake._db.transactions.find((t) => t.signature === "offline-wallet-release");
    assert.equal(audit.amount.toString(), "100");
    // calling again cannot pay out twice
    assert.equal((await release(call)).status, 400);
    assert.equal(walletOf("alice").balance.toString(), "100");
  });
});

test("scenario: pays ₹10 offline, app deleted, SMS settles it; reinstall + release returns exactly the unspent ₹90", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await smsPay(call)).status, 200);           // receiver paid via SMS
    assert.equal(walletOf("bob").balance.toString(), "10");
    await release(call);                                      // after reinstall
    setRequestedAgo("alice", 49 * HOUR);
    const r = await release(call);
    assert.equal(r.json.released, "90");
    assert.equal(walletOf("alice").balance.toString(), "90");
    assert.equal(walletOf("bob").balance.toString(), "10");   // no one lost anything
  });
});

test("payments created BEFORE the request still settle during the window", async () => {
  seed();
  await withServer(async (call) => {
    const before = Date.now() - 5 * 60_000;
    await release(call);
    const r = await appSync(call, "alice", [signed({ timestamp: before })]);
    assert.equal(r.json.results[0].status, "synced");
    assert.equal(walletOf("bob").balance.toString(), "10");
    // ...and the release then pays out only what is left
    setRequestedAgo("alice", 49 * HOUR);
    assert.equal((await release(call)).json.released, "90");
  });
});

test("payments created AFTER the request are rejected (app sync and SMS)", async () => {
  seed();
  await withServer(async (call) => {
    await release(call);
    const after = Date.now() + 1000;
    assert.equal((await appSync(call, "alice", [signed({ timestamp: after })])).json.results[0].status, "release_pending");
    const s = await smsPay(call, { txId: "tx-2", timestamp: after });
    assert.equal(s.status, 400);
    assert.equal(s.json.message, "Offline wallet is being released");
    assert.equal(walletOf("alice").offline_balance.toString(), "100");
    assert.equal(walletOf("bob").balance.toString(), "0");
  });
});

test("a late payment cannot be settled after the release completed (it has expired)", async () => {
  seed();
  await withServer(async (call) => {
    const created = Date.now() - 1000;
    await release(call);
    setRequestedAgo("alice", 49 * HOUR);
    await release(call);
    // alice recharges again later, funding a new offline wallet
    walletOf("alice").offline_balance = walletOf("alice").offline_balance.plus(50);
    const r = await appSync(call, "bob", [signed({ timestamp: created - 49 * HOUR })]);
    assert.equal(r.json.results[0].status, "expired");
    assert.equal(walletOf("alice").offline_balance.toString(), "50");
  });
});

test("nothing to release is a clean 400; a user cannot release someone else's wallet", async () => {
  seed();
  await withServer(async (call) => {
    assert.equal((await release(call, "bob")).status, 400);   // bob has no offline balance
    await release(call, "bob");
    assert.equal(walletOf("alice").offline_release_requested_at, null);
  });
});

test("while a release is pending, recharging is blocked; cancelling re-enables it", async () => {
  addUser("alice", { balance: 500, offline: 100 });
  await withServer(async (call) => {
    await release(call);
    const blocked = await call("POST", "/api/wallet/offline-wallet/recharge", { token: tokenFor("alice"), body: { amount: 50 } });
    assert.equal(blocked.status, 409);
    assert.equal(walletOf("alice").balance.toString(), "500");
    assert.equal((await cancel(call)).status, 200);
    assert.equal(walletOf("alice").offline_release_requested_at, null);
    const ok = await call("POST", "/api/wallet/offline-wallet/recharge", { token: tokenFor("alice"), body: { amount: 50 } });
    assert.equal(ok.status, 200);
    assert.equal(walletOf("alice").offline_balance.toString(), "150");
  });
});

test("release endpoints require login", async () => {
  await withServer(async (call) => {
    assert.equal((await call("POST", "/api/wallet/offline-wallet/release", { body: {} })).status, 401);
    assert.equal((await call("DELETE", "/api/wallet/offline-wallet/release")).status, 401);
  });
});
