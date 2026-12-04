const bcrypt = require("bcrypt");
const jwt = require("jsonwebtoken");
const prisma = require("../config/db");
const { sendOtp, verifyOtp } = require("../services/otpService");
const { normalizePhone } = require("../utils/phoneUtils");
const { sanitizeUser } = require("../utils/serializers");
const logger = require("../utils/logger");

const BCRYPT_ROUNDS = 12;
const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
// Used to make "unknown email" take as long as "wrong password".
const DUMMY_HASH = bcrypt.hashSync("timing-equalisation-placeholder", BCRYPT_ROUNDS);

const issueToken = (userId) =>
  jwt.sign({ id: userId }, process.env.JWT_SECRET, { algorithm: "HS256", expiresIn: "7d" });

const isNonEmptyString = (value, max) =>
  typeof value === "string" && value.trim().length > 0 && value.length <= max;

const registerUser = async (req, res) => {
  try {
    const { name, email, password, phone: rawPhone } = req.body ?? {};

    if (!isNonEmptyString(name, 100)) {
      return res.status(400).json({ message: "Name is required" });
    }
    if (!isNonEmptyString(email, 254) || !EMAIL_PATTERN.test(email.trim())) {
      return res.status(400).json({ message: "A valid email is required" });
    }
    // bcrypt ignores everything after 72 bytes, so cap there.
    if (typeof password !== "string" || password.length < 8 || Buffer.byteLength(password) > 72) {
      return res.status(400).json({ message: "Password must be 8-72 characters" });
    }

    let phone;
    if (rawPhone !== undefined && rawPhone !== null && rawPhone !== "") {
      phone = normalizePhone(rawPhone);
      if (!phone) {
        return res.status(400).json({ message: "Invalid phone number" });
      }
    }

    const cleanEmail = email.trim();

    const existingUser = await prisma.user.findFirst({
      where: { OR: [{ email: cleanEmail }, ...(phone ? [{ phone }] : [])] },
      select: { id: true },
    });

    if (existingUser) {
      return res.status(400).json({ message: "User with this email or phone already exists" });
    }

    const hashedPassword = await bcrypt.hash(password, BCRYPT_ROUNDS);

    let user;
    try {
      user = await prisma.user.create({
        data: {
          name: name.trim(),
          email: cleanEmail,
          password: hashedPassword,
          phone,
          wallet: { create: { balance: 0, locked_balance: 0 } },
        },
        include: { wallet: true },
      });
    } catch (err) {
      // Lost a race with a concurrent registration of the same email/phone.
      if (err.code === "P2002") {
        return res.status(400).json({ message: "User with this email or phone already exists" });
      }
      throw err;
    }

    const token = issueToken(user.id);

    res.status(201).json({ message: "User registered successfully", token, user: sanitizeUser(user) });
  } catch (error) {
    logger.error("registerUser failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

const loginUser = async (req, res) => {
  try {
    const { email, password } = req.body ?? {};

    if (typeof email !== "string" || typeof password !== "string" || email.length > 254 || password.length > 128) {
      return res.status(400).json({ message: "Invalid credentials" });
    }

    const user = await prisma.user.findUnique({
      where: { email: email.trim() },
      include: { wallet: true },
    });

    // Always run bcrypt so response time does not reveal whether the email exists.
    const isPasswordCorrect = await bcrypt.compare(password, user ? user.password : DUMMY_HASH);

    if (!user || !isPasswordCorrect) {
      return res.status(400).json({ message: "Invalid credentials" });
    }

    const token = issueToken(user.id);

    res.status(200).json({ message: "Login successful", token, user: sanitizeUser(user) });
  } catch (error) {
    logger.error("loginUser failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

const getProfile = async (req, res) => {
  try {
    const user = await prisma.user.findUnique({
      where: { id: req.user.id },
      include: { wallet: true },
    });

    if (!user) {
      return res.status(404).json({ message: "User not found" });
    }

    res.status(200).json(sanitizeUser(user));
  } catch (error) {
    logger.error("getProfile failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

const sendLoginOtp = async (req, res) => {
  try {
    const result = await sendOtp(req.body?.phone);

    if (!result.ok) {
      return res.status(result.status).json({ message: result.message });
    }

    const payload = { message: result.message, phone: result.phone };
    if (result.devOtp) {
      payload.devOtp = result.devOtp;
    }

    res.status(200).json(payload);
  } catch (error) {
    logger.error("sendLoginOtp failed", error);
    res.status(500).json({ message: "Failed to send OTP" });
  }
};

const verifyLoginOtp = async (req, res) => {
  try {
    const result = await verifyOtp(req.body?.phone, req.body?.otp);

    if (!result.ok) {
      return res.status(result.status).json({ message: result.message });
    }

    const token = issueToken(result.user.id);

    res.status(200).json({
      message: "Login successful",
      token,
      user: sanitizeUser(result.user),
    });
  } catch (error) {
    logger.error("verifyLoginOtp failed", error);
    res.status(500).json({ message: "Failed to verify OTP" });
  }
};

module.exports = {
  registerUser,
  loginUser,
  getProfile,
  sendLoginOtp,
  verifyLoginOtp,
};
