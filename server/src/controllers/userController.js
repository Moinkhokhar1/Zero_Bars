const prisma = require("../config/db");
const { normalizePhone } = require("../utils/phoneUtils");
const logger = require("../utils/logger");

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

module.exports = { findByPhone, findById };
