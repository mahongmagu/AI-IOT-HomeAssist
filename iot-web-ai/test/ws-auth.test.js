const test = require('node:test');
const assert = require('node:assert/strict');
const { createWsAuthToken, verifyWsAuthToken } = require('../ws-auth');

const SECRET = 'a'.repeat(64);
const NOW = 1700000000000;

test('accepts a valid token and rejects invalid signatures', () => {
  const token = createWsAuthToken(SECRET, 'test-user', NOW);

  assert.equal(verifyWsAuthToken(SECRET, token, NOW), true);
  assert.equal(verifyWsAuthToken('b'.repeat(64), token, NOW), false);
  assert.equal(verifyWsAuthToken(SECRET, `${token.slice(0, -1)}0`, NOW), false);
});

test('rejects expired, malformed, and weak-secret tokens', () => {
  const token = createWsAuthToken(SECRET, 'test-user', NOW);

  assert.equal(verifyWsAuthToken(SECRET, token, NOW + 12 * 60 * 60 * 1000), false);
  assert.equal(verifyWsAuthToken(SECRET, 'not-a-token', NOW), false);
  assert.equal(verifyWsAuthToken('short', token, NOW), false);
  assert.throws(() => createWsAuthToken('short', 'test-user', NOW));
});
