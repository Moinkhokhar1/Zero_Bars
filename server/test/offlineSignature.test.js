const test = require("node:test");
const assert = require("node:assert/strict");
const { Prisma } = require("@prisma/client");
const { fake, reset, addUser, tokenFor } = require("./helpers/setup");
const { withServer } = require("./helpers/http");
const { keyPairFor } = require("./helpers/signing");
const { buildSigningMessage, parsePublicKey, verifyOfflineSignature } = require("../src/utils/offlineSignature");

test.beforeEach(() => reset());

// Known-answer vector. zerobars/test/tx_signing_test.dart asserts the SAME values,
// so the app and the server cannot drift apart unnoticed. Ed25519 is deterministic.
//   seed (base64): AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=
const KAT = {
  publicKey: "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=",
  message: "ZB-OFFLINE-v2|tx-kat-1|alice|bob|12.50|1766200000000|4242",
  signature: "n9/xX62oiFsVo3oksKcDRpCdAMO23dV+AtdcPK21iiJULHDoAQmGG4cf/G2TtyEvqTCGDnXUCt6r9eMHfZ3kAg==",
};

test("signing message format is exactly what the app builds", () => {
  const message = buildSigningMessage({
    txId: "tx-kat-1", sender: "alice", receiver: "bob",
    amount: new Prisma.Decimal("12.5"), timestampMs: 1766200000000, nonce: 4242n,
  });
  assert.equal(message, KAT.message);
});

test("known-answer vector verifies; any change to message or signature fails", () => {
  assert.ok(verifyOfflineSignature(KAT.publicKey, KAT.message, KAT.signature));
  assert.ok(!verifyOfflineSignature(KAT.publicKey, KAT.message.replace("12.50", "12.51"), KAT.signature));
  assert.ok(!verifyOfflineSignature(KAT.publicKey, KAT.message.replace("alice", "carol"), KAT.signature));
  const flipped = Buffer.from(KAT.signature, "base64");
  flipped[0] ^= 1;
  assert.ok(!verifyOfflineSignature(KAT.publicKey, KAT.message, flipped.toString("base64")));
  assert.ok(!verifyOfflineSignature(keyPairFor("someone-else").publicKeyBase64, KAT.message, KAT.signature));
});

test("malformed keys and signatures are rejected without throwing", () => {
  for (const bad of [undefined, null, 5, "", "AAAA", "x".repeat(100), KAT.publicKey.slice(0, -4) + "AAAA", `${KAT.publicKey} `]) {
    assert.equal(parsePublicKey(bad), null, String(bad));
  }
  for (const bad of [undefined, null, "", "AAAA", "a".repeat(64), "!".repeat(88)]) {
    assert.equal(verifyOfflineSignature(KAT.publicKey, KAT.message, bad), false, String(bad));
  }
});

const register = (call, user, publicKey) =>
  call("POST", "/api/auth/device-key", { token: user ? tokenFor(user) : undefined, body: { publicKey } });

test("POST /api/auth/device-key stores the caller's own public key", async () => {
  addUser("alice");
  fake._db.users[0].public_key = null;
  await withServer(async (call) => {
    const r = await register(call, "alice", KAT.publicKey);
    assert.equal(r.status, 200, JSON.stringify(r.json));
    assert.equal(fake._db.users[0].public_key, KAT.publicKey);
  });
});

test("device-key: re-registering replaces the key (reinstall); bad input and no login are rejected", async () => {
  addUser("alice");
  await withServer(async (call) => {
    const before = fake._db.users[0].public_key;
    assert.equal((await register(call, "alice", KAT.publicKey)).status, 200);
    assert.notEqual(fake._db.users[0].public_key, before);

    for (const bad of [undefined, "", "not-a-key", "AAAA", 123]) {
      assert.equal((await register(call, "alice", bad)).status, 400, String(bad));
    }
    assert.equal(fake._db.users[0].public_key, KAT.publicKey);
    assert.equal((await register(call, null, KAT.publicKey)).status, 401);
  });
});

test("device-key only ever changes the logged-in user's own key", async () => {
  addUser("alice");
  addUser("mallory");
  const aliceKey = fake._db.users.find((u) => u.id === "alice").public_key;
  await withServer(async (call) => {
    await register(call, "mallory", KAT.publicKey);
    assert.equal(fake._db.users.find((u) => u.id === "alice").public_key, aliceKey);
  });
});
