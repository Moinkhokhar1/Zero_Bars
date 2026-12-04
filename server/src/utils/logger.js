/**
 * Minimal structured logger. Never logs request bodies, and never logs the
 * message of database-client errors in production because those can embed
 * query arguments (phone numbers, emails, ...).
 */
const isProd = () => process.env.NODE_ENV === "production";

function describeError(err) {
  if (!err) return undefined;
  const out = { name: err.name };
  if (err.code) out.code = err.code;
  if (err.meta && err.meta.target) out.target = err.meta.target;
  const isDbError = typeof err.name === "string" && err.name.startsWith("PrismaClient");
  if (!isDbError || !isProd()) {
    out.message = String(err.message || "").split("\n").pop().slice(0, 300);
  }
  if (!isProd() && err.stack) out.stack = err.stack;
  return out;
}

function write(level, message, err) {
  const line = JSON.stringify({
    level,
    time: new Date().toISOString(),
    message,
    ...(err ? { error: describeError(err) } : {}),
  });
  (level === "error" || level === "warn" ? console.error : console.log)(line);
}

module.exports = {
  info: (message) => write("info", message),
  warn: (message, err) => write("warn", message, err),
  error: (message, err) => write("error", message, err),
};
