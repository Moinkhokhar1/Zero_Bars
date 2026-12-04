const jwt = require("jsonwebtoken");

const unauthorized = (res, message) => res.status(401).json({ message });

const authMiddleware = (req, res, next) => {
  const authHeader = req.headers.authorization;
  if (!authHeader) {
    return unauthorized(res, "No token provided");
  }

  const [scheme, token] = authHeader.split(" ");
  if (!scheme || scheme.toLowerCase() !== "bearer" || !token) {
    return unauthorized(res, "Invalid token");
  }

  try {
    // Pin the algorithm so a token can never select a different one.
    const decoded = jwt.verify(token, process.env.JWT_SECRET, { algorithms: ["HS256"] });
    if (!decoded || typeof decoded.id !== "string" || decoded.id.length === 0) {
      return unauthorized(res, "Invalid token");
    }
    req.user = decoded;
    return next();
  } catch {
    return unauthorized(res, "Invalid token");
  }
};

module.exports = authMiddleware;
