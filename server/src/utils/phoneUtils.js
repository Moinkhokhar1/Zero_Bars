/**
 * Normalises a phone number to E.164. Bare Indian numbers (10 digits, optional
 * leading 0 or 91) get a +91 prefix. Returns null for anything invalid.
 */
function normalizePhone(phone) {
  if (!phone || typeof phone !== "string" || phone.length > 32) {
    return null;
  }

  const cleaned = phone.trim().replace(/[\s\-()]/g, "");

  if (cleaned.startsWith("+")) {
    return /^\+[1-9]\d{7,14}$/.test(cleaned) ? cleaned : null;
  }

  if (!/^\d+$/.test(cleaned)) return null;

  if (cleaned.length === 12 && cleaned.startsWith("91")) return `+${cleaned}`;
  if (cleaned.length === 11 && cleaned.startsWith("0")) return `+91${cleaned.slice(1)}`;
  if (cleaned.length === 10) return `+91${cleaned}`;

  return null;
}

module.exports = { normalizePhone };
