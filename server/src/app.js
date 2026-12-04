require("dotenv").config();
const express = require("express");
const cors = require("cors");

const prisma = require("./config/db");
const { validateEnv, isProduction } = require("./config/env");
const logger = require("./utils/logger");
const securityHeaders = require("./middleware/securityHeaders");
const { apiLimiter } = require("./middleware/rateLimit");
const { notFound, errorHandler } = require("./middleware/errorHandler");

const walletRoutes = require("./routes/walletRoutes");
const authRoutes = require("./routes/authRoutes");
const syncRoutes = require("./routes/syncRoutes");
const bankRouter = require("./routes/bank");
const smsRoutes = require("./routes/sms_routes");
const messageRoutes = require("./routes/messageRoutes");

function createApp() {
  const app = express();

  app.disable("x-powered-by");

  // Behind a reverse proxy (Render, Heroku, nginx...) req.ip is the proxy's
  // address unless proxy headers are trusted, which would make every client
  // share one rate-limit bucket. TRUST_PROXY = number of proxy hops.
  const trustProxy = process.env.TRUST_PROXY ?? (isProduction() ? "1" : "");
  if (trustProxy) {
    app.set("trust proxy", /^\d+$/.test(trustProxy) ? Number(trustProxy) : trustProxy === "true" ? 1 : trustProxy);
  }

  app.use(securityHeaders);

  // CORS_ORIGINS="https://app.example.com,https://admin.example.com".
  // Unset keeps the previous allow-all behaviour for backward compatibility;
  // native mobile clients send no Origin header and are unaffected either way.
  const allowedOrigins = (process.env.CORS_ORIGINS || "")
    .split(",")
    .map((origin) => origin.trim())
    .filter(Boolean);
  app.use(
    cors({
      origin: allowedOrigins.length > 0 ? allowedOrigins : "*",
      methods: ["GET", "POST", "PUT", "DELETE"],
      allowedHeaders: ["Content-Type", "Authorization"],
      maxAge: 600,
    })
  );
  app.use(express.json({ limit: "200kb" }));

  app.get("/", (req, res) => {
    res.send("Offline Payment Backend Running");
  });

  // Liveness: the process is up. Readiness: the database answers.
  app.get("/health", (req, res) => {
    res.status(200).json({ status: "ok" });
  });
  app.get("/health/ready", async (req, res) => {
    try {
      await prisma.$queryRaw`SELECT 1`;
      res.status(200).json({ status: "ready" });
    } catch (error) {
      logger.error("Readiness check failed", error);
      res.status(503).json({ status: "unavailable" });
    }
  });

  app.use("/api", apiLimiter);
  app.use("/api/auth", authRoutes);
  app.use("/api/wallet", walletRoutes);
  app.use("/api/sync", syncRoutes);
  app.use("/api", bankRouter);
  app.use("/api", smsRoutes);
  app.use("/api/messages", messageRoutes);

  app.use(notFound);
  app.use(errorHandler);

  return app;
}

const app = createApp();

function start() {
  validateEnv(logger);

  const PORT = process.env.PORT || 8000;
  const server = app.listen(PORT, "0.0.0.0", () => {
    logger.info(`Server running on port ${PORT}`);
  });

  let shuttingDown = false;
  const shutdown = (signal) => {
    if (shuttingDown) return;
    shuttingDown = true;
    logger.info(`${signal} received, shutting down`);

    // Hard stop if connections refuse to drain.
    setTimeout(() => process.exit(1), 10_000).unref();

    server.close(async () => {
      try {
        await prisma.$disconnect();
      } finally {
        process.exit(0);
      }
    });
  };

  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("SIGINT", () => shutdown("SIGINT"));
  process.on("unhandledRejection", (reason) => {
    logger.error("Unhandled promise rejection", reason instanceof Error ? reason : new Error(String(reason)));
  });
  process.on("uncaughtException", (error) => {
    logger.error("Uncaught exception, exiting", error);
    process.exit(1);
  });

  return server;
}

if (require.main === module) {
  start();
}

module.exports = app;
