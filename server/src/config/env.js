/**
 * Startup environment validation. Called once from the server entry point
 * (not on import) so unit tests can load the app without a full environment.
 */
const isProduction = () => process.env.NODE_ENV === "production";

function validateEnv(log = console) {
  const required = ["DATABASE_URL", "JWT_SECRET"];
  // Offline payments are verified against each user's registered Ed25519 public
  // key (User.public_key); there is no shared signing secret to configure.

  const missing = required.filter((key) => !process.env[key]);
  if (missing.length > 0) {
    throw new Error(`Missing required environment variables: ${missing.join(", ")}`);
  }

  const warnings = [];
  if (process.env.JWT_SECRET.length < 32) {
    warnings.push("JWT_SECRET is shorter than 32 characters; use a long random value.");
  }
  if (isProduction()) {
    if (!process.env.BACKEND_API_KEY) {
      warnings.push("BACKEND_API_KEY is not set; the SMS gateway endpoints will reject all requests.");
    }
    if (!process.env.TWILIO_ACCOUNT_SID || !process.env.TWILIO_AUTH_TOKEN || !process.env.TWILIO_PHONE_NUMBER) {
      warnings.push("Twilio is not configured; OTP login will return 503.");
    }
    if (!process.env.CORS_ORIGINS) {
      warnings.push("CORS_ORIGINS is not set; any browser origin may call this API.");
    }
  }
  warnings.forEach((w) => log.warn(`[config] ${w}`));
}

module.exports = { validateEnv, isProduction };
