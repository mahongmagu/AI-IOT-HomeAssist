const crypto = require('crypto');

const TOKEN_LIFETIME_MS = 12 * 60 * 60 * 1000;
const MIN_SECRET_BYTES = 32;

function isValidSecret(secret) {
  return typeof secret === 'string' &&
    Buffer.byteLength(secret, 'utf8') >= MIN_SECRET_BYTES;
}

function encodeBase64Url(value) {
  return Buffer.from(value, 'utf8')
    .toString('base64')
    .replace(/=/g, '')
    .replace(/\+/g, '-')
    .replace(/\//g, '_');
}

function decodeBase64Url(value) {
  const base64 = value.replace(/-/g, '+').replace(/_/g, '/');
  return Buffer.from(base64 + '='.repeat((4 - base64.length % 4) % 4), 'base64').toString('utf8');
}

function signatureFor(secret, data) {
  return crypto.createHmac('sha256', secret).update(data).digest();
}

function createWsAuthToken(secret, username, now = Date.now()) {
  if (!isValidSecret(secret)) {
    throw new Error('WS_AUTH_SECRET must be at least 32 bytes');
  }
  if (typeof username !== 'string' || username.length === 0) {
    throw new Error('A username is required to issue a WebSocket token');
  }

  const payload = encodeBase64Url(JSON.stringify({
    username,
    exp: now + TOKEN_LIFETIME_MS
  }));
  const unsignedToken = `v1.${payload}`;
  const signature = signatureFor(secret, unsignedToken).toString('hex');
  return `${unsignedToken}.${signature}`;
}

function verifyWsAuthToken(secret, token, now = Date.now()) {
  if (!isValidSecret(secret) || typeof token !== 'string' || token.length > 4096) {
    return false;
  }

  const parts = token.split('.');
  if (parts.length !== 3 || parts[0] !== 'v1' ||
      !/^[A-Za-z0-9_-]+$/.test(parts[1]) || !/^[a-f0-9]{64}$/.test(parts[2])) {
    return false;
  }

  const unsignedToken = `${parts[0]}.${parts[1]}`;
  const providedSignature = Buffer.from(parts[2], 'hex');
  const expectedSignature = signatureFor(secret, unsignedToken);
  if (providedSignature.length !== expectedSignature.length ||
      !crypto.timingSafeEqual(providedSignature, expectedSignature)) {
    return false;
  }

  try {
    const payload = JSON.parse(decodeBase64Url(parts[1]));
    return typeof payload.username === 'string' &&
      payload.username.length > 0 &&
      Number.isSafeInteger(payload.exp) &&
      payload.exp > now;
  } catch (error) {
    return false;
  }
}

module.exports = { createWsAuthToken, verifyWsAuthToken };
