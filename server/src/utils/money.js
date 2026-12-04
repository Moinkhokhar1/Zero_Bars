const crypto = require("crypto");
const { Prisma } = require("@prisma/client");

// Largest value the Decimal(12,2) columns can hold.
const MAX_AMOUNT = new Prisma.Decimal("9999999999.99");

/**
 * Parses a client-supplied amount into a Prisma.Decimal rounded to 2 places.
 * Accepts finite numbers or plain decimal strings only (no hex, no exponent).
 * Returns { amount } or { error } using the messages the API already used.
 */
function parseAmount(raw) {
  let input;
  if (typeof raw === "number" && Number.isFinite(raw)) {
    input = raw;
  } else if (typeof raw === "string" && /^\d+(\.\d+)?$/.test(raw.trim())) {
    input = raw.trim();
  } else {
    return { error: "Invalid amount" };
  }

  let amount;
  try {
    amount = new Prisma.Decimal(input).toDecimalPlaces(2);
  } catch {
    return { error: "Invalid amount" };
  }

  if (!amount.isFinite() || amount.lte(0)) return { error: "Amount must be positive" };
  if (amount.gt(MAX_AMOUNT)) return { error: "Invalid amount" };
  return { amount };
}

let lastNonce = 0n;

/**
 * Server-side transaction nonce: millisecond timestamp * 1000 + random,
 * forced to be strictly increasing within the process so two transfers in the
 * same millisecond can never collide on the unique `nonce` column.
 */
function generateNonce() {
  const candidate = BigInt(Date.now()) * 1000n + BigInt(crypto.randomInt(0, 1000));
  lastNonce = candidate > lastNonce ? candidate : lastNonce + 1n;
  return lastNonce;
}

module.exports = { parseAmount, generateNonce, MAX_AMOUNT };
