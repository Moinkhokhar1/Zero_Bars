/**
 * Small in-memory fixed-window rate limiter (no extra dependency).
 * State is per process: behind several instances, swap this for a shared
 * store (e.g. express-rate-limit + Redis) so limits are global.
 */
function createRateLimiter({ windowMs, max, keyFn, message = "Too many requests, please try again later." }) {
  const hits = new Map();

  const sweep = setInterval(() => {
    const now = Date.now();
    for (const [key, entry] of hits) {
      if (entry.resetAt <= now) hits.delete(key);
    }
  }, Math.max(windowMs, 60_000));
  sweep.unref();

  const middleware = (req, res, next) => {
    const key = (keyFn ? keyFn(req) : req.ip) || "unknown";
    const now = Date.now();
    let entry = hits.get(key);

    if (!entry || entry.resetAt <= now) {
      entry = { count: 0, resetAt: now + windowMs };
      hits.set(key, entry);
    }

    entry.count += 1;
    res.setHeader("RateLimit-Limit", String(max));
    res.setHeader("RateLimit-Remaining", String(Math.max(0, max - entry.count)));

    if (entry.count > max) {
      res.setHeader("Retry-After", String(Math.ceil((entry.resetAt - now) / 1000)));
      return res.status(429).json({ message });
    }
    return next();
  };

  middleware.reset = () => hits.clear();
  return middleware;
}

const MINUTE = 60 * 1000;

// Bearer-token API in general.
const apiLimiter = createRateLimiter({ windowMs: MINUTE, max: 300 });

// Credential endpoints: per-IP ceiling plus a tighter per-IP+identifier limit
// so one account cannot be brute-forced, without letting a remote attacker
// lock the real owner out (the identifier bucket is also keyed by IP).
const authIpLimiter = createRateLimiter({ windowMs: 15 * MINUTE, max: 60 });
const loginLimiter = createRateLimiter({
  windowMs: 15 * MINUTE,
  max: 10,
  keyFn: (req) => `${req.ip}|${String(req.body?.email ?? req.body?.phone ?? "").toLowerCase().slice(0, 254)}`,
});

// SMS costs money and OTPs are guessable in bulk: cap sends per phone and per IP.
const otpSendPhoneLimiter = createRateLimiter({
  windowMs: 60 * MINUTE,
  max: 5,
  keyFn: (req) => `phone:${String(req.body?.phone ?? "").replace(/\s/g, "").slice(0, 32)}`,
  message: "Too many OTP requests for this number, please try again later.",
});
const otpSendIpLimiter = createRateLimiter({ windowMs: 60 * MINUTE, max: 20 });

// Money movement.
const moneyLimiter = createRateLimiter({
  windowMs: MINUTE,
  max: 30,
  keyFn: (req) => `user:${req.user?.id ?? req.ip}`,
});

module.exports = {
  createRateLimiter,
  apiLimiter,
  authIpLimiter,
  loginLimiter,
  otpSendPhoneLimiter,
  otpSendIpLimiter,
  moneyLimiter,
};
