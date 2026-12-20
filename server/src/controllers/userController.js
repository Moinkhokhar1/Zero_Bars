const prisma = require("../config/db");
const { normalizePhone } = require("../utils/phoneUtils");
const logger = require("../utils/logger");
const { parsePublicKey } = require("../utils/offlineSignature");

const PUBLIC_FIELDS = { id: true, name: true, phone: true };

const findByPhone = async (req, res) => {
  try {
    const phone = normalizePhone(String(req.params.phone ?? ""));
    if (!phone) {
      return res.status(400).json({ message: "Invalid phone number" });
    }

    const user = await prisma.user.findUnique({ where: { phone }, select: PUBLIC_FIELDS });
    if (!user) {
      return res.status(404).json({ message: "User not found" });
    }

    res.status(200).json(user);
  } catch (error) {
    logger.error("findByPhone failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

const findById = async (req, res) => {
  try {
    const user = await prisma.user.findUnique({
      where: { id: String(req.params.id ?? "").trim() },
      select: PUBLIC_FIELDS,
    });
    if (!user) {
      return res.status(404).json({ message: "User not found" });
    }

    res.status(200).json(user);
  } catch (error) {
    logger.error("findById failed", error);
    res.status(500).json({ message: "Server Error" });
  }
};

/**
 * POST /api/auth/device-key  { publicKey }
 * Registers the base64 raw Ed25519 public key this device signs offline
 * payments with. Only the public half ever reaches the server.
 *
 * Re-registering replaces the key (needed after a reinstall, which creates a
 * new key pair). Payments signed with the old key are then rejected as
 * invalid_signature, which is the safe outcome.
 */
const setDeviceKey = async (req, res) => {
  try {
    const { publicKey } = req.body ?? {};
    if (!parsePublicKey(publicKey)) {
      return res.status(400).json({ success: false, message: "Invalid public key" });
    }

    await prisma.user.update({
      where: { id: req.user.id },
      data: { public_key: publicKey },
    });

    res.status(200).json({ success: true });
  } catch (error) {
    if (error.code === "P2025") {
      return res.status(404).json({ success: false, message: "User not found" });
    }
    logger.error("setDeviceKey failed", error);
    res.status(500).json({ success: false, message: "Server Error" });
  }
};

module.exports = { findByPhone, findById, setDeviceKey };
