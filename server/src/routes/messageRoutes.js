const express = require("express");

const router = express.Router();

const authMiddleware = require("../middleware/authMiddleware");
const { createRateLimiter } = require("../middleware/rateLimit");
const { getMessages, sendMessage } = require("../controllers/messageController");

// Chat messages go to arbitrary users, so cap send rate per account.
const sendLimiter = createRateLimiter({
  windowMs: 60 * 1000,
  max: 30,
  keyFn: (req) => `user:${req.user?.id ?? req.ip}`,
});

router.get("/:contactId", authMiddleware, getMessages);
router.post("/", authMiddleware, sendLimiter, sendMessage);

module.exports = router;
