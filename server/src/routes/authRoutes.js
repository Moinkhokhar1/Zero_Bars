const express = require("express");

const router = express.Router();

const {
  registerUser,
  loginUser,
  getProfile,
  sendLoginOtp,
  verifyLoginOtp,
} = require("../controllers/authController");
const { findByPhone, findById } = require("../controllers/userController");
const authMiddleware = require("../middleware/authMiddleware");
const {
  authIpLimiter,
  loginLimiter,
  otpSendPhoneLimiter,
  otpSendIpLimiter,
} = require("../middleware/rateLimit");

router.post("/register", authIpLimiter, registerUser);
router.post("/login", authIpLimiter, loginLimiter, loginUser);
router.post("/send-otp", otpSendIpLimiter, otpSendPhoneLimiter, sendLoginOtp);
router.post("/verify-otp", authIpLimiter, loginLimiter, verifyLoginOtp);
router.get("/profile", authMiddleware, getProfile);
router.get("/users/by-phone/:phone", authMiddleware, findByPhone);
router.get("/users/by-id/:id", authMiddleware, findById);

module.exports = router;
