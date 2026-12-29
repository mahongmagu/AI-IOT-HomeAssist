// ports.js — 服务端口统一从 .env 读取
// 缺失或非法时启动即报错退出，禁止在 server-*.js 中硬编码回退端口。
// 注意：调用方需先 require('dotenv').config({ path: __dirname + '/.env' }) 加载 .env 再使用本模块。

'use strict';

function readRequiredPort(envName) {
  const raw = process.env[envName];
  const value = parseInt(raw, 10);
  if (!Number.isInteger(value) || value <= 0 || value > 65535) {
    throw new Error(
      '[端口配置] ' + envName + ' 缺失或非法（当前值: ' + JSON.stringify(raw) + '）。' +
      '请在服务端 .env 中配置，例如：' + envName + '=3002'
    );
  }
  return value;
}

module.exports = { readRequiredPort };
