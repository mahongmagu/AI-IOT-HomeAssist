// auth.js - 统一认证模块
//   职责：MQTT凭据管理 + Token生成/验证 + 认证中间件 + 登录验证
//   所有服务通过 require('./auth') 共享同一认证逻辑
//   启动时凭据优先级：CLI参数 > PM2环境变量 > .env > 交互式输入（仅终端模式）
//   客户端自动认证条件：.env 中有 MQTT_USERNAME/MQTT_PASSWORD

const mqtt = require('mqtt');
const crypto = require('crypto');
const path = require('path');
const readline = require('readline');

require('dotenv').config({ path: path.join(__dirname, '.env') });

// ===== CLI 参数解析 =====
function parseCliArgs() {
  const args = process.argv.slice(2);
  const result = { user: null, pass: null };
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--mqtt-user' && i + 1 < args.length) result.user = args[i + 1];
    if (args[i] === '--mqtt-pass' && i + 1 < args.length) result.pass = args[i + 1];
  }
  return result;
}

const cliArgs = parseCliArgs();

// ===== MQTT服务器配置 =====
const MQTT_INTERNAL_SERVER = process.env.MQTT_INTERNAL_SERVER || 'mqtt://<your-IP>:1883';

// ===== MQTT凭据初始化 =====
// 优先级：CLI参数 --mqtt-user/--mqtt-pass > PM2环境变量 > .env > 交互式输入

async function initMqttCredentials() {
  // 第1优先：CLI 参数
  if (cliArgs.user && cliArgs.pass && cliArgs.user.trim() && cliArgs.pass.trim()) {
    console.log('[认证] 使用 CLI 参数中的 MQTT 凭据');
    const valid = await verifyMqttCredentials(cliArgs.user, cliArgs.pass);
    if (!valid) {
      console.error('[认证] CLI 参数验证失败，服务退出');
      process.exit(1);
    }
    console.log('[认证] CLI 参数验证成功，服务启动');
    return { username: cliArgs.user, password: cliArgs.pass };
  }

  // 第2优先：PM2 环境变量（ecosystem.config.js 中定义）
  const pm2User = process.env.MQTT_USERNAME;
  const pm2Pass = process.env.MQTT_PASSWORD;
  if (pm2User && pm2Pass && pm2User.trim() && pm2Pass.trim()) {
    console.log('[认证] 使用 PM2 环境变量中的 MQTT 凭据');
    return { username: pm2User, password: pm2Pass };
  }

  // 第3优先：.env
  const envUser = process.env.MQTT_USERNAME;
  const envPass = process.env.MQTT_PASSWORD;
  if (envUser && envPass && envUser.trim() && envPass.trim()) {
    console.log('[认证] .env 中已配置 MQTT 凭据，服务直接启动');
    return { username: envUser, password: envPass };
  }

  // 第4：交互式输入（仅终端模式）
  // ...交互式输入逻辑不变...PM2 下 stdin 为空会卡住）
  if (!process.stdin.isTTY) {
    console.error('[认证] 错误: 未配置 MQTT 凭据且无终端交互（PM2 模式检测），请使用以下方式之一：');
    console.error('[认证]   1. 在 .env 中配置 MQTT_USERNAME 和 MQTT_PASSWORD');
    console.error('[认证]   2. PM2 环境变量：在 ecosystem.config.js 的 env 中设置 MQTT_USERNAME 和 MQTT_PASSWORD');
    console.error('[认证]   3. CLI 参数：node server-control-tcp.js --mqtt-user <用户名> --mqtt-pass <密码>');
    process.exit(1);
  }

  console.log('[认证] .env 未配置 MQTT_USERNAME/MQTT_PASSWORD，请输入用户名和密码');

  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  const ask = (q) => new Promise((r) => rl.question(q, r));

  let username = '';
  let password = '';

  try {
    username = await ask('用户名: ');
    password = await ask('密码: ');

    if (!username || !password || !username.trim() || !password.trim()) {
      console.error('[认证] 用户名或密码不能为空，服务退出');
      process.exit(1);
    }

    console.log('[认证] 正在验证凭据...');
    const valid = await verifyMqttCredentials(username, password);
    if (!valid) {
      console.error('[认证] 验证失败，用户名或密码错误，服务退出');
      process.exit(1);
    }

    console.log('[认证] 验证成功，服务启动');
    return { username, password };
  } finally {
    rl.close();
  }
}

async function verifyMqttCredentials(username, password) {
  return new Promise((resolve) => {
    const client = mqtt.connect(MQTT_INTERNAL_SERVER, {
      username, password,
      clientId: 'auth_startup_' + Math.random().toString(16).substr(2, 8),
      clean: true, connectTimeout: 5000
    });
    const timeout = setTimeout(() => { client.end(); resolve(false); }, 5000);
    client.on('connect', () => { clearTimeout(timeout); client.end(); resolve(true); });
    client.on('error', () => { clearTimeout(timeout); client.end(); resolve(false); });
  });
}

// 启动时同步等待凭据初始化（require 阻塞，直到凭据就绪）
let MQTT_USERNAME = '';
let MQTT_PASSWORD = '';
let credResolve = null;
const credPromise = initMqttCredentials().then((cred) => {
  MQTT_USERNAME = cred.username;
  MQTT_PASSWORD = cred.password;
  if (credResolve) credResolve();
  return cred;
});

