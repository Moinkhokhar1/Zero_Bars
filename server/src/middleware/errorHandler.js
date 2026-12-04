const logger = require("../utils/logger");

const notFound = (req, res) => {
  res.status(404).json({ message: "Not found" });
};

// Express 5 forwards rejected promises from async handlers here automatically.
// eslint-disable-next-line no-unused-vars
const errorHandler = (err, req, res, next) => {
  if (res.headersSent) return next(err);

  if (err && err.type === "entity.parse.failed") {
    return res.status(400).json({ message: "Invalid JSON body" });
  }
  if (err && err.type === "entity.too.large") {
    return res.status(413).json({ message: "Request body too large" });
  }
  if (err && err.name === "HttpError") {
    return res.status(err.status).json({ message: err.message });
  }

  logger.error(`Unhandled error on ${req.method} ${req.path}`, err);
  return res.status(500).json({ message: "Server Error" });
};

module.exports = { notFound, errorHandler };
