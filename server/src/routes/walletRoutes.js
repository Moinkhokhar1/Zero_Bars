const express = require("express");

const router = express.Router();

const authMiddleware = require("../middleware/authMiddleware");
const { moneyLimiter } = require("../middleware/rateLimit");

const {
  getWallet,
  getTransactions,
  transferMoney,
  getLatestIncoming,
  rechargeOfflineWallet,
  releaseOfflineWallet,
  cancelOfflineRelease,
} = require("../controllers/walletController");

router.get("/", authMiddleware, getWallet);
router.get("/transactions", authMiddleware, getTransactions);
router.post("/transfer", authMiddleware, moneyLimiter, transferMoney);
router.get("/transactions/latest-incoming", authMiddleware, getLatestIncoming);
router.post("/offline-wallet/recharge", authMiddleware, moneyLimiter, rechargeOfflineWallet);
router.post("/offline-wallet/release", authMiddleware, moneyLimiter, releaseOfflineWallet);
router.delete("/offline-wallet/release", authMiddleware, moneyLimiter, cancelOfflineRelease);

module.exports = router;
