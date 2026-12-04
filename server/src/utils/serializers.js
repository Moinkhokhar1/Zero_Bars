/** Removes credentials and secrets from a user record before it leaves the API. */
function sanitizeUser(user) {
  if (!user) return user;
  // eslint-disable-next-line no-unused-vars
  const { password, sms_secret_key, ...safe } = user;
  return safe;
}

module.exports = { sanitizeUser };
