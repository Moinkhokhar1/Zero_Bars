-- A nonce only has to be unique per sender. The old global unique index let two
-- unrelated users' random nonces collide and silently reject a valid payment.
-- Safe on existing data: global uniqueness already implies per-sender uniqueness.

-- DropIndex
DROP INDEX "Transaction_nonce_key";

-- CreateIndex
CREATE UNIQUE INDEX "Transaction_sender_id_nonce_key" ON "Transaction"("sender_id", "nonce");
