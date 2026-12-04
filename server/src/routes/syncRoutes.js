const express = require("express");

const router = express.Router();

const authMiddleware = require("../middleware/authMiddleware");
const { moneyLimiter } = require("../middleware/rateLimit");
const { syncTransactions } = require("../controllers/syncController");

router.post("/transactions", authMiddleware, moneyLimiter, syncTransactions);

module.exports = router;
