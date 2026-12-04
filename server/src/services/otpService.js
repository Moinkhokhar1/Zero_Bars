const crypto = require("crypto");
const prisma = require("../config/db");
const logger = require("../utils/logger");
const { normalizePhone } = require("../utils/phoneUtils");

const OTP_EXPIRY_MINUTES = 10;
const OTP_RESEND_SECONDS = 60;
const MAX_ATTEMPTS = 5;

// Only an explicit NODE_ENV=development may echo OTPs; an unset NODE_ENV
// must never fall back to a mode that exposes login codes.
const isDevMode = () => process.env.NODE_ENV === "development";

const generateOtpCode = () => String(crypto.randomInt(100000, 1000000));

// OTPs are stored as keyed hashes so a database read does not reveal live codes.
const hashOtp = (phone, code) =>
  crypto
    .createHmac("sha256", process.env.OTP_HASH_SECRET || process.env.JWT_SECRET || "")
    .update(`otp:${phone}:${code}`)
    .digest("hex");

const safeEqual = (a, b) => {
  const bufA = Buffer.from(a);
  const bufB = Buffer.from(b);
  return bufA.length === bufB.length && crypto.timingSafeEqual(bufA, bufB);
};

let twilioClient = null;
const getTwilio = () => {
  if (!twilioClient) {
    twilioClient = require("twilio")(process.env.TWILIO_ACCOUNT_SID, process.env.TWILIO_AUTH_TOKEN);
  }
  return twilioClient;
};

const isSmsConfigured = () =>
  Boolean(process.env.TWILIO_ACCOUNT_SID && process.env.TWILIO_AUTH_TOKEN && process.env.TWILIO_PHONE_NUMBER);

async function sendOtpSms(phone, code) {
  await getTwilio().messages.create({
    body: `Your NextPay login code is ${code}. Valid for ${OTP_EXPIRY_MINUTES} minutes.`,
    from: process.env.TWILIO_PHONE_NUMBER,
    to: phone,
  });
}

async function sendOtp(rawPhone) {
  const phone = normalizePhone(rawPhone);

  if (!phone) {
    return { ok: false, status: 400, message: "Invalid phone number" };
  }

  const devMode = isDevMode() && !isSmsConfigured();
  if (!isSmsConfigured() && !devMode) {
    logger.error("OTP requested but Twilio is not configured");
    return { ok: false, status: 503, message: "OTP service is unavailable" };
  }

  const user = await prisma.user.findUnique({ where: { phone }, select: { id: true } });

  if (!user) {
    return { ok: false, status: 404, message: "No account found with this phone number" };
  }

  const recentOtp = await prisma.otp.findFirst({
    where: { phone },
    orderBy: { created_at: "desc" },
  });

  if (recentOtp) {
    const secondsSinceLast = (Date.now() - recentOtp.created_at.getTime()) / 1000;
    if (secondsSinceLast < OTP_RESEND_SECONDS) {
      const wait = Math.ceil(OTP_RESEND_SECONDS - secondsSinceLast);
      return {
        ok: false,
        status: 429,
        message: `Please wait ${wait}s before requesting another OTP`,
      };
    }
  }

  const code = generateOtpCode();
  const expiresAt = new Date(Date.now() + OTP_EXPIRY_MINUTES * 60 * 1000);

  await prisma.$transaction([
    prisma.otp.deleteMany({ where: { phone } }),
    prisma.otp.create({ data: { phone, code: hashOtp(phone, code), expires_at: expiresAt } }),
  ]);

  if (devMode) {
    logger.info(`[OTP DEV] code for ${phone}: ${code}`);
  } else {
    await sendOtpSms(phone, code);
  }

  const response = { ok: true, status: 200, message: "OTP sent successfully", phone };
  if (devMode) response.devOtp = code;
  return response;
}

async function verifyOtp(rawPhone, rawCode) {
  const phone = normalizePhone(rawPhone);
  const code = typeof rawCode === "string" || typeof rawCode === "number" ? String(rawCode).trim() : "";

  if (!phone) {
    return { ok: false, status: 400, message: "Invalid phone number" };
  }

  if (!/^\d{6}$/.test(code)) {
    return { ok: false, status: 400, message: "Invalid OTP format" };
  }

  const otpRecord = await prisma.otp.findFirst({
    where: { phone },
    orderBy: { created_at: "desc" },
  });

  if (!otpRecord) {
    return { ok: false, status: 400, message: "OTP expired or not found. Request a new one." };
  }

  if (otpRecord.expires_at < new Date()) {
    await prisma.otp.deleteMany({ where: { id: otpRecord.id } });
    return { ok: false, status: 400, message: "OTP expired. Request a new one." };
  }

  // Claim an attempt atomically *before* comparing, so parallel guesses
  // cannot exceed MAX_ATTEMPTS by racing the read-then-increment.
  const claimed = await prisma.otp.updateMany({
    where: { id: otpRecord.id, attempts: { lt: MAX_ATTEMPTS } },
    data: { attempts: { increment: 1 } },
  });

  if (claimed.count === 0) {
    await prisma.otp.deleteMany({ where: { id: otpRecord.id } });
    return { ok: false, status: 400, message: "Too many attempts. Request a new OTP." };
  }

  if (!safeEqual(otpRecord.code, hashOtp(phone, code))) {
    return { ok: false, status: 400, message: "Invalid OTP" };
  }

  // Single-use: only the request that actually deletes the row may log in.
  const consumed = await prisma.otp.deleteMany({ where: { id: otpRecord.id } });
  if (consumed.count === 0) {
    return { ok: false, status: 400, message: "Invalid OTP" };
  }

  const user = await prisma.user.findUnique({
    where: { phone },
    include: { wallet: true },
  });

  if (!user) {
    return { ok: false, status: 404, message: "User not found" };
  }

  return { ok: true, status: 200, user };
}

module.exports = { sendOtp, verifyOtp, normalizePhone };