// 外部获取凭据时：如果已就绪直接返回，否则等待
function getMqttCredentials() {
  return { username: MQTT_USERNAME, password: MQTT_PASSWORD };
}

async function waitForCredentials() {
  if (MQTT_USERNAME) return;
  await credPromise;
}

// ===== Token管理（进程内） =====
const authTokens = new Map();
const TOKEN_EXPIRY = 2 * 60 * 60 * 1000;

function generateToken() {
  return crypto.randomBytes(32).toString('hex');
}

function validateToken(token) {
  const data = authTokens.get(token);
  if (!data || Date.now() > data.expires) {
    if (data) authTokens.delete(token);
    return null;
  }
  return data.username;
}

setInterval(() => {
  const now = Date.now();
  for (const [token, data] of authTokens) {
    if (now > data.expires) authTokens.delete(token);
  }
}, 10 * 60 * 1000);

// ===== 认证中间件 =====
function authMiddleware(req, res, next) {
  if (req.method === 'OPTIONS') return next();
  const authHeader = req.headers.authorization;
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return res.status(401).json({ code: 401, msg: '未认证，请先登录' });
  }
  const username = validateToken(authHeader.slice(7));
  if (!username) {
    return res.status(401).json({ code: 401, msg: '认证已过期，请重新登录' });
  }
  req.authUser = username;
  next();
}

// ===== 检测.env凭据（GET /api/auth/config） =====
async function getEnvAuthConfig() {
  const envUser = process.env.MQTT_USERNAME;
  const envPass = process.env.MQTT_PASSWORD;
  const hasCredentials = !!(envUser && envPass && envUser.trim() && envPass.trim());

  if (!hasCredentials) {
    return { hasCredentials: false, requireAuth: true, autoAuthSuccess: false, username: null };
  }

  console.log('[认证] 检测环境变量凭据...');
  return new Promise((resolve) => {
    const client = mqtt.connect(MQTT_INTERNAL_SERVER, {
      username: envUser, password: envPass,
      clientId: 'auth_env_' + Math.random().toString(16).substr(2, 8),
      clean: true, connectTimeout: 3000
    });
    const timeout = setTimeout(() => {
      client.end();
      console.log('[认证] 环境变量凭据认证超时');
      resolve({ hasCredentials: true, requireAuth: true, autoAuthSuccess: false, username: envUser });
    }, 5000);
    client.on('connect', () => {
      clearTimeout(timeout); client.end();
      const token = generateToken();
      authTokens.set(token, { username: envUser, expires: Date.now() + TOKEN_EXPIRY });
      console.log('[认证] 环境变量凭据认证成功，自动签发Token');
      resolve({ hasCredentials: true, requireAuth: false, autoAuthSuccess: true, username: envUser, token });
    });
    client.on('error', (err) => {
      clearTimeout(timeout); client.end();
      console.log('[认证] 环境变量凭据认证失败:', err.message);
      resolve({ hasCredentials: true, requireAuth: true, autoAuthSuccess: false, username: envUser });
    });
  });
}

// ===== 用户登录（POST /api/auth） =====
async function userLogin(username, password) {
  console.log('[认证] 用户', username, '尝试登录...');
  return new Promise((resolve) => {
    const client = mqtt.connect(MQTT_INTERNAL_SERVER, {
      username, password,
      clientId: 'auth_login_' + Math.random().toString(16).substr(2, 8),
      clean: true, connectTimeout: 3000
    });
    const timeout = setTimeout(() => {
      client.end();
      console.log('[认证] 用户', username, '认证超时');
      resolve({ code: 408, data: null, msg: '认证超时' });
    }, 5000);
    client.on('connect', () => {
      clearTimeout(timeout); client.end();
      const token = generateToken();
      authTokens.set(token, { username, expires: Date.now() + TOKEN_EXPIRY });
      console.log('[认证] 用户', username, '认证成功，Token已签发');
      resolve({ code: 200, data: { token }, msg: '认证成功' });
    });
    client.on('error', () => {
      clearTimeout(timeout); client.end();
      console.log('[认证] 用户', username, '认证失败');
      resolve({ code: 401, data: null, msg: '认证失败：用户名或密码错误' });
    });
  });
}

// ===== 一键挂载认证路由 =====
const express = require('express');
function createAuthRoutes() {
  const router = express.Router();

  router.get('/api/auth/config', async (req, res) => {
    try {
      const result = await getEnvAuthConfig();
      res.json({ code: 200, ...result });
    } catch (e) {
      res.json({ code: 200, hasCredentials: false, requireAuth: true, autoAuthSuccess: false, username: null });
    }
  });

  router.post('/api/auth', async (req, res) => {
    try {
      const { username, password } = req.body;
      if (!username || !password) {
        return res.status(400).json({ code: 400, msg: '请输入用户名和密码' });
      }
      const result = await userLogin(username, password);
      res.status(result.code === 200 ? 200 : result.code).json(result);
    } catch (error) {
      console.error('[认证] 登录接口错误:', error);
      res.status(500).json({ code: 500, msg: '服务器内部错误' });
    }
  });

  return router;
}

module.exports = {
  authMiddleware,
  getEnvAuthConfig,
  userLogin,
  createAuthRoutes,
  getMqttCredentials,
  MQTT_USERNAME,
  MQTT_PASSWORD,
  MQTT_INTERNAL_SERVER
};