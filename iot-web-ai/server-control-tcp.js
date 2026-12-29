// server-control-tcp.js - V11 TCP控制指令服务（内网）
require('dotenv').config({ path: __dirname + '/.env' });
const express = require('express');
const mqtt = require('mqtt');
const cors = require('cors');
const path = require('path');
const rateLimit = require('express-rate-limit');
const { ChatOllama } = require('@langchain/ollama');
const DataManager = require('./data-manager');
const fs = require('fs');
const http = require('http');
const auth = require('./auth');
const { readRequiredPort } = require('./ports');
let configServiceToken = null;


const app = express();
const dataManager = new DataManager('./devices.json');

// 端口强制从 .env 读取，缺失/非法时启动报错（ports.js），禁止硬编码回退
const CONFIG_SERVICE_PORT = readRequiredPort('CONFIG_SERVICE_PORT');
const WS_PORT = readRequiredPort('WS_PORT');

// 为所有日志添加时间戳
const originalConsoleLog = console.log.bind(console);
const originalConsoleWarn = console.warn.bind(console);
const originalConsoleError = console.error.bind(console);
function logWithTimestamp(logger, args) {
  const prefix = `[${new Date().toLocaleString('zh-CN')}]`;
  logger(prefix, ...args);
}
console.log = (...args) => logWithTimestamp(originalConsoleLog, args);
console.warn = (...args) => logWithTimestamp(originalConsoleWarn, args);
console.error = (...args) => logWithTimestamp(originalConsoleError, args);

// 定时任务持久化配置
const SCHEDULES_FILE = './data/schedules.json';

// 确保数据目录存在
function ensureDataDir() {
  const dir = path.dirname(SCHEDULES_FILE);
  if (!fs.existsSync(dir)) {
    fs.mkdirSync(dir, { recursive: true });
    console.log(`[定时任务] 创建数据目录: ${dir}`);
  }
}

// 读取定时任务文件
function loadSchedules() {
  ensureDataDir();
  if (!fs.existsSync(SCHEDULES_FILE)) {
    return {};
  }
  try {
    const data = fs.readFileSync(SCHEDULES_FILE, 'utf8');
    return JSON.parse(data);
  } catch (error) {
    console.error('[定时任务] 读取任务文件失败:', error.message);
    return {};
  }
}

// 保存定时任务文件
function saveSchedules(schedules) {
  ensureDataDir();
  try {
    fs.writeFileSync(SCHEDULES_FILE, JSON.stringify(schedules, null, 2));
    console.log('[定时任务] 任务已保存到文件');
    // 任务发生任何变更（AI创建/手动增删改/启停/执行）后实时通知所有在线前端
    broadcastScheduleUpdate();
  } catch (error) {
    console.error('[定时任务] 保存任务文件失败:', error.message);
  }
}

// 定时任务变更通知主题：server-status-ws 订阅后经 WebSocket 推送给所有前端
const SCHEDULE_UPDATE_TOPIC = 'iot/system/schedule-update';

// 通过内网MQTT广播定时任务变更（qos 0 即可，仅作为前端刷新信号）
function broadcastScheduleUpdate() {
  if (!mqttConnected) {
    console.log('[定时任务] MQTT未连接，跳过变更广播');
    return;
  }
  client.publish(SCHEDULE_UPDATE_TOPIC, JSON.stringify({ type: 'schedule-update', timestamp: Date.now() }), { qos: 0 }, (err) => {
    if (err) {
      console.error('[定时任务] 变更广播发送失败:', err);
    } else {
      console.log(`[定时任务] 变更广播已发送: ${SCHEDULE_UPDATE_TOPIC}`);
    }
  });
}

// ===== 中文时间解析支持 =====
function chineseToNumber(ch) {
  if (!ch) return null;
  if (/^\d+$/.test(ch)) return parseInt(ch, 10);
  
  const chineseDigits = {'零':0, '一':1, '二':2, '两':2, '三':3, '四':4, '五':5, '六':6, '七':7, '八':8, '九':9};
  
  // 简单映射表
  const simpleMap = { '十':10, '十一':11, '十二':12, '十三':13, '十四':14, '十五':15, '十六':16, '十七':17, '十八':18, '十九':19, '二十':20, '三十':30 };
  if (simpleMap[ch] !== undefined) return simpleMap[ch];
  
  // 处理复合数字: 二十、三十、四十、五十二等
  let result = 0;
  let temp = 0;
  
  for (const char of ch) {
    if (char === '十') {
      result += temp * 10 || 10;
      temp = 0;
    } else {
      temp = chineseDigits[char] || 0;
    }
  }
  result += temp;
  return result > 0 ? result : null;
}

/**
 * 从用户输入中提取相对时间（如 "5分钟"、"二十分钟"、"半小时"）
 * @param {string} text - 用户输入的文本
 * @returns {string|null} - 相对时间字符串，如 "20分钟"、"1小时"，如果无法提取则返回null
 */
function extractRelativeTime(text) {
  // 匹配模式: 时长格式 + 后（App 快速选择，如 "01:00:00后" 表示 1 小时后）
  const durationAfterMatch = text.match(/(\d{1,2}):(\d{2}):(\d{2})\s*后/);
  if (durationAfterMatch) {
    return `${durationAfterMatch[1]}:${durationAfterMatch[2]}:${durationAfterMatch[3]}`;
  }

  // 匹配模式: 阿拉伯数字 + 时间单位 + 后
  // 例如: "5分钟后"、"30秒后"、"1小时后"
  const arabicMatch = text.match(/(\d+)\s*(分钟|分|小时|时|秒)\s*后/);
  if (arabicMatch) {
    const value = parseInt(arabicMatch[1]);
    const unit = arabicMatch[2];
    return `${value}${unit === '分' ? '分钟' : unit === '时' ? '小时' : unit}`;
  }
  
  // 匹配模式: 中文数字 + 时间单位 + 后
  // 例如: "二十分钟后"、"半小时后"、"两小时后"
  const chinesePatterns = [
    /(半)\s*(小时|时|分钟|分|秒)\s*后/,  // 半小时后
    /([零一二两三四五六七八九十]+)\s*(小时|时|分钟|分|秒)\s*后/,  // 二十分钟后、两小时后
    /([零一二两三四五六七八九十]+)\s*(分|秒)\s*后/  // 五秒后
  ];
  
  for (const pattern of chinesePatterns) {
    const match = text.match(pattern);
    if (match) {
      let value;
      const unit = match[2];
      
      if (match[1] === '半') {
        // 半小时 = 30分钟，半小时 = 30分钟
        if (unit === '小时' || unit === '时') {
          return '30分钟';
        } else {
          return null;  // 半分钟等不支持
        }
      }
      
      // 转换中文数字
      value = chineseToNumber(match[1]);
      if (value !== null) {
        const normalizedUnit = unit === '分' ? '分钟' : unit === '时' ? '小时' : unit;
        return `${value}${normalizedUnit}`;
      }
    }
  }
  
  return null;
}

/**
 * 归一化全角时间字符：全角冒号"：" -> ":"，全角数字 -> 半角数字
 * （如用户输入 "晚上7：25开电视"，全角冒号会导致时间解析正则无法命中）
 */
function normalizeFullWidthChars(text) {
  return String(text || '')
    .replace(/：/g, ':')
    .replace(/[０-９]/g, ch => String.fromCharCode(ch.charCodeAt(0) - 0xFEE0));
}

/**
 * 检测文本是否包含定时意图（明确时刻/周期/日期/相对时间）。
 * 用于 /api/ai-advanced 守卫：防止"19:25开电视"这类含时刻的指令被立即执行而非创建定时任务。
 * 高精度设计：仅匹配明确的定时信号，"打开电视"、"开一点灯"等即时指令不会误判。
 */
function containsScheduleIntent(text) {
  const normalized = normalizeFullWidthChars(String(text || ''));
  // 明确的数字时刻：19:25、7:30（含全角冒号，已归一化）
  if (/\d{1,2}\s*:\s*\d{1,2}/.test(normalized)) return true;
  // 阿拉伯数字+点：7点开电视（数字+点几乎必为时刻）
  if (/\d{1,2}\s*点/.test(normalized)) return true;
  // 时间段词+时刻：晚上7点开灯、下午三点半关窗帘、凌晨2:15喂食
  if (/(凌晨|早上|上午|中午|下午|晚上)[^，。,]*?[零一二三四五六七八九十两0-9]{1,3}\s*(点|时|:)/.test(normalized)) return true;
  // 相对时间：5分钟后、半小时后、三十秒后、两小时后
  if (/[0-9零一二两三四五六七八九十半]+\s*(分钟|分|小时|时|秒)\s*后/.test(normalized)) return true;
  // 周期/日期/定时词汇
  if (/(每天|每周|每月|每年|工作日|周一|周二|周三|周四|周五|周六|周日|周末|明天|后天|大后天|定时|提醒|预约)/.test(normalized)) return true;
  return false;
}

function parseTimeOfDay(text) {
  // 归一化全角字符后再解析（如 "晚上7：25" 中的全角冒号）
  text = normalizeFullWidthChars(text);
  // 查找诸如“下午两点半”、“晚上6点10分”、“6:10”等形式
  const meridiemMatch = text.match(/(凌晨|早上|上午|中午|下午|晚上)/);
  const meridiem = meridiemMatch ? meridiemMatch[1] : null;

  // 数字或中文数字小时
  const hourMatch = text.match(/([0-9]{1,2}|[零一二三四五六七八九十两]{1,3})\s*(点|时|:)/);
  let hour = null;
  if (hourMatch) hour = chineseToNumber(hourMatch[1]) || 0;

  // 分钟
  let minute = 0;
  const quarterMatch = text.match(/点(?:钟)?\s*(一|二|两|三)\s*刻/);
  const minuteMatch = text.match(/点(?:钟)?\s*(半|([0-9]{1,2})|([零一二三四五六七八九十]{1,3}))\s*分?/);
  if (quarterMatch) {
    const quarterMap = { '一': 15, '二': 30, '两': 30, '三': 45 };
    minute = quarterMap[quarterMatch[1]] || 0;
  } else if (minuteMatch) {
    if (minuteMatch[1] === '半') minute = 30;
    else if (minuteMatch[2]) minute = parseInt(minuteMatch[2], 10);
    else if (minuteMatch[3]) minute = chineseToNumber(minuteMatch[3]) || 0;
  } else {
    const colonMatch = text.match(/:(\d{1,2})/);
    if (colonMatch) minute = parseInt(colonMatch[1], 10);
  }

  if (hour === null) return null;

  // 根据 meridiem 调整小时（简单规则）
  if (meridiem === '下午') {
    if (hour < 12) hour += 12;
  } else if (meridiem === '晚上') {
    if (hour < 12) hour += 12;
    else if (hour === 12) hour = 24;  // 晚上十二点 = 24:00（午夜）
  } else if (meridiem === '凌晨') {
    if (hour === 12) hour = 0;
  } else if (meridiem === '中午') {
    if (hour < 11) hour += 12;
  }

  return { hour, minute };
}

function getNextOccurrenceForTime(hour, minute, startDate = new Date()) {
  const now = new Date(startDate);
  const target = new Date(now);
  target.setHours(hour, minute, 0, 0);
  if (target.getTime() <= now.getTime()) {
    // 明天
    target.setDate(target.getDate() + 1);
  }
  return target;
}

function parseChineseTimeExpression(text) {
  if (!text || typeof text !== 'string') return null;
  text = text.trim();

  // 完整日期时间字符串（如 "2026-12-01T03:59:00.000Z"）禁止按时刻表达解析：
  // 否则其中的 "T03:59" 会被下方正则误提取为本地时刻03:59，并滚动到次日，
  // 导致正确提交的 ISO 时间被偏移（如本应 11:59 执行变成次日 03:59）。
  // 这类字符串交由调用方按标准 new Date() 解析即可。
  if (/^\d{4}-\d{1,2}-\d{1,2}([T ]|$)/.test(text)) return null;

  // 纯时长格式 "H:MM:SS"（App 快速选择提交，如 "01:00:00" 表示 1 小时后）：
  // 按从现在起的延迟解析，而不是当作凌晨 01:00 的时刻
  const durationMatch = text.match(/^(\d{1,2}):(\d{2}):(\d{2})$/);
  if (durationMatch) {
    const dh = parseInt(durationMatch[1], 10);
    const dm = parseInt(durationMatch[2], 10);
    const ds = parseInt(durationMatch[3], 10);
    if (dh <= 99 && dm <= 59 && ds <= 59) {
      return { type: 'once', time: new Date(Date.now() + (dh * 3600 + dm * 60 + ds) * 1000).toISOString() };
    }
  }

  // 每天 ...
  if (/^每天/.test(text)) {
    const tod = parseTimeOfDay(text);
    if (!tod) return null;
    const next = getNextOccurrenceForTime(tod.hour, tod.minute);
    return { type: 'daily', interval: 86400000, time: next.toISOString(), hour: tod.hour, minute: tod.minute };
  }

  // 每周一三五 或 每周一、三、五
  const weekMatch = text.match(/^每周\s*([一二三四五六日天0-9,、\s]+)/);
  if (weekMatch) {
    const daysPart = weekMatch[1];
    const chars = daysPart.replace(/[、,\s]/g, '').split('');
    const map = { '一':1,'二':2,'三':3,'四':4,'五':5,'六':6,'日':0,'天':0,'0':0,'1':1,'2':2,'3':3,'4':4,'5':5,'6':6,'7':0 };
    const weekdays = [];
    for (const ch of chars) {
      if (map[ch] !== undefined && !weekdays.includes(map[ch])) weekdays.push(map[ch]);
    }
    const tod = parseTimeOfDay(text);
    if (!tod) return null;
    // 计算最近一次匹配的日期
    const now = new Date();
    let found = null;
    for (let i = 0; i < 7; i++) {
      const d = new Date(now);
      d.setDate(d.getDate() + i);
      if (weekdays.includes(d.getDay())) {
        const candidate = new Date(d);
        candidate.setHours(tod.hour, tod.minute, 0, 0);
        if (candidate.getTime() > now.getTime()) { found = candidate; break; }
      }
    }
    if (!found) {
      // 如果本周都过了，就找下周第一个
      for (let i = 1; i <= 7; i++) {
        const d = new Date(now);
        d.setDate(d.getDate() + i);
        if (weekdays.includes(d.getDay())) { found = new Date(d); found.setHours(tod.hour, tod.minute,0,0); break; }
      }
    }
    if (!found) return null;
    return { type: 'weekly', interval: 604800000, time: found.toISOString(), weekdays, hour: tod.hour, minute: tod.minute };
  }

  // 灵活短语：晚上六点十分、下午两点半、6:10、18:10
  const tod = parseTimeOfDay(text);
  if (tod) {
    const next = getNextOccurrenceForTime(tod.hour, tod.minute);
    return { type: 'once', time: next.toISOString() };
  }

  return null;
}

function clearTaskTimersEntry(task) {
  if (!task || !task.timer) return;
  const t = task.timer;
  if (Array.isArray(t)) {
    for (const item of t) {
      if (!item) continue;
      if (item.type === 'timeout') clearTimeout(item.id);
      else if (item.type === 'interval') clearInterval(item.id);
      else {
        try { clearTimeout(item.id || item); } catch (e) {}
        try { clearInterval(item.id || item); } catch (e) {}
      }
    }
  } else if (typeof t === 'object' && t.type) {
    if (t.type === 'timeout') clearTimeout(t.id);
    else if (t.type === 'interval') clearInterval(t.id);
  } else {
    try { clearTimeout(t); } catch (e) {}
    try { clearInterval(t); } catch (e) {}
  }
  delete task.timer;
}


// 自动获取服务器IP
function getServerIP() {
  try {
    const os = require('os');
    const interfaces = os.networkInterfaces();
    for (const name of Object.keys(interfaces)) {
      for (const iface of interfaces[name]) {
        if (iface.family === 'IPv4' && !iface.internal) {
          return iface.address;
        }
      }
    }
  } catch (error) {
    console.warn('无法自动获取服务器IP:', error.message);
  }
  return '127.0.0.1';
}

// 服务器IP配置（优先使用环境变量）
const SERVER_IP = process.env.SERVER_IP || getServerIP();

// 内网MQTT服务器配置
const MQTT_INTERNAL_SERVER = process.env.MQTT_INTERNAL_SERVER || 'mqtt://<your-IP>:1883';
const MQTT_EXTERNAL_WS_SERVER = process.env.MQTT_EXTERNAL_WS_SERVER || `ws://${SERVER_IP}:8083/mqtt`; // EMQX WebSocket端口
const OLLAMA_HOST = process.env.OLLAMA_HOST || 'http://<your-IP>:11434';
const WEB_PORT = readRequiredPort('CONTROL_SERVICE_PORT');
const AI_MODEL = process.env.AI_MODEL || 'qwen2.5:1.5b';

// 请求限制配置
const MAX_REQUEST_BODY_SIZE = process.env.MAX_REQUEST_BODY_SIZE || '10mb';
const CORS_ORIGINS = process.env.CORS_ORIGINS ? process.env.CORS_ORIGNS.split(',') : undefined;

// MQTT主题配置
const MQTT_TOPIC_PREFIX = process.env.MQTT_TOPIC_PREFIX || 'iot/device';
const CTRL_TOPIC_SUFFIX = 'control';  // 控制主题
const STATE_TOPIC_SUFFIX = 'state';   // 状态主题
const TEXTSETTING_TOPIC_SUFFIX = 'textsetting';  // 文本设置主题
const DATASETTING_TOPIC_SUFFIX = 'datasetting';  // 数据设置主题
const HEARTBEAT_TOPIC_SUFFIX = 'heartbeat';   // 心跳主题（lowPower 设备专用，retain 恒为 false）
const MODE_TOPIC_SUFFIX = 'mode';             // 模式上报主题（modeCapable 设备 retained 发布 AUTO/MANUAL，设备为模式真值来源）
const HEARTBEAT_UNIT_TYPE = 'heartbeat';

// MQTT连接选项（已迁移到 createMqttClient() 延迟初始化）

// 验证配置
if (!MQTT_INTERNAL_SERVER.startsWith('mqtt://') && !MQTT_INTERNAL_SERVER.startsWith('mqtts://')) {
  console.warn('内网MQTT服务器地址可能格式不正确，应以mqtt://或mqtts://开头');
}

// 初始化 LangChain Ollama 客户端
const llm = new ChatOllama({
  baseUrl: OLLAMA_HOST,
  model: AI_MODEL,
  temperature: 0.01,
  numPredict: 128
});

// 缓存设备配置和状态
let cachedDevices = {};
let cachedStates = {};

// 设备最后活跃时间记录
let deviceLastActive = {};

// 设备离线标记集合（防止每30秒重复打印离线日志）
const offlineDevices = new Set();

// 从环境变量读取离线检测配置
const OFFLINE_TIMEOUT = parseInt(process.env.OFFLINE_TIMEOUT) || 5 * 60 * 1000; // 默认5分钟
const CHECK_INTERVAL = parseInt(process.env.CHECK_INTERVAL) || 30 * 1000; // 默认30秒
// 低功耗设备超时倍率（唤醒周期×N），默认3倍
const LOW_POWER_TIMEOUT_MULTIPLIER = parseInt(process.env.LOW_POWER_TIMEOUT_MULTIPLIER) || 3;

// 获取设备的离线超时时间
// lowPower设备：3倍唤醒周期（分钟→毫秒），兜底使用OFFLINE_TIMEOUT
// 普通设备：OFFLINE_TIMEOUT
function getOfflineTimeout(unitId) {
  for (const [groupName, groupConfig] of Object.entries(cachedDevices)) {
    if (groupName === 'lastUpdated' || !groupConfig?.units) continue;
    if (groupConfig.lowPower === true) {
      const unit = groupConfig.units.find(u => u.id === unitId);
      if (unit) {
        const wakeupUnit = groupConfig.units.find(u =>
          u.name === '唤醒时间' || u.id.includes('huanxingshijian')
        );
        if (wakeupUnit && wakeupUnit.status) {
          const wakeMinutes = parseInt(wakeupUnit.status) || 5;
          return wakeMinutes * LOW_POWER_TIMEOUT_MULTIPLIER * 60 * 1000;
        }
        return OFFLINE_TIMEOUT * LOW_POWER_TIMEOUT_MULTIPLIER;
      }
    }
  }
  return OFFLINE_TIMEOUT;
}

// 判断某设备组是否包含 heartbeat 单元（离线判定以此为分流依据，向后兼容过渡）
function groupHasHeartbeatUnit(groupConfig) {
  if (!groupConfig || !Array.isArray(groupConfig.units)) return false;
  return groupConfig.units.some(u => u.type === HEARTBEAT_UNIT_TYPE);
}

// 判断单元是否已在设备配置中注册（避免缓存共享命名空间下未知主题的无关值）
function unitIsRegistered(unitId) {
  for (const [groupName, groupConfig] of Object.entries(cachedDevices)) {
    if (groupName === 'lastUpdated' || !groupConfig || !Array.isArray(groupConfig.units)) continue;
    if (groupConfig.units.some(u => u.id === unitId)) return true;
  }
  return false;
}

// 更新设备活跃时间
// 分流规则（过渡兼容）：
//   设备组含 heartbeat 单元 → 只认 heartbeat 类型刷新活跃时间（保留重放有过滤，不会干扰）
//   设备组不含 heartbeat 单元 → 保持 control / state 类型判断（兼容尚未升级心跳的固件）
function updateDeviceActive(unitId) {
  let isTracked = false;
  for (const [groupName, groupConfig] of Object.entries(cachedDevices)) {
    if (groupName === 'lastUpdated' || !groupConfig?.units) continue;
    const unit = groupConfig.units.find(u => u.id === unitId);
    if (unit) {
      if (groupHasHeartbeatUnit(groupConfig)) {
        // 有心跳单元：仅心跳刷新活跃时间
        isTracked = unit.type === HEARTBEAT_UNIT_TYPE;
      } else {
        // 无心跳单元（过渡期）：control / state 类型刷新活跃时间
        isTracked = unit.type === 'control' || unit.type === 'state';
      }
      break;
    }
  }
  if (isTracked) {
    deviceLastActive[unitId] = Date.now();
    if (offlineDevices.has(unitId)) {
      offlineDevices.delete(unitId);
      // 清理超时路径写入的 OFFLINE 状态残留：设备恢复在线后 /api/status 的 states
      // 不应继续暴露 OFFLINE（否则客户端会因残留值持续判定设备组离线）
      if (cachedStates[unitId] === 'OFFLINE') {
        delete cachedStates[unitId];
        console.log(`[STATE] 清理离线残留: ${unitId}`);
      }
      console.log(`设备恢复在线: ${unitId}`);
    }
  }
}

// 检查并更新离线状态
async function checkOfflineDevices() {
  const now = Date.now();

  for (const [unitId, lastActive] of Object.entries(deviceLastActive)) {
    const timeout = getOfflineTimeout(unitId);
    if (now - lastActive > timeout) {
      // 更新缓存状态为OFFLINE，且仅首次判定时打印日志（去重）
      if (cachedStates[unitId] !== 'OFFLINE') {
        cachedStates[unitId] = 'OFFLINE';
      }
      if (!offlineDevices.has(unitId)) {
        offlineDevices.add(unitId);
        console.log(`设备离线: ${unitId}（超时 ${Math.round(timeout/60000)} 分钟无消息）`);
      }
    }
  }
}

// 启动定时检查
setInterval(checkOfflineDevices, CHECK_INTERVAL);
console.log(`设备离线检测已启动 - 普通设备超时: ${OFFLINE_TIMEOUT / 1000}秒, lowPower设备: ${LOW_POWER_TIMEOUT_MULTIPLIER}倍唤醒周期, 检查间隔: ${CHECK_INTERVAL / 1000}秒`);

// 初始化设备活跃时间（含 heartbeat 单元 → 只监控 heartbeat；不含 → 监控 control/state，过渡兼容）
async function initDeviceActiveTime() {
  const devices = await dataManager.getDevices();
  for (const [groupName, groupConfig] of Object.entries(devices)) {
    if (groupName === 'lastUpdated') continue;
    
    if (groupConfig && groupConfig.units) {
      const hasHeartbeat = groupHasHeartbeatUnit(groupConfig);
      for (const unit of groupConfig.units) {
        const isTracked = hasHeartbeat
          ? unit.type === HEARTBEAT_UNIT_TYPE
          : (unit.type === 'control' || unit.type === 'state');
        if (isTracked && !deviceLastActive[unit.id]) {
          deviceLastActive[unit.id] = Date.now();
        }
      }
    }
  }
  console.log('[离线检测] 设备活跃时间初始化完成（心跳优先 / 无心跳回退 control·state）');
}

 initDeviceActiveTime();

// MQTT TCP客户端（内网）- 延迟初始化，等待凭据就绪
let mqttConnected = false;
let client = null;

function createMqttClient() {
  if (client) return client;
  const cred = auth.getMqttCredentials();
  client = mqtt.connect(MQTT_INTERNAL_SERVER, {
    username: cred.username,
    password: cred.password,
    clientId: `iot-control-${Math.random().toString(16).substr(2, 8)}`,
    clean: true,
    connectTimeout: 4000,
    reconnectPeriod: 5000
  });

  client.on('connect', () => {
    console.log('MQTT TCP控制客户端（内网）连接成功');
    mqttConnected = true;
    const stateTopic = `${MQTT_TOPIC_PREFIX}/+/${STATE_TOPIC_SUFFIX}`;
    client.subscribe(stateTopic, { qos: 1 }, (err) => {
      if (err) console.error(`订阅状态主题失败（控制服务）:`, err);
      else console.log(`已订阅状态主题（控制服务）: ${stateTopic}`);
    });
    // 订阅心跳主题（lowPower 设备离线判定信号源）
    const heartbeatTopic = `${MQTT_TOPIC_PREFIX}/+/${HEARTBEAT_TOPIC_SUFFIX}`;
    client.subscribe(heartbeatTopic, { qos: 1 }, (err) => {
      if (err) console.error(`订阅心跳主题失败（控制服务）:`, err);
      else console.log(`已订阅心跳主题（控制服务）: ${heartbeatTopic}`);
    });
    // 订阅设备模式上报主题（modeCapable 单元的 retained 模式快照，设备为模式真值来源，
    // retained 重放可自愈"设备实际模式与 devices.json 失步"）
    const modeTopic = `${MQTT_TOPIC_PREFIX}/+/${MODE_TOPIC_SUFFIX}`;
    client.subscribe(modeTopic, { qos: 1 }, (err) => {
      if (err) console.error(`订阅模式主题失败（控制服务）:`, err);
      else console.log(`已订阅模式主题（控制服务）: ${modeTopic}`);
    });
  });

  client.on('error', (error) => {
    console.error('MQTT TCP控制客户端（内网）错误:', error);
    mqttConnected = false;
  });

  client.on('reconnect', () => {
    console.log('MQTT TCP控制客户端（内网）正在重连...');
  });

  client.on('close', () => {
    console.log('MQTT TCP控制客户端（内网）连接已关闭');
    mqttConnected = false;
  });

  client.on('message', (topic, message, packet) => {
    const topicParts = topic.split('/');
    if (topicParts.length === 4 && topicParts[0] + '/' + topicParts[1] === MQTT_TOPIC_PREFIX) {
      const unitId = topicParts[2];
      const topicType = topicParts[3];

      // 状态主题：无论是否 retained，都解析真实值并写入缓存，供页面/QUERY 即时读取。
      // retained 虽不能代表设备此刻在线（见下方活跃时间过滤），但它承载的是设备最近一次
      // 上报的真实状态值（水位 HIGH/LOW、温度数值、ON/OFF 等），应当被缓存。
      // 仅缓存已在设备配置中注册的单元，避免污染共享命名空间下的未知主题。
      if (topicType === STATE_TOPIC_SUFFIX && unitIsRegistered(unitId)) {
        const value = message.toString();
        if (cachedStates[unitId] !== value) {
          cachedStates[unitId] = value;
          console.log(`[STATE] 更新缓存: ${unitId} = ${value}`);
        }
      }

      // 模式上报主题：设备发布的 retained 模式快照（AUTO/MANUAL），是模式的真值来源。
      // 必须在下方 retained 过滤之前处理：订阅建立时 broker 重放 retained 快照正是
      // 自愈失步的依据。仅在值确实变化时写盘（内部带变更检测）。
      if (topicType === MODE_TOPIC_SUFFIX && unitIsRegistered(unitId)) {
        const modeValue = message.toString();
        if (modeValue === 'AUTO' || modeValue === 'MANUAL') {
          syncModeFromDeviceReport(unitId, modeValue).catch(() => {});
        }
      }

      // 过滤所有 retained 消息：retained 是 broker 历史快照重放，不代表设备此刻在线
      // 一律不刷新活跃时间，从根上杜绝重连重放导致的离线误判（心跳 retain 恒为 false，正常实时消息为非 retained）
      if (packet && packet.retain) {
        console.log(`忽略 retained 重放（不刷新活跃时间）: ${topic}`);
        return;
      }
      updateDeviceActive(unitId);
    }
  });

  return client;
}

// 等凭据就绪后再创建 MQTT 连接（轮询 auth.getMqttCredentials，避免依赖异步导出）
// 注意：调用时机在 app.listen 回调中、loadInitialDevices 完成之后——
// 确保 retained 重放到达时 cachedDevices 已加载，unitIsRegistered 能放行真实值
function connectMqttWhenReady() {
  const cred = auth.getMqttCredentials();
  if (cred && cred.username && cred.password) {
    createMqttClient();
  } else {
    setTimeout(connectMqttWhenReady, 300);
  }
}

// 验证设备命令
function validateDeviceCommand(cmd) {
  if (!cmd) return false;
  const upperCmd = cmd.toString().toUpperCase();
  // AUTO供低功耗DeepSleep设备（如AC01）退出手动模式恢复自动温控
  // MANUAL供手动/自动切换单元（ON/AUTO、AUTO/ON等）进入手动模式、挂起自动流程
  return ['ON', 'OFF', 'QUERY', 'AUTO', 'MANUAL'].includes(upperCmd);
}

// ==================== 模式/状态统一落库（devices.json） ====================
// 所有指令路径（/api/control、/api/control-slot、定时任务执行、AI 自然语言控制、
// 场景自动化等）都经由 sendMqttControl 下发，在此集中同步，杜绝
// "设备已切手动、服务端仍记自动"的失步（2026-11-08 小丑鱼缸水泵自动补水失效的根因）。
// 规则与原 /api/control、/api/control-slot 内联逻辑一致：
//   - modeCapable 单元：MANUAL/ON/OFF → modeManual=true；AUTO → modeManual=false，
//     status 取 autoState（AUTO 时）或指令本身（ON/OFF 时）
//   - 非 modeCapable 单元：仅 ON/OFF 时写 status
// 带变更检测：值未变化不写盘，避免高频周期任务反复落盘。
function syncUnitModeAndStatus(cmd, unitId) {
  const upperCmd = cmd.toString().toUpperCase();
  if (!['MANUAL', 'AUTO', 'ON', 'OFF'].includes(upperCmd)) return;
  (async () => {
    try {
      const devices = await dataManager.getDevices();
      let targetUnit = null;
      for (const group of Object.values(devices)) {
        if (group && Array.isArray(group.units)) {
          const found = group.units.find(u => u.id === unitId);
          if (found) { targetUnit = found; break; }
        }
      }
      if (!targetUnit) return;
      if (targetUnit.modeCapable === true) {
        const toManual = upperCmd !== 'AUTO';
        let newStatus = null;
        if (upperCmd === 'AUTO') {
          newStatus = targetUnit.autoState || 'OFF';
        } else if (upperCmd === 'ON' || upperCmd === 'OFF') {
          newStatus = upperCmd;
        }
        if (!!targetUnit.modeManual === toManual &&
            (newStatus === null || targetUnit.status === newStatus)) return; // 无变化不写盘
        await dataManager.updateUnitMode(unitId, toManual, newStatus);
      } else if (upperCmd === 'ON' || upperCmd === 'OFF') {
        if (targetUnit.status === upperCmd) return; // 无变化不写盘
        await dataManager.updateDeviceStatus(unitId, upperCmd);
      }
    } catch (e) {
      console.error(`[MODE] 指令 ${upperCmd} -> ${unitId} 的 devices.json 同步失败:`, e.message);
    }
  })();
}

// 设备模式上报（iot/device/<unitId>/mode，retained）→ 同步 devices.json。
// 设备是自身模式的唯一真值来源：无论失步如何产生（指令丢失、设备重启恢复 EEPROM、
// 历史遗留），订阅建立时 broker 重放 retained 快照、或设备模式变化时上报，
// 服务端都会自动纠正。带变更检测，无变化不写盘。
async function syncModeFromDeviceReport(unitId, modeValue) {
  try {
    const toManual = modeValue === 'MANUAL';
    const devices = await dataManager.getDevices();
    for (const group of Object.values(devices)) {
      if (!group || !Array.isArray(group.units)) continue;
      const unit = group.units.find(u => u.id === unitId);
      if (!unit) continue;
      if (unit.modeCapable !== true) return; // 非 modeCapable 单元不落库
      if (!!unit.modeManual === toManual) return; // 无变化不写盘
      await dataManager.updateUnitMode(unitId, toManual, null);
      console.log(`[MODE] 设备模式上报同步: ${unitId} -> ${modeValue}`);
      return;
    }
  } catch (e) {
    console.error(`[MODE] 设备模式上报同步失败 (${unitId} -> ${modeValue}):`, e.message);
  }
}

// 通过内网TCP/MQTT发送控制指令
// retain=true用于低功耗DeepSleep设备（离线时间长，指令保留到设备唤醒时接收）
function sendMqttControl(cmd, unitId, retain = false) {
  if (!mqttConnected) {
    console.error('MQTT TCP控制客户端（内网）未连接，无法发送指令');
    return false;
  }

  // 构造控制主题：iot/device/设备单元ID/control
  const topic = `${MQTT_TOPIC_PREFIX}/${unitId}/${CTRL_TOPIC_SUFFIX}`;
  const message = cmd.toUpperCase();

  console.log(`发送MQTT TCP控制指令（内网）到 ${topic}: ${message}${retain ? ' [retained]' : ''}`);

  // 统一落库：所有指令路径（含定时任务执行、AI 控制）都经此函数下发，
  // 在此集中同步 devices.json 的 modeManual/status，保证多端一致
  syncUnitModeAndStatus(message, unitId);

  client.publish(topic, message, {
    qos: 1,        // 至少一次传递
    retain: retain // 低功耗设备保留消息，常在线设备不保留
  }, (err) => {
    if (err) {
      console.error('MQTT TCP控制指令发送失败:', err);
    } else {
      console.log('MQTT TCP控制指令发送成功');
    }
  });
  return true;
}

// 通过内网TCP/MQTT发送文本设置指令
function sendMqttTextSetting(value, unitId) {
  if (!mqttConnected) {
    console.error('MQTT TCP控制客户端（内网）未连接，无法发送指令');
    return false;
  }

  // 构造文本设置主题：iot/device/设备单元ID/textsetting
  const topic = `${MQTT_TOPIC_PREFIX}/${unitId}/${TEXTSETTING_TOPIC_SUFFIX}`;
  const message = value.toString();

  console.log(`发送MQTT TCP文本设置指令（内网）到 ${topic}: ${message}`);
  
  // textsetting 文本设置主题同样需要 retained，理由同 datasetting
  client.publish(topic, message, { 
    qos: 1,
    retain: true
  }, (err) => {
    if (err) {
      console.error('MQTT TCP文本设置指令发送失败:', err);
    } else {
      console.log('MQTT TCP文本设置指令发送成功（retained）');
    }
  });
  return true;
}

// 通过内网TCP/MQTT发送数据设置指令
function sendMqttDataSetting(value, unitId) {
  if (!mqttConnected) {
    console.error('MQTT TCP控制客户端（内网）未连接，无法发送指令');
    return false;
  }

  // 构造数据设置主题：iot/device/设备单元ID/datasetting
  const topic = `${MQTT_TOPIC_PREFIX}/${unitId}/${DATASETTING_TOPIC_SUFFIX}`;
  const message = value.toString();

  console.log(`发送MQTT TCP数据设置指令（内网）到 ${topic}: ${message}`);
  
  // datasetting 参数主题必须 retained：
  // 1. 覆盖 broker 上残留的旧 retained 消息（设备 publishAllParams 会发旧值）
  // 2. 低功耗设备 DeepSleep 唤醒后订阅瞬间即可拿到最新值
  // 3. 常在线设备重启重连也能立即同步最新参数
  client.publish(topic, message, { 
    qos: 1,
    retain: true
  }, (err) => {
    if (err) {
      console.error('MQTT TCP数据设置指令发送失败:', err);
    } else {
      console.log('MQTT TCP数据设置指令发送成功（retained）');
    }
  });
  return true;
}

// 加载初始设备配置
async function loadInitialDevices() {
  try {
    console.log('正在加载初始设备配置...');
    cachedDevices = await dataManager.getDevices();
    
    // 仅补充缓存中缺失的单元，不整体重置：
    // 已由 MQTT retained 重放/实时上报写入的真实值（如水位 HIGH/LOW）必须保留，
    // 配置静态 status 仅作初始兜底，避免"变化才上报"的单元被占位值覆盖
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      if (groupName === 'lastUpdated' || !config?.units) continue;
      for (const unit of config.units) {
        if (cachedStates[unit.id] === undefined) {
          cachedStates[unit.id] = unit.status;
        }
      }
    }
    
    console.log('设备配置已加载完成');
  } catch (error) {
    console.error('加载初始设备配置失败:', error);
    cachedDevices = {};
  }
}

// 监听 devices.json 文件变化（监听目录而非文件，避免rename导致inotify失效）
let configReloadTimer = null;
function watchDevicesFile() {
  try {
    // 监听目录而非文件
    const dirPath = './';
    fs.watch(dirPath, (eventType, filename) => {
      // 过滤掉临时文件（writeData 使用唯一名字：devices.json.tmp-<pid>-<ts>-<rand>）
      if (filename && filename.startsWith('devices.json.tmp')) return;
      
      // 处理change和rename事件（原子写入会触发rename事件）
      if ((eventType === 'change' || eventType === 'rename') && filename === 'devices.json') {
        console.log('检测到 devices.json 文件变化，正在更新缓存...');
        
        // 防抖：如果在50ms内再次触发，则重新计时
        if (configReloadTimer) {
          clearTimeout(configReloadTimer);
        }
        
        configReloadTimer = setTimeout(async () => {
          try {
            cachedDevices = await dataManager.getDevices();
            
            // 仅补充缺失单元，不重置已有缓存：
            // 保留 MQTT 已捕获的实时/retained 真实值（如水位 HIGH/LOW），配置静态值仅兜底新增单元
            for (const [groupName, config] of Object.entries(cachedDevices)) {
              if (config && config.units) {
                for (const unit of config.units) {
                  if (cachedStates[unit.id] === undefined) {
                    cachedStates[unit.id] = unit.status;
                  }
                }
              }
            }
            
            // 重新初始化新设备的活跃时间
            initDeviceActiveTime();
            
            console.log('设备配置缓存更新完成');
          } catch (error) {
            console.error('更新设备配置缓存失败:', error);
          }
        }, 50);
      }
    });
  } catch (error) {
    console.error('无法监听 devices.json 文件:', error);
  }
}

// 速率限制中间件
const limiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 800,
  message: '请求过于频繁，请稍后再试',
  standardHeaders: true,
  legacyHeaders: false,
});
app.use(limiter);

// 配置CORS
const corsOptions = CORS_ORIGINS ? { origin: CORS_ORIGINS } : {};
app.use(cors(corsOptions));

// 配置请求体大小限制
app.use(express.json({ limit: MAX_REQUEST_BODY_SIZE }));
app.use(express.urlencoded({ limit: MAX_REQUEST_BODY_SIZE, extended: true }));

// 敏感资源访问拦截（防止源码、配置、数据文件通过静态服务暴露）
// 拦截: .env、所有.json、所有.js、所有.sh、data/目录、.vscode/目录、node_modules/目录
app.use((req, res, next) => {
  const p = req.path.toLowerCase();
  if (p.endsWith('.env') || p.endsWith('.json') || p.endsWith('.js') ||
      p.endsWith('.sh') || p.startsWith('/data/') ||
      p.startsWith('/.vscode') || p.startsWith('/node_modules')) {
    return res.status(403).type('text/plain').send('Forbidden');
  }
  next();
});

// OTA固件升级路由（控制服务端口3002，固件目录: ./OTA/firmware/<设备组ID>/）
// 注意：必须挂载在 express.static 之前，否则 /ota/.../version、/ota/.../firmware.bin
// 会被下面的静态文件服务(express.static)作为普通文件抢先返回，OTA 路由与日志均不会触发。
app.use(require('./OTA/ota-routes'));

// 提供静态文件（dotfiles设为deny，拒绝.env等隐藏文件的访问）
app.use(express.static(path.join(__dirname, './'), { dotfiles: 'deny' }));

// 场景自动化模块：挂载CRUD路由，并在本进程（控制服务）启动自动评估引擎
// （配置服务3001仅挂载路由；引擎仅在此进程运行，避免双进程重复触发场景动作）
const sceneAutomation = require('./server-auto');
app.use(sceneAutomation.router);
sceneAutomation.startEngine();

// 代理设备管理API到配置服务
// 刷新配置服务Token（重新登录；覆盖Token 2小时过期、以及配置服务进程重启导致内存Token全部失效的场景）
// 重要：Token必须由配置服务(3001)进程签发（存入3001的进程内Map，3001校验时查自己的Map）。
// 本进程 auth.userLogin 签发的Token只存在于本进程Map，3001无法校验（实测恒为401）。
function httpLoginToConfigService(username, password) {
  return new Promise((resolve) => {
    const bodyData = JSON.stringify({ username, password });
    const options = {
      hostname: 'localhost',
      port: CONFIG_SERVICE_PORT,
      path: '/api/auth',
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(bodyData)
      }
    };
    const req = http.request(options, (res) => {
      let body = '';
      res.on('data', (chunk) => {
        body += chunk;
      });
      res.on('end', () => {
        try {
          const result = JSON.parse(body);
          if (res.statusCode === 200 && result.code === 200 && result.data && result.data.token) {
            resolve({ ok: true, token: result.data.token });
          } else {
            resolve({ ok: false, msg: result.msg || ('HTTP ' + res.statusCode) });
          }
        } catch (err) {
          resolve({ ok: false, msg: '响应解析失败: ' + err.message });
        }
      });
    });
    req.on('error', (err) => {
      resolve({ ok: false, msg: err.message });
    });
    req.setTimeout(8000, () => {
      req.destroy(new Error('登录请求超时'));
    });
    req.write(bodyData);
    req.end();
  });
}

async function refreshConfigServiceToken() {
  const cred = auth.getMqttCredentials();
  if (!cred.username || !cred.password) {
    console.warn('[代理] 未配置MQTT凭据，无法获取配置服务Token');
    return false;
  }
  const result = await httpLoginToConfigService(cred.username, cred.password);
  if (result.ok) {
    configServiceToken = result.token;
    console.log('[代理] 配置服务Token已刷新（由配置服务签发）');
    return true;
  }
  console.warn(`[代理] 配置服务Token刷新失败: ${result.msg}`);
  return false;
}

function proxyToConfigService(req, res, isRetry = false) {
  const contentType = req.headers['content-type'] || 'application/json';
  let bodyData = '';

  if (req.body && typeof req.body === 'string') {
    bodyData = req.body;
  } else if (req.body && typeof req.body === 'object') {
    if (contentType.includes('application/x-www-form-urlencoded')) {
      const querystring = require('querystring');
      bodyData = querystring.stringify(req.body);
    } else {
      bodyData = JSON.stringify(req.body);
    }
  }

  const headers = {
    'Content-Type': contentType,
    'Content-Length': Buffer.byteLength(bodyData)
  };

  // proxyToConfigService 函数内，headers 后添加：
if (configServiceToken) {
  headers['Authorization'] = 'Bearer ' + configServiceToken;
}

  const options = {
    hostname: 'localhost',
    port: CONFIG_SERVICE_PORT,
    path: req.url,
    method: req.method,
    headers
  };

  console.log(`[代理] 转发设备管理请求: ${req.method} ${req.path} -> localhost:${CONFIG_SERVICE_PORT}${req.path}`);

  const proxyReq = http.request(options, (proxyRes) => {
    let body = '';
    proxyRes.on('data', (chunk) => {
      body += chunk;
    });
    proxyRes.on('end', async () => {
      // 配置服务返回401（服务Token过期或配置服务重启）时，刷新Token并重试一次
      if (proxyRes.statusCode === 401 && !isRetry) {
        console.warn('[代理] 配置服务返回401，刷新Token后重试');
        const refreshed = await refreshConfigServiceToken();
        if (refreshed) {
          return proxyToConfigService(req, res, true);
        }
      }
      res.statusCode = proxyRes.statusCode || 200;
      for (const [key, value] of Object.entries(proxyRes.headers)) {
        if (key !== 'transfer-encoding') {
          res.setHeader(key, value);
        }
      }
      res.send(body);
    });
  });

  proxyReq.on('error', (err) => {
    console.error(`[代理] 设备管理请求转发失败: ${err.message}`);
    res.status(503).json({
      code: 503,
      data: null,
      msg: '配置服务暂不可用，请稍后重试'
    });
  });

  if (bodyData) {
    proxyReq.write(bodyData);
  }
  proxyReq.end();
}

// 排序端点：必须注册在参数路由之前，避免 reorder 被 :groupName / :unitId 吞掉
app.all('/api/devices/reorder', proxyToConfigService);
app.all('/api/devices/:groupName/units/reorder', proxyToConfigService);

app.all('/api/devices', proxyToConfigService);
app.all('/api/devices/:groupName', proxyToConfigService);
app.all('/api/devices/:groupName/units', proxyToConfigService);
app.all('/api/devices/:groupName/units/:unitId', proxyToConfigService);

// 根路径直接返回 index.html
app.get('/', (req, res) => {
  res.sendFile(path.join(__dirname, 'index.html'));
});

// 接口：手动控制 - 通过TCP/MQTT下发
app.post('/api/control', async (req, res) => {
  try {
    const { cmd, deviceType, deviceId, category, unitId, unitType } = req.body;

    // 输入验证
    if (!validateDeviceCommand(cmd)) {
      return res.status(400).json({
        code: 400,
        msg: '无效的命令，只接受 ON、OFF、QUERY、AUTO 或 MANUAL'
      });
    }

    if (!deviceType || !deviceId || !category || !unitId || !unitType) {
      return res.status(400).json({
        code: 400,
        msg: '缺少必要的设备参数：deviceType, deviceId, category, unitId, unitType'
      });
    }

    // 根据unitType决定通信方式
    if (unitType === 'control') {
      // 控制类型：通过TCP/MQTT下发
      // 查找单元所属设备组，低功耗DeepSleep设备用retained发布（设备唤醒时接收并清除）
      let retain = false;
      try {
        const devices = await dataManager.getDevices();
        for (const group of Object.values(devices)) {
          if (group && Array.isArray(group.units)) {
            const found = group.units.find(u => u.id === unitId);
            if (found) {
              retain = !!group.lowPower;
              break;
            }
          }
        }
      } catch (e) {
        console.error('查询设备组lowPower标记失败，按常在线设备发送:', e.message);
      }

      const success = sendMqttControl(cmd, unitId, retain);
      if (success) {
        // modeManual/status 落库已集中到 sendMqttControl 内的 syncUnitModeAndStatus，此处不再重复
        res.json({ code: 200, msg: `指令 ${cmd.toUpperCase()} 已通过内网TCP下发到 ${unitId} (type: ${unitType}${retain ? ', retained' : ''})` });
      } else {
        res.status(500).json({
          code: 500,
          msg: 'MQTT TCP连接失败，指令未发送'
        });
      }
    } else if (unitType === 'state') {
      // 状态类型：通过WebSocket获取，这里只是模拟返回状态查询
      res.json({ code: 200, msg: `状态查询：${deviceType}/${deviceId}/${category}/${unitId} (type: ${unitType})` });
    } else if (unitType === 'text') {
      // 文本类型：直接返回文本值
      res.json({ code: 200, msg: `文本值查询：${deviceType}/${deviceId}/${category}/${unitId} (type: ${unitType})` });
    } else if (unitType === 'data') {
      // 数据类型：直接返回数值
      res.json({ code: 200, msg: `数值查询：${deviceType}/${deviceId}/${category}/${unitId} (type: ${unitType})` });
    } else {
      res.status(400).json({ 
        code: 400, 
        msg: '无效的单元类型，只接受 control、state、text 或 data' 
      });
    }
  } catch (error) {
    console.error('控制接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      msg: '服务器内部错误' 
    });
  }
});

// 接口：控制单个插槽
app.post('/api/control-slot', async (req, res) => {
  try {
    const { slot, cmd } = req.body;

    // 输入验证
    if (!validateDeviceCommand(cmd)) {
      return res.status(400).json({ 
        code: 400, 
        msg: '无效的命令，只接受 ON 或 OFF' 
      });
    }

    if (!slot) {
      return res.status(400).json({ 
        code: 400, 
        msg: '请指定插槽名称' 
      });
    }

    // 验证插槽是否存在于设备配置中
    const devices = await dataManager.getDevices();
    let slotExists = false;
    let deviceInfo = null;
    
    for (const [groupName, config] of Object.entries(devices)) {
      for (const unit of config.units) {
        if (unit.id === slot) {
          slotExists = true;
          // 提取设备信息
          deviceInfo = {
            deviceType: groupName,
            deviceId: config.id || groupName,
            category: 'relay', // 假设继电器类别
            unitId: unit.id,
            unitType: unit.type || 'control', // 默认为control类型
            // 手动/自动模式字段：modeCapable 单元切换模式时需持久化 modeManual 供多端同步
            modeCapable: unit.modeCapable === true,
            autoState: unit.autoState || 'OFF',
            manualState: unit.manualState || 'OFF'
          };
          break;
        }
      }
      if (slotExists) break;
    }
    
    if (!slotExists) {
      return res.status(400).json({ 
        code: 400, 
        msg: `插槽 ${slot} 不存在于设备配置中` 
      });
    }

    // 心跳单元是系统内部离线信号源，禁止外部控制/查询
    if (deviceInfo.unitType === HEARTBEAT_UNIT_TYPE) {
      return res.status(400).json({
        code: 400,
        msg: `心跳单元 ${slot} 不允许控制`
      });
    }

    // 根据单元类型决定通信方式
    if (deviceInfo.unitType === 'control') {
      // 查找单元所属设备组，低功耗DeepSleep设备用retained发布（设备唤醒时接收并清除）
      let retain = false;
      for (const group of Object.values(devices)) {
        if (group && Array.isArray(group.units) && group.units.some(u => u.id === deviceInfo.unitId)) {
          retain = !!group.lowPower;
          break;
        }
      }
      const success = sendMqttControl(cmd, deviceInfo.unitId, retain);
      if (success) {
        // modeManual/status 落库已集中到 sendMqttControl 内的 syncUnitModeAndStatus，
        // 定时任务执行、AI 控制等所有路径统一生效，此处不再重复
        res.json({ code: 200, msg: `指令 ${cmd.toUpperCase()} 已通过内网TCP下发到插槽 ${slot} (type: ${deviceInfo.unitType}${retain ? ', retained' : ''})` });
      } else {
        res.status(500).json({ 
          code: 500, 
          msg: 'MQTT TCP连接失败，指令未发送' 
        });
      }
    } else if (deviceInfo.unitType === 'state') {
      // 状态类型：发送QUERY指令触发设备上报状态，同时返回当前缓存值
      const success = sendMqttControl(cmd, deviceInfo.unitId);
      
      const currentValue = cachedStates[slot];
      const hasValue = currentValue !== undefined && currentValue !== null;
      const valueType = typeof currentValue;
      
      if (success) {
        res.json({ 
          code: 200, 
          msg: hasValue ? `查询指令已发送，当前缓存值：${currentValue}` : `查询指令已发送，暂无缓存数据`,
          value: hasValue ? currentValue : null,
          valueType: hasValue ? valueType : null
        });
      } else {
        res.json({ 
          code: 200, 
          msg: hasValue ? `MQTT未连接，当前缓存值：${currentValue}` : `MQTT未连接，暂无缓存数据`,
          value: hasValue ? currentValue : null,
          valueType: hasValue ? valueType : null
        });
      }
    } else if (deviceInfo.unitType === 'text') {
      // 文本类型：返回缓存的文本值
      const currentValue = cachedStates[slot];
      const hasValue = currentValue !== undefined && currentValue !== null && currentValue !== '';
      res.json({ 
        code: 200, 
        msg: hasValue ? `文本值查询：插槽 ${slot} 当前值为 ${currentValue}` : `文本值查询：插槽 ${slot} 暂无数据`,
        value: hasValue ? currentValue : '',
        valueType: typeof currentValue
      });
    } else if (deviceInfo.unitType === 'data') {
      // 数据类型：返回缓存的数值
      const currentValue = cachedStates[slot];
      const hasValue = currentValue !== undefined && currentValue !== null;
      res.json({ 
        code: 200, 
        msg: hasValue ? `数值查询：插槽 ${slot} 当前值为 ${currentValue}` : `数值查询：插槽 ${slot} 暂无数据`,
        value: hasValue ? currentValue : null,
        valueType: hasValue ? typeof currentValue : null
      });
    } else {
      res.status(400).json({ 
        code: 400, 
        msg: `无效的单元类型: ${deviceInfo.unitType}` 
      });
    }
  } catch (error) {
    console.error('插槽控制接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      msg: '服务器内部错误' 
    });
  }
});

// 接口：设置文本值
app.post('/api/set-text', async (req, res) => {
  try {
    const { slot, value } = req.body;

    if (!slot || value === undefined || value === null) {
      return res.status(400).json({ 
        code: 400, 
        msg: '缺少必要参数：slot 和 value' 
      });
    }

    // 验证插槽是否存在
    const devices = await dataManager.getDevices();
    let slotExists = false;
    let unitType = 'text';
    
    for (const [groupName, config] of Object.entries(devices)) {
      for (const unit of config.units) {
        if (unit.id === slot) {
          slotExists = true;
          unitType = unit.type || 'text';
          break;
        }
      }
      if (slotExists) break;
    }
    
    if (!slotExists) {
      return res.status(400).json({ 
        code: 400, 
        msg: `插槽 ${slot} 不存在` 
      });
    }

    // 发送MQTT文本设置指令
    const success = sendMqttTextSetting(value, slot);
    if (success) {
      // 更新数据库中的值
      await dataManager.updateDeviceStatus(slot, value);
      res.json({ code: 200, msg: `文本设置成功，目标：插槽 ${slot}，值：${value}` });
    } else {
      res.status(500).json({ 
        code: 500, 
        msg: 'MQTT TCP连接失败，指令未发送' 
      });
    }
  } catch (error) {
    console.error('文本设置接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      msg: '服务器内部错误' 
    });
  }
});

// 接口：设置数值
app.post('/api/set-data', async (req, res) => {
  try {
    const { slot, value } = req.body;

    if (!slot || value === undefined || value === null) {
      return res.status(400).json({ 
        code: 400, 
        msg: '缺少必要参数：slot 和 value' 
      });
    }

    // 验证数值
    const numValue = parseFloat(value);
    if (isNaN(numValue)) {
      return res.status(400).json({ 
        code: 400, 
        msg: 'value必须是数字' 
      });
    }

    // 验证插槽是否存在
    const devices = await dataManager.getDevices();
    let slotExists = false;
    let unitType = 'data';
    
    for (const [groupName, config] of Object.entries(devices)) {
      for (const unit of config.units) {
        if (unit.id === slot) {
          slotExists = true;
          unitType = unit.type || 'data';
          break;
        }
      }
      if (slotExists) break;
    }
    
    if (!slotExists) {
      return res.status(400).json({ 
        code: 400, 
        msg: `插槽 ${slot} 不存在` 
      });
    }

    // 发送MQTT数据设置指令
    const success = sendMqttDataSetting(numValue, slot);
    if (success) {
      // 更新数据库中的值
      await dataManager.updateDeviceStatus(slot, numValue.toString());
      res.json({ code: 200, msg: `数据设置成功，目标：插槽 ${slot}，值：${numValue}` });
    } else {
      res.status(500).json({ 
        code: 500, 
        msg: 'MQTT TCP连接失败，指令未发送' 
      });
    }
  } catch (error) {
    console.error('数据设置接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      msg: '服务器内部错误' 
    });
  }
});

// 接口：获取设备状态（用于前端初始化）
app.get('/api/status', async (req, res) => {
  try {
    const devices = await dataManager.getDevices();
    const now = Date.now();
    
    // 构建在线状态信息
    const onlineStatus = {};
    for (const [unitId, lastActive] of Object.entries(deviceLastActive)) {
      onlineStatus[unitId] = now - lastActive <= getOfflineTimeout(unitId);
    }
    
    res.json({
      code: 200,
      mqttConnected: mqttConnected,
      states: cachedStates,
      online: onlineStatus,  // 新增：设备在线状态
      configs: devices
    });
  } catch (error) {
    console.error('获取设备状态失败:', error);
    res.status(500).json({
      code: 500,
      msg: '获取设备状态失败',
      mqttConnected: false,
      states: {},
      online: {},
      configs: {}
    });
  }
});

// 端口下发：客户端仅需配置服务器地址+CONTROL_SERVICE_PORT(3002)，
// 其余端口（CONFIG_SERVICE_PORT/WS_PORT）均由此自动发现，服务端改端口后客户端无需改配置
function getPortsInfo() {
  return {
    configServicePort: CONFIG_SERVICE_PORT,
    controlServicePort: WEB_PORT,
    wsPort: WS_PORT
  };
}

// 接口：获取设备配置
app.get('/api/config', async (req, res) => {
  try {
    const devices = await dataManager.getDevices();
    const ports = getPortsInfo();
    res.json({
      code: 200,
      configs: devices,
      ports: ports,
      wsPort: ports.wsPort,
      apiBase: '/api'
    });
  } catch (error) {
    console.error('获取设备配置失败:', error);
    const ports = getPortsInfo();
    res.status(500).json({
      code: 500,
      msg: '获取设备配置失败',
      configs: {},
      ports: ports,
      wsPort: ports.wsPort,
      apiBase: '/api'
    });
  }
});

// 获取认证配置接口 - 判断是否需要用户输入凭据，有凭据时自动认证
// 附带下发全部服务端口：客户端仅需配置服务器地址+CONTROL_SERVICE_PORT(3002)，
// CONFIG_SERVICE_PORT/WS_PORT 端口自动发现（公开路由，早于认证可用）
app.get('/api/auth/config', async (req, res) => {
  const result = await auth.getEnvAuthConfig();
  const ports = getPortsInfo();
  res.json({ code: 200, ports: ports, wsPort: ports.wsPort, ...result });
});

// 认证接口 - 通过MQTT服务器验证用户名和密码
app.post('/api/auth', async (req, res) => {
  const { username, password } = req.body;
  if (!username || !password) {
    return res.status(400).json({ code: 400, msg: '请输入用户名和密码' });
  }
  const result = await auth.userLogin(username, password);
  res.status(result.code === 200 ? 200 : result.code).json(result);
});

// AI接口白名单（外部系统调用无需Token），其他/api路由需认证
const PUBLIC_ROUTES = ['/auth', '/auth/config', '/ai', '/ai-schedule', '/ai-advanced'];
app.use('/api', (req, res, next) => {
  console.log('[认证] 请求:', req.method, req.path);
  if (PUBLIC_ROUTES.includes(req.path)) return next();
  auth.authMiddleware(req, res, next);
});

// ========== 定时开关功能 ==========

// 存储定时任务 { taskId: { timer, unitId, cmd, time, interval, name, enabled, createdAt } }
let scheduledTasks = {};

// 从文件加载定时任务
function initSchedules() {
  const savedSchedules = loadSchedules();
  // 先将所有任务加载到内存
  for (const [taskId, task] of Object.entries(savedSchedules)) {
    scheduledTasks[taskId] = { ...task };
  }
  // 然后恢复启用任务的定时器
  for (const [taskId, task] of Object.entries(scheduledTasks)) {
    if (task.enabled !== false && (task.time || task.interval)) {
      restoreTask(taskId, task);
    }
  }
  console.log(`[定时任务] 已从文件恢复 ${Object.keys(savedSchedules).length} 个任务`);
}

// 恢复任务定时器
function restoreTask(taskId, task) {
  if (task.interval) {
    // 周期性任务
    const now = Date.now();
    let delay = task.interval; // 默认立即开始
    
    // 如果是日任务或周任务且有指定时间，计算到下次执行的延迟
    if ((task.interval === 86400000 || task.interval === 604800000) && task.time) {
      const point = parseRecurringTimePoint(task.time);
      const targetTime = point ? point.getTime() : new Date(task.time).getTime();
      if (!isNaN(targetTime)) {
        delay = targetTime - now;
        
        // 如果目标时间已经过去，加上间隔时间
        if (delay < 0) {
          const intervalsToAdd = Math.ceil(-delay / task.interval);
          delay += intervalsToAdd * task.interval;
        }
      }
      // 时间无法解析时保持 delay = interval（下个周期执行），避免 NaN 被当作 0 立即执行
    }
    
    // 如果是周任务并且指定了 weekdays，分别为每个星期几创建独立的定时器（先 timeout 到首次执行，再每周循环）
    if (task.interval === 604800000 && Array.isArray(task.weekdays) && task.weekdays.length > 0 && task.time) {
      const timers = [];
      const nowDate = new Date();
      const todPoint = parseRecurringTimePoint(task.time) || new Date(task.time);
      const hour = todPoint.getHours();
      const minute = todPoint.getMinutes();

      for (const wd of task.weekdays) {
        // 计算下一个该星期几的时间
        let found = null;
        for (let i = 0; i < 7; i++) {
          const d = new Date(nowDate);
          d.setDate(d.getDate() + i);
          if (d.getDay() === wd) {
            const candidate = new Date(d);
            candidate.setHours(hour, minute, 0, 0);
            if (candidate.getTime() > nowDate.getTime()) { found = candidate; break; }
          }
        }
        if (!found) {
          for (let i = 1; i <= 7; i++) {
            const d = new Date(nowDate);
            d.setDate(d.getDate() + i);
            if (d.getDay() === wd) { found = new Date(d); found.setHours(hour, minute, 0, 0); break; }
          }
        }

        if (!found) continue;

        // 首次 timeout
        const startDelay = found.getTime() - Date.now();
        const startTimer = setTimeout(() => {
          console.log(`[周任务] 执行 ${taskId}(${wd}): ${task.unitId} -> ${task.cmd}`);
          sendMqttControl(task.cmd, task.unitId);

          // 每周循环
          const intervalId = setInterval(() => {
            console.log(`[周任务] 执行 ${taskId}(${wd}): ${task.unitId} -> ${task.cmd}`);
            sendMqttControl(task.cmd, task.unitId);
          }, 604800000);

          timers.push({ type: 'interval', id: intervalId });
        }, startDelay);

        timers.push({ type: 'timeout', id: startTimer });
      }

      scheduledTasks[taskId] = { ...task, timer: timers, recurring: true };
    } else {
      // 先等待到指定时间，然后开始循环执行
      const startTimer = setTimeout(() => {
        // 第一次执行
        const taskType = task.interval === 86400000 ? '日任务' : task.interval === 604800000 ? '周任务' : '周期任务';
        console.log(`[${taskType}] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
        sendMqttControl(task.cmd, task.unitId);
        
        // 创建循环定时器
        const timer = setInterval(() => {
          console.log(`[${taskType}] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
          sendMqttControl(task.cmd, task.unitId);
        }, task.interval);
        
        scheduledTasks[taskId] = { ...task, timer, recurring: true };
      }, delay);
      
      scheduledTasks[taskId] = { ...task, timer: startTimer, recurring: true };
    }
  } else if (task.time) {
    // 一次性任务
    const targetTime = new Date(task.time).getTime();
    const now = Date.now();
    if (targetTime > now) {
      const delay = targetTime - now;
      const timer = setTimeout(() => {
        console.log(`[定时任务] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
        sendMqttControl(task.cmd, task.unitId);
        delete scheduledTasks[taskId];
        saveSchedules(getSchedulesForSave());
      }, delay);
      scheduledTasks[taskId] = { ...task, timer };
    }
  }
}

// 获取待保存的任务数据（移除timer对象）
function getSchedulesForSave() {
  const schedules = {};
  for (const [taskId, task] of Object.entries(scheduledTasks)) {
    const { timer, ...taskData } = task;
    schedules[taskId] = taskData;
  }
  return schedules;
}

// 设置定时任务
app.post('/api/schedule', async (req, res) => {
  try {
    console.log('[定时任务] 收到创建请求:', JSON.stringify(req.body));
    const { id, name, unitId, cmd, time, recurring, weekdays, interval } = req.body;
    
    // 时区转换：如果是每日/每周任务，将本地时间转换为UTC时间存储
    let processedTime = time;
    if (typeof time === 'string' && time.includes(':') && (recurring === 'daily' || recurring === 'weekly' || interval === 86400000 || interval === 604800000)) {
      const [hours, minutes] = time.split(':').map(Number);
      const now = new Date();
      const localTime = new Date(now.getFullYear(), now.getMonth(), now.getDate(), hours, minutes, 0, 0);
      if (!isNaN(localTime.getTime())) {
        // ✅ 正确：直接 toISOString()（localTime 已是本地时刻对应的绝对时间，
        // 额外加 getTimezoneOffset() 会造成时区双重偏移）
        processedTime = localTime.toISOString();
    } else {
        processedTime = time;
      }
    }

    // 验证参数
    if (!unitId || !cmd || !processedTime) {
      return res.status(400).json({ code: 400, msg: '缺少必要参数: unitId, cmd, time' });
    }
    
    // 验证命令
    if (!['ON', 'OFF'].includes(cmd.toUpperCase())) {
      return res.status(400).json({ code: 400, msg: '无效的命令，只能是 ON 或 OFF' });
    }

    
    // 解析时间（支持数字、ISO、以及中文自然语言表达）
    let delay;
    const timeType = typeof time;

    if (timeType === 'number') {
      // 毫秒数
      delay = time;
    } else if (timeType === 'string') {
      // 先尝试解析中文时间表达式
      const parsed = parseChineseTimeExpression(time);
      if (parsed) {
        if (parsed.type === 'once') {
          const target = new Date(parsed.time).getTime();
          const now = Date.now();
          delay = target - now;
          if (delay < 0) return res.status(400).json({ code: 400, msg: '定时时间必须在未来' });
        } else if (parsed.type === 'daily' || parsed.type === 'weekly') {
          // 创建周期性任务（交给 restoreTask 恢复定时器）
          const taskId = id || `schedule-${Date.now()}`;
          if (scheduledTasks[taskId]) {
            return res.status(400).json({ code: 400, msg: '任务ID已存在' });
          }
          scheduledTasks[taskId] = {
            id: taskId,
            name: name || `定时任务-${taskId}`,
            unitId,
            cmd: cmd.toUpperCase(),
            interval: parsed.interval,
            time: parsed.time,
            weekdays: parsed.weekdays || undefined,
            enabled: true,
            createdAt: new Date().toISOString(),
            recurring: true
          };
          // 持久化并恢复
          saveSchedules(getSchedulesForSave());
          restoreTask(taskId, scheduledTasks[taskId]);
          return res.json({ code: 200, msg: '周期性定时任务已设置', taskId, scheduledAt: parsed.time });
        }
      }

      // 否则尝试解析为标准日期/时间或秒数
      const parsedTime = new Date(time);
      if (isNaN(parsedTime.getTime())) {
        // 尝试解析为秒数
        const seconds = parseFloat(time);
        if (!isNaN(seconds)) {
          delay = seconds * 1000;
        } else {
          return res.status(400).json({ code: 400, msg: '无效的时间格式' });
        }
      } else {
        // 计算距离目标时间的毫秒数
        const now = Date.now();
        delay = parsedTime.getTime() - now;
        if (delay < 0) {
          return res.status(400).json({ code: 400, msg: '定时时间必须在未来' });
        }
      }
    } else {
      return res.status(400).json({ code: 400, msg: '无效的时间格式' });
    }
    
    // 使用用户指定的ID或生成新ID
    const taskId = id || `schedule-${Date.now()}`;
    
    // 检查ID是否已存在
    if (scheduledTasks[taskId]) {
      return res.status(400).json({ code: 400, msg: '任务ID已存在' });
    }
    
    // 创建定时任务
    const timer = setTimeout(() => {
      // 执行定时任务
      console.log(`[定时任务] 执行 ${taskId}: ${unitId} -> ${cmd}`);
      sendMqttControl(cmd.toUpperCase(), unitId);
      
      // 从任务列表中移除已执行的任务
      delete scheduledTasks[taskId];
      saveSchedules(getSchedulesForSave());
    }, delay);
    
    // 保存任务信息
    scheduledTasks[taskId] = {
      timer,
      id: taskId,
      name: name || `定时任务-${taskId}`,
      unitId,
      cmd: cmd.toUpperCase(),
      time: new Date(Date.now() + delay).toISOString(),
      enabled: true,
      createdAt: new Date().toISOString()
    };
    
    // 保存到文件
    saveSchedules(getSchedulesForSave());
    
    console.log(`[定时任务] 已创建 ${taskId}: unitId=${unitId}, cmd=${cmd}, time=${scheduledTasks[taskId].time}`);
    console.log(`[定时任务] 当前任务列表:`, JSON.stringify(Object.keys(scheduledTasks)));
    
    res.json({
      code: 200,
      msg: '定时任务已设置',
      taskId,
      scheduledAt: scheduledTasks[taskId].time
    });
  } catch (error) {
    console.error('设置定时任务失败:', error);
    res.status(500).json({ code: 500, msg: '设置定时任务失败' });
  }
});

// 获取所有定时任务
app.get('/api/schedule', (req, res) => {
  // 转换任务信息（移除timer对象）
  const tasks = {};
  for (const [taskId, task] of Object.entries(scheduledTasks)) {
    const { timer, ...taskData } = task;
    tasks[taskId] = taskData;
  }
  
  res.json({
    code: 200,
    schedules: tasks
  });
});

// 获取所有定时任务（列表格式）
app.get('/api/schedule/list', (req, res) => {
  const schedules = [];
  for (const [taskId, task] of Object.entries(scheduledTasks)) {
    const { timer, ...taskData } = task;
    schedules.push({ id: taskId, ...taskData });
  }
  
  res.json({
    code: 200,
    schedules
  });
});

// 更新定时任务
app.put('/api/schedule/:taskId', async (req, res) => {
  try {
    const { taskId } = req.params;
    const { unitId, cmd, time, recurring, weekdays, interval } = req.body;
    
    if (!scheduledTasks[taskId]) {
      return res.status(404).json({ code: 404, msg: '定时任务不存在' });
    }
    
    // 时区转换：如果是每日/每周任务，将本地时间转换为UTC时间存储
    let processedTime = time;
    if (typeof time === 'string' && time.includes(':') && (recurring === 'daily' || recurring === 'weekly' || interval === 86400000 || interval === 604800000)) {
      const [hours, minutes] = time.split(':').map(Number);
      const now = new Date();
      const localTime = new Date(now.getFullYear(), now.getMonth(), now.getDate(), hours, minutes, 0, 0);
      if (!isNaN(localTime.getTime())) {
        // ✅ 正确：直接 toISOString()（localTime 已是本地时刻对应的绝对时间，
        // 额外加 getTimezoneOffset() 会造成时区双重偏移）
        processedTime = localTime.toISOString();
      } else {
        processedTime = time;
      }
    } else {
      processedTime = time; // 其他任务直接使用原时间
    }

    
    // 验证命令
    if (cmd && !['ON', 'OFF'].includes(cmd.toUpperCase())) {
      return res.status(400).json({ code: 400, msg: '无效的命令，只能是 ON 或 OFF' });
    }
    
    // 取消原有的定时器
    clearTaskTimersEntry(scheduledTasks[taskId]);
    
    const task = scheduledTasks[taskId];
    
    
    // 更新命令
    if (cmd) {
      task.cmd = cmd.toUpperCase();
    }

        // 更新星期信息（新增）
    if (weekdays !== undefined) {
      task.weekdays = weekdays;
    }
    
    // 更新 unitId
    if (unitId) {
      task.unitId = unitId;
    }
    
      // 更新时间或间隔
    if (interval) {
      // 周期性任务
      const now = Date.now();
      let initialDelay = 0;
      
      // 如果是日任务或周任务且有指定时间，计算到下次执行的延迟
      if ((interval === 86400000 || interval === 604800000) && processedTime) {
        // 兼容裸"HH:mm"格式；无法解析时按下个周期执行，避免 NaN 被当作 0 立即执行
        const targetPoint = parseRecurringTimePoint(processedTime);
        const targetTime = targetPoint ? targetPoint.getTime() : NaN;
        if (!isNaN(targetTime)) {
          initialDelay = targetTime - now;
          if (initialDelay < 0) {
            const intervalsToAdd = Math.ceil(-initialDelay / interval);
            initialDelay += intervalsToAdd * interval;
          }
        } else {
          initialDelay = interval;
        }
      }
      
      // 先等待到指定时间，然后开始循环执行
      const startTimer = setTimeout(() => {
        const taskType = interval === 86400000 ? '日任务' : interval === 604800000 ? '周任务' : '周期任务';
        console.log(`[${taskType}] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
        sendMqttControl(task.cmd, task.unitId);
        
        const timer = setInterval(() => {
          console.log(`[${taskType}] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
          sendMqttControl(task.cmd, task.unitId);
        }, interval);
        
        task.timer = timer;
      }, initialDelay);
      
      task.timer = startTimer;
      task.interval = interval;
      task.time = processedTime || task.time;  // 更新 time 字段
      task.recurring = true;
    } else if (time) {
      // 支持中文表达的时间（一次性或转换为周期性）
      const parsed = typeof time === 'string' ? parseChineseTimeExpression(time) : null;
      if (parsed) {
        if (parsed.type === 'once') {
          const targetTime = new Date(parsed.time);
          const now = Date.now();
          const delay = targetTime.getTime() - now;
          if (delay < 0) {
            return res.status(400).json({ code: 400, msg: '定时时间必须在未来' });
          }
          const timer = setTimeout(() => {
            console.log(`[定时任务] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
            sendMqttControl(task.cmd, task.unitId);
            delete scheduledTasks[taskId];
            saveSchedules(getSchedulesForSave());
          }, delay);
          task.timer = timer;
          task.time = targetTime.toISOString();
          task.interval = null;
          task.recurring = false;
        } else if (parsed.type === 'daily' || parsed.type === 'weekly') {
          // 转换为周期性任务
          task.interval = parsed.interval;
          task.time = parsed.time;
          if (parsed.weekdays) task.weekdays = parsed.weekdays;
          task.recurring = true;
          // 取消老的计时器（已在上方处理）
          restoreTask(taskId, task);
        }
      } else {
        // 一次性任务（传统 ISO / 时间字符串）
        const targetTime = new Date(processedTime);
        const now = Date.now();
        const delay = targetTime.getTime() - now;
        if (delay < 0) {
          return res.status(400).json({ code: 400, msg: '定时时间必须在未来' });
        }
        const timer = setTimeout(() => {
          console.log(`[定时任务] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
          sendMqttControl(task.cmd, task.unitId);
          delete scheduledTasks[taskId];
          saveSchedules(getSchedulesForSave());
        }, delay);
        task.timer = timer;
        task.time = targetTime.toISOString();
        task.interval = null;
        task.recurring = false;
      }
    }
    
    // 保存到文件
    saveSchedules(getSchedulesForSave());
    
    console.log(`[定时任务] 已更新 ${taskId}: ${task.unitId} -> ${task.cmd}`);
    
    res.json({
      code: 200,
      msg: '定时任务已更新'
    });
  } catch (error) {
    console.error('更新定时任务失败:', error);
    res.status(500).json({ code: 500, msg: '更新定时任务失败' });
  }
});

// 删除定时任务
app.delete('/api/schedule/:taskId', (req, res) => {
  const { taskId } = req.params;
  
  if (!scheduledTasks[taskId]) {
    return res.status(404).json({ code: 404, msg: '定时任务不存在' });
  }
  
  // 取消定时器
  clearTaskTimersEntry(scheduledTasks[taskId]);
  
  // 删除任务
  const task = scheduledTasks[taskId];
  delete scheduledTasks[taskId];
  
  // 保存到文件
  saveSchedules(getSchedulesForSave());
  
  console.log(`[定时任务] 已取消 ${taskId}: ${task.unitId} -> ${task.cmd}`);
  
  res.json({
    code: 200,
    msg: '定时任务已取消'
  });
});

// 启用/禁用定时任务
app.put('/api/schedule/:taskId/enable', (req, res) => {
  const { taskId } = req.params;
  const { enabled } = req.body;
  
  if (!scheduledTasks[taskId]) {
    return res.status(404).json({ code: 404, msg: '定时任务不存在' });
  }
  
  const task = scheduledTasks[taskId];
  
  // 确保 enabled 有默认值
  if (task.enabled === undefined) {
    task.enabled = true;
  }
  
  if (enabled) {
    // 启用任务
    if (task.enabled) {
      return res.status(400).json({ code: 400, msg: '任务已经是启用状态' });
    }
    
    task.enabled = true;
    
    // 重新创建定时器
    if (task.recurring && task.interval) {
      // 周期性任务
      const timer = setInterval(() => {
        console.log(`[周期性任务] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
        sendMqttControl(task.cmd, task.unitId);
      }, task.interval);
      task.timer = timer;
    } else if (task.time) {
      // 一次性任务
      const targetTime = new Date(task.time).getTime();
      const now = Date.now();
      if (targetTime > now) {
        const delay = targetTime - now;
        const timer = setTimeout(() => {
          console.log(`[定时任务] 执行 ${taskId}: ${task.unitId} -> ${task.cmd}`);
          sendMqttControl(task.cmd, task.unitId);
          delete scheduledTasks[taskId];
          saveSchedules(getSchedulesForSave());
        }, delay);
        task.timer = timer;
      }
    }
    
    console.log(`[定时任务] 已启用 ${taskId}`);
  } else {
    // 禁用任务
    if (!task.enabled) {
      return res.status(400).json({ code: 400, msg: '任务已经是禁用状态' });
    }
    
    task.enabled = false;
    
    // 取消定时器
    clearTaskTimersEntry(task);
    
    console.log(`[定时任务] 已禁用 ${taskId}`);
  }
  
  // 保存到文件
  saveSchedules(getSchedulesForSave());
  
  res.json({
    code: 200,
    msg: enabled ? '定时任务已启用' : '定时任务已禁用',
    enabled: task.enabled
  });
});

// 设置周期性定时任务（循环执行）
app.post('/api/schedule/recurring', async (req, res) => {
  try {
    const { id, name, unitId, cmd, interval, time, weekdays } = req.body;
    
    // 验证参数
    if (!unitId || !cmd || !interval) {
      return res.status(400).json({ code: 400, msg: '缺少必要参数: unitId, cmd, interval' });
    }
    
    // 验证命令
    if (!['ON', 'OFF'].includes(cmd.toUpperCase())) {
      return res.status(400).json({ code: 400, msg: '无效的命令，只能是 ON 或 OFF' });
    }
    
    // 验证间隔时间（至少10秒）
    if (interval < 10000) {
      return res.status(400).json({ code: 400, msg: '间隔时间不能小于10秒' });
    }
    
    // 使用用户指定的ID或生成新ID
    const taskId = id || `schedule-${Date.now()}`;
    
    // 检查ID是否已存在
    if (scheduledTasks[taskId]) {
      return res.status(400).json({ code: 400, msg: '任务ID已存在' });
    }
    
    const now = Date.now();
    let initialDelay = 0;
    let firstRunTime = null;
    
    // 如果是日任务或周任务且有指定时间，计算到下次执行的延迟
    if ((interval === 86400000 || interval === 604800000) && time) {
      // 统一走 parseRecurringTimePoint（兼容 ISO 与裸"HH:mm"），杜绝 new Date(裸HH:mm)=NaN 导致立即执行
      const targetPoint = parseRecurringTimePoint(time);
      if (!targetPoint) {
        return res.status(400).json({ code: 400, msg: `无效的时间格式，无法解析执行时间: ${time}` });
      }
      const targetTime = targetPoint.getTime();
      firstRunTime = new Date(targetTime);
      initialDelay = targetTime - now;
      
      // 如果目标时间已经过去，加上间隔时间
      if (initialDelay < 0) {
        const intervalsToAdd = Math.ceil(-initialDelay / interval);
        initialDelay += intervalsToAdd * interval;
        firstRunTime = new Date(now + initialDelay);
      }
    }
    
    // 统一将本地时间转换为UTC时间保存，避免前端/后端格式不一致
    let storedTime = null;
    if (typeof time === 'string' && time.trim().length > 0) {
      const normalizedPoint = parseRecurringTimePoint(time);
      if (normalizedPoint) {
        storedTime = normalizedPoint.toISOString();
      } else {
        storedTime = time;
      }
    }

    // 创建周期性任务
    scheduledTasks[taskId] = {
      timer: null,
      id: taskId,
      name: name || `周期性任务-${taskId}`,
      unitId,
      cmd: cmd.toUpperCase(),
      interval,
      time: storedTime,
      weekdays: Array.isArray(weekdays) && weekdays.length > 0 ? weekdays : undefined,
      enabled: true,
      createdAt: new Date().toISOString(),
      recurring: true
    };

    // 如果是每周任务并且带有 weekdays，则让 restoreTask 处理多个星期几的定时器
    if (interval === 604800000 && Array.isArray(scheduledTasks[taskId].weekdays) && scheduledTasks[taskId].weekdays.length > 0 && scheduledTasks[taskId].time) {
      saveSchedules(getSchedulesForSave());
      restoreTask(taskId, scheduledTasks[taskId]);
    } else {
      // 先等待到指定时间，然后开始循环执行
      const startTimer = setTimeout(() => {
        const taskType = interval === 86400000 ? '日任务' : interval === 604800000 ? '周任务' : '周期任务';
        // 第一次执行
        console.log(`[${taskType}] 执行 ${taskId}: ${unitId} -> ${cmd}`);
        sendMqttControl(cmd.toUpperCase(), unitId);
        
        // 创建循环定时器
        const timer = setInterval(() => {
          console.log(`[${taskType}] 执行 ${taskId}: ${unitId} -> ${cmd}`);
          sendMqttControl(cmd.toUpperCase(), unitId);
        }, interval);
        
        scheduledTasks[taskId].timer = timer;
      }, initialDelay);
      scheduledTasks[taskId].timer = startTimer;
      saveSchedules(getSchedulesForSave());
    }
    console.log(`[周期性任务] 已创建 ${taskId}: ${unitId} 每${interval / 1000}秒执行 ${cmd}`);
    
    res.json({
      code: 200,
      msg: '周期性定时任务已设置',
      taskId,
      interval
    });
  } catch (error) {
    console.error('设置周期性定时任务失败:', error);
    res.status(500).json({ code: 500, msg: '设置周期性定时任务失败' });
  }
});

// 基础AI指令解析（使用LangChain Ollama）
// 解析策略：确定性优先级匹配（见 [AI-RESOLVER-CORE]）优先，LLM 仅作兜底
async function parseCommand(text) {
  // 输入验证
  if (!text || typeof text !== 'string' || text.trim().length === 0) {
    console.log('AI指令解析失败：输入为空');
    return { cmd: 'NULL', slot: null, unitType: null, targets: [] };
  }

  // 限制输入长度
  if (text.length > 200) {
    console.log('AI指令解析失败：输入过长');
    return { cmd: 'NULL', slot: null, unitType: null, targets: [] };
  }

  // 确定性解析优先：与高级AI、AI定时任务共用同一套优先级匹配规则
  const { action, targets } = resolveControlTargets(text);
  if (action !== 'NULL' && targets.length > 0) {
    console.log(`AI指令确定性解析: ${action} -> ${targets.map(t => t.unitName || t.unitId).join(', ')}`);
    return {
      cmd: action,
      slot: targets[0].unitId,
      unitType: 'control',
      targets: targets
    };
  }

  try {
    const prompt = `
你是智能家居指令解析器，识别命令和设备插槽：
- 命令: 打开/关闭 -> ON/OFF
- 当前可用设备: ${getDeviceListForAI().join(', ')}
- 其他 -> NULL

用户指令：${text.trim()}

输出格式（JSON）：
{"cmd": "ON|OFF|NULL", "slot": "具体设备ID|null", "unitType": "control|state|null"}
    `.trim();

    const result = await llm.invoke(prompt);
    const response = result.content.trim();
    
    console.log(`AI解析结果: ${response}`);
    
    try {
      // 尝试解析JSON响应
      const parsed = JSON.parse(response);
      return {
        cmd: parsed.cmd || 'NULL',
        slot: parsed.slot || null,
        unitType: parsed.unitType || 'control', // 默认为control类型
        targets: []
      };
    } catch (e) {
      // 如果不是JSON格式，尝试提取信息
      if (response.includes('ON') || response.includes('offen')) {
        // 简单提取命令
        const cmd = response.includes('ON') ? 'ON' : 'OFF';
        // 简单提取插槽（使用缓存的设备配置）
        for (const [groupName, config] of Object.entries(cachedDevices)) {
          for (let i = 0; i < config.units.length; i++) {
            const unitIndex = i + 1;
            if (response.includes(unitIndex.toString()) || 
                response.toLowerCase().includes(['first', 'second', 'third', 'fourth', 'fifth'][i])) {
              return { cmd, slot: config.units[i].id, unitType: config.units[i].type || 'control', targets: [] };
            }
          }
        }
        return { cmd, slot: null, unitType: 'control', targets: [] };
      } else {
        return { cmd: 'NULL', slot: null, unitType: null, targets: [] };
      }
    }
  } catch (e) {
    console.error('AI调用失败:', e.message);
    return { cmd: 'NULL', slot: null, unitType: null, targets: [] };
  }
}

/**
 * AI高级指令解析函数
 * 解析策略：确定性优先级匹配（见 [AI-RESOLVER-CORE]）优先，LLM 仅作兜底
 */
async function parseAdvancedCommand(text) {
  // 输入验证
  if (!text || typeof text !== 'string' || text.trim().length === 0) {
    console.log('AI指令解析失败：输入为空');
    const suggestions = await generateSuggestions();
    return [{ 
      action: 'NULL', 
      device: '', 
      slot: null, 
      unitType: null,
      error: '没有这个设备或指令不明确，请重新输入指令',
      suggestions: suggestions
    }];
  }

  // 1. 确定性解析优先：位置+设备组+单元 > 设备组+单元 > 位置+单元 > 单元 > 位置+设备组 > 设备组 > 位置
  const { action, targets } = resolveControlTargets(text);
  if (action !== 'NULL' && targets.length > 0) {
    console.log(`AI高级指令确定性解析: ${action} -> ${targets.map(t => `${t.groupDisplayName}/${t.unitName || t.unitId}`).join(', ')}`);
    return targets.map(t => ({
      action: action,
      device: t.groupDisplayName,
      slot: t.unitId,
      unitType: 'control',
      location: t.location || null
    }));
  }

  // 动作不明确时直接返回错误（LLM 也只能执行打开/关闭）
  if (action === 'NULL') {
    const suggestions = await generateSuggestions();
    return [{ 
      action: 'NULL', 
      device: '', 
      slot: null, 
      unitType: null,
      error: '没有这个设备或指令不明确，请重新输入指令',
      suggestions: suggestions
    }];
  }

  // 2. 确定性解析无结果，调用LLM兜底（处理模糊表述，如"空调"匹配"空调一"）
  const onlyFlag = text.includes('只');
  try {
    // 创建详细的设备信息，用于AI理解
    const deviceInfo = [];
    
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      const unitsInfo = config.units.map(unit => 
        `"${unit.name || unit.id}": "${unit.id}" (type: ${unit.type || 'control'}, location: ${config.location || 'unknown'})`
      ).join(', ');
      
      deviceInfo.push(
        `设备组名: "${groupName}", ` +
        `设备显示名: "${config.displayName || config.name}", ` +
        `位置: "${config.location || ''}", ` +
        `控制单元: {${unitsInfo}}`
      );
    }
    
    const deviceDetails = deviceInfo.join('; ');
    
    const prompt = `
你是智能家居控制助手，支持多控制开关设备：

当前系统设备配置:
${deviceDetails}

可执行动作: ["打开", "关闭"]
用户输入：${text.trim()}

输出格式（JSON数组）：
[
  {
    "action": "打开|关闭|NULL",
    "device": "设备显示名或设备组名",
    "slot": "具体设备ID|设备名称|null",
    "unitType": "control|state|null",
    "location": "设备位置（如客厅、卧室等）|null"
  }
]

重要说明：
- 严格按照JSON格式输出，不要包含任何解释文字
- 如果用户指令涉及多个设备，返回多个对象组成的数组
- 如果用户指令不明确，返回一个对象，action为NULL
    `.trim();

    const result = await llm.invoke(prompt);
    const response = result.content.trim();
    
    console.log(`AI高级解析原始响应: ${response}`);
    
    let parsed = JSON.parse(response);
    if (!Array.isArray(parsed)) {
      parsed = [parsed];
    }
    
    // 将LLM返回的提示映射为实际控制单元（同一套优先级与同名冲突规则）
    const results = [];
    const processed = new Set();
    for (const item of parsed) {
      const itemAction = item.action === '打开' ? 'ON' : (item.action === '关闭' ? 'OFF' : null);
      if (!itemAction) continue;
      const hintTargets = resolveFromAiHint(item.device || '', item.slot || null, onlyFlag);
      for (const t of hintTargets) {
        const key = itemAction + '|' + t.unitId;
        if (!processed.has(key)) {
          processed.add(key);
          results.push({
            action: itemAction,
            device: t.groupDisplayName,
            slot: t.unitId,
            unitType: 'control',
            location: t.location || null
          });
        }
      }
    }
    if (results.length > 0) {
      console.log(`AI高级解析结果(LLM兜底):`, results);
      return results;
    }
  } catch (error) {
    console.error('AI高级指令LLM兜底解析失败:', error.message);
  }

  // 3. 均未匹配
  const suggestions = await generateSuggestions();
  return [{ 
    action: 'NULL', 
    device: '', 
    slot: null, 
    unitType: null,
    error: '没有这个设备或指令不明确，请重新输入指令',
    suggestions: suggestions
  }];
}


// ==== [AI-RESOLVER-CORE-START] ====
// ==================== AI目标解析核心（基础AI/高级AI/AI定时任务共用） ====================
// 通用原则：精准匹配，优先级次序：
//   1. 位置+设备组+设备控制单元
//   2. 设备组+设备控制单元
//   3. 位置+设备控制单元
//   4. 设备控制单元（同名单元全部命中，如"打开氧气" -> 所有设备组下名为"氧气"的单元）
//   5. 位置+设备组
//   6. 设备组（组内全部control单元，如"打开小丑鱼缸的全部开关" -> 风扇+水泵+氧气+喂食）
//   7. 位置（该位置下所有设备的control单元）
// 例外1：设备组与其下属控制单元同名时，设备组优先（如"开电视" -> 电视+机顶盒）
// 例外2：指令含"只"字时，控制单元优先于同名设备组（如"只开电视" -> 仅"电视"单元）
// 模糊匹配：组名/单元名支持连续前缀匹配（如"小丑鱼"匹配"小丑鱼缸"、"喂食"匹配"喂食器"），
//   前缀为已知位置名时跳过（避免"客厅"误匹配"客厅灯"）

/**
 * 收集所有设备组下的control类型控制单元候选（附带所属组信息）
 */
function collectControlCandidates() {
  const candidates = [];
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    if (!config || !Array.isArray(config.units)) continue;
    for (const unit of config.units) {
      if (!isControlUnit(unit)) continue;
      candidates.push({
        unitId: unit.id,
        unitName: unit.name || '',
        groupName: groupName,
        groupDisplayName: config.displayName || groupName,
        location: config.location || ''
      });
    }
  }
  return candidates;
}

/**
 * 已知位置集合（设备配置中的位置 + 常用位置词）
 */
function getKnownLocations() {
  const locations = new Set(['客厅', '卧室', '厨房', '书房', '阳台', '主卧', '次卧', '卫生间', '浴室', '走廊', '餐厅', '保姆间']);
  for (const config of Object.values(cachedDevices)) {
    if (config && config.location) locations.add(config.location);
  }
  return Array.from(locations);
}

/**
 * 提取指令中提及的位置列表
 */
function extractMentionedLocations(text) {
  const mentioned = [];
  for (const location of getKnownLocations()) {
    if (location && text.includes(location)) mentioned.push(location);
  }
  return mentioned;
}

/**
 * 名称模糊匹配：完整名出现在文本中，或名称的连续前缀（≥2字）出现在文本中
 * 用于容忍用户简写（如"小丑鱼"匹配组"小丑鱼缸"、"喂食"匹配单元"喂食器"、"空调"匹配"空调一"）
 * 前缀为已知位置名时跳过该前缀（避免"客厅"误匹配单元"客厅灯"）
 * @param {string} text 指令文本
 * @param {string} name 组名/单元名
 * @param {string[]} skipPrefixes 额外跳过的前缀（如单元名匹配时跳过其所属组名的前缀，
 *   避免"鲤鱼缸灯"凭前缀"鲤鱼缸"在"打开鲤鱼缸的氧气"中被误当作单元提及）
 * @returns 匹配到的名称长度（0=不匹配）
 */
function fuzzyNameMatch(text, name, skipPrefixes) {
  if (!name) return 0;
  if (text.includes(name)) return name.length;
  if (name.length < 2) return 0; // 单字名只做精确匹配
  const skip = skipPrefixes || [];
  const knownLocs = getKnownLocations();
  for (let len = name.length - 1; len >= 2; len--) {
    const prefix = name.slice(0, len);
    if (skip.includes(prefix)) continue;
    if (knownLocs.includes(prefix)) continue;
    if (text.includes(prefix)) return len;
  }
  return 0;
}

/**
 * 去除指代"组内全部单元"的量词（如"全部开关"、"所有设备"）及所有格"的"，
 * 避免"打开小丑鱼缸的全部开关"中的"开关"被误当作控制单元名匹配
 */
function stripGroupQuantifiers(text) {
  return text
    .replace(/(全部|所有|全都)(的)?(开关|设备|单元)?/g, '')
    .replace(/的(开关|电源|按钮)$/, '')
    .replace(/的/g, '')
    .trim();
}

/**
 * 按统一优先级解析目标控制单元（纯匹配，不含动作提取与多设备拆分）
 * @param {string} rawText 指令文本
 * @param {boolean} onlyFlag 指令是否含"只"字（例外2开关）
 * @returns {Array<{unitId, unitName, groupName, groupDisplayName, location}>}
 */
function resolveTargetsCore(rawText, onlyFlag) {
  const text = stripGroupQuantifiers(rawText || '');
  if (!text) return [];

  const candidates = collectControlCandidates();
  if (candidates.length === 0) return [];

  const mentionedLocations = extractMentionedLocations(text);

  // 所有组名集合（displayName+groupName），用于判断前缀是否歧义
  const allGroupNames = [];
  for (const c of candidates) {
    for (const name of [c.groupDisplayName, c.groupName]) {
      if (name && !allGroupNames.includes(name)) allGroupNames.push(name);
    }
  }
  // 前缀若同时是其他组名的前缀则视为歧义（如"鲤鱼"同是"鲤鱼缸"和"鲤鱼喂食"的前缀，
  // "关鲤鱼缸"不能凭"鲤鱼"前缀把"鲤鱼喂食"也算作被提及）
  const isAmbiguousGroupPrefix = (prefix, ownNames) => {
    for (const name of allGroupNames) {
      if (ownNames.includes(name)) continue;
      if (name.startsWith(prefix)) return true;
    }
    return false;
  };
  // 组名匹配：完整名精确匹配；前缀模糊须唯一指向本组且非位置词
  const isGroupMentioned = (c) => {
    const own = [c.groupDisplayName, c.groupName].filter(Boolean);
    const knownLocs = getKnownLocations();
    for (const name of own) {
      if (text.includes(name)) return true;
      if (!name || name.length < 2) continue;
      for (let len = name.length - 1; len >= 2; len--) {
        const prefix = name.slice(0, len);
        if (knownLocs.includes(prefix)) continue;
        if (isAmbiguousGroupPrefix(prefix, own)) continue;
        if (text.includes(prefix)) return true;
      }
    }
    return false;
  };
  // 单元名前缀若与所属组名（或其前缀）重叠则跳过（如"鲤鱼缸灯"不能凭"鲤鱼缸"前缀算作单元提及）
  const groupPrefixes = (c) => {
    const prefixes = [];
    for (const name of [c.groupDisplayName, c.groupName]) {
      if (!name) continue;
      for (let len = name.length; len >= 2; len--) prefixes.push(name.slice(0, len));
    }
    return prefixes;
  };
  const isUnitMentioned = (c) => fuzzyNameMatch(text, c.unitName, groupPrefixes(c)) > 0;
  const isLocationMentioned = (c) => !!c.location && mentionedLocations.includes(c.location);
  // 例外1/2判定：控制单元与其所属设备组同名（同名冲突）
  const isNameCollision = (c) => c.unitName === c.groupDisplayName || c.unitName === c.groupName;
  // 同名冲突且指令不含"只"：该单元不参与1~4级匹配，交由设备组级别（5/6级）整组展开
  const unitEligible = (c) => onlyFlag || !isNameCollision(c);

  const dedupe = (arr) => {
    const seen = new Set();
    return arr.filter(c => {
      if (seen.has(c.unitId)) return false;
      seen.add(c.unitId);
      return true;
    });
  };

  // 1. 位置+设备组+设备控制单元
  let matches = candidates.filter(c => unitEligible(c) && isLocationMentioned(c) && isGroupMentioned(c) && isUnitMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  // 2. 设备组+设备控制单元
  matches = candidates.filter(c => unitEligible(c) && isGroupMentioned(c) && isUnitMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  // 3. 位置+设备控制单元
  matches = candidates.filter(c => unitEligible(c) && isLocationMentioned(c) && isUnitMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  // 3.5 同名冲突组展开（例外1）：组名被提及（含前缀模糊）的冲突组整组展开，
  //     先于裸单元名级别，避免其他组的同名单元抢先命中
  //     （如"打开鲤鱼喂食"应展开"鲤鱼喂食"组，而不是命中珊瑚缸/小丑鱼缸下名为"喂食"的单元）
  if (!onlyFlag) {
    const collisionGroupNames = new Set();
    for (const c of candidates) {
      if (isNameCollision(c) && isGroupMentioned(c)) collisionGroupNames.add(c.groupName);
    }
    if (collisionGroupNames.size > 0) {
      matches = candidates.filter(c => collisionGroupNames.has(c.groupName));
      if (matches.length > 0) return dedupe(matches);
    }
  }

  // 4. 设备控制单元（所有同名单元）
  matches = candidates.filter(c => unitEligible(c) && isUnitMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  // 5. 位置+设备组
  matches = candidates.filter(c => isLocationMentioned(c) && isGroupMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  // 6. 设备组（组内全部control单元）
  matches = candidates.filter(c => isGroupMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  // 7. 位置（该位置下所有设备的control单元）
  matches = candidates.filter(c => isLocationMentioned(c));
  if (matches.length > 0) return dedupe(matches);

  return [];
}

/**
 * 多设备指令拆分（按"和"、"与"、"、"等分隔符）
 */
function splitMultiDeviceText(text) {
  const separators = ['和', '与', '、', '，', '以及', '还有'];
  let parts = [text];
  for (const separator of separators) {
    const nextParts = [];
    for (const part of parts) nextParts.push(...part.split(separator));
    parts = nextParts;
  }
  return parts.map(p => p.trim()).filter(p => p.length > 0);
}

/**
 * 指令解析入口：提取动作 + 多设备拆分 + 逐段按统一优先级解析 + 去重
 * @returns {{action: 'ON'|'OFF'|'NULL', targets: Array<{unitId, unitName, groupName, groupDisplayName, location}>}}
 */
function resolveControlTargets(text) {
  const action = extractAction(text);
  if (action === 'NULL') return { action: 'NULL', targets: [] };

  const onlyFlag = typeof text === 'string' && text.includes('只');
  const parts = splitMultiDeviceText(text);

  const targets = [];
  const seen = new Set();
  for (const part of parts) {
    for (const target of resolveTargetsCore(part, onlyFlag)) {
      if (!seen.has(target.unitId)) {
        seen.add(target.unitId);
        targets.push(target);
      }
    }
  }
  return { action, targets };
}

/**
 * 剥离定时指令中的时间表达，避免时间词干扰设备匹配
 */
function stripScheduleWords(text) {
  return normalizeFullWidthChars(text || '')
    .replace(/(凌晨|早上|早晨|上午|中午|下午|晚上|晚间|深夜)/g, '')
    .replace(/(每天|天天|每周[一二三四五六日]|每月|每年|工作日|周末)/g, '')
    .replace(/\d{1,2}:\d{2}/g, '')
    .replace(/\d{1,2}\s*点(半)?/g, '')
    .replace(/[零一二三四五六七八九十]+点(半)?/g, '')
    .replace(/[零一二三四五六七八九十]+\s*分(钟)?/g, '')
    .replace(/\d{1,2}\s*分(钟)?/g, '')
    .replace(/\d+/g, '')
    .replace(/(定时|提醒|预约)/g, '')
    .trim();
}

/**
 * 将LLM返回的设备/单元提示映射为实际控制单元目标（确定性解析无结果时兜底）
 * @param {string} device LLM返回的设备显示名/组名
 * @param {string|null} slot LLM返回的单元ID或单元名
 * @param {boolean} onlyFlag 原始指令是否含"只"字
 */
function resolveFromAiHint(device, slot, onlyFlag) {
  // 1. LLM直接返回有效单元ID
  if (slot && isValidSlotId(slot)) {
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      if (!config || !Array.isArray(config.units)) continue;
      const unit = config.units.find(u => u.id === slot);
      if (unit) {
        return [{
          unitId: unit.id,
          unitName: unit.name || '',
          groupName: groupName,
          groupDisplayName: config.displayName || groupName,
          location: config.location || ''
        }];
      }
    }
  }

  // 2. 以"设备名 单元名"构造合成文本，走同一套优先级解析（同名冲突规则同样生效）
  const slotName = (slot && !isValidSlotId(slot)) ? String(slot) : '';
  const synthetic = [device || '', slotName].filter(Boolean).join(' ').trim();
  if (synthetic) {
    const targets = resolveTargetsCore(synthetic, onlyFlag);
    if (targets.length > 0) return targets;
  }

  // 3. 设备名精确/模糊匹配设备组 -> 组内全部control单元（如"空调"匹配"空调一"）
  if (device) {
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      if (!config || !Array.isArray(config.units)) continue;
      const displayName = config.displayName || groupName;
      const exactMatch = displayName === device || groupName === device;
      const fuzzyMatch = displayName.length > 1 && device.length > 1 &&
        (displayName.includes(device) || device.includes(displayName));
      if (exactMatch || fuzzyMatch) {
        return config.units.filter(isControlUnit).map(unit => ({
          unitId: unit.id,
          unitName: unit.name || '',
          groupName: groupName,
          groupDisplayName: displayName,
          location: config.location || ''
        }));
      }
    }

    // 4. 设备名匹配控制单元名 -> 所有同名单元
    const unitMatches = [];
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      if (!config || !Array.isArray(config.units)) continue;
      for (const unit of config.units) {
        if (isControlUnit(unit) && unit.name &&
          (unit.name === device || unit.name.includes(device) || device.includes(unit.name))) {
          unitMatches.push({
            unitId: unit.id,
            unitName: unit.name,
            groupName: groupName,
            groupDisplayName: config.displayName || groupName,
            location: config.location || ''
          });
        }
      }
    }
    if (unitMatches.length > 0) return unitMatches;
  }

  return [];
}
// ==== [AI-RESOLVER-CORE-END] ====

/**
 * 从文本中提取动作（打开/关闭）
 * "开关"一词同时含"开"和"关"（如"关鲤鱼缸全部开关"），先剥离再判断，
 * 避免动作被"开关"里的"开"字误判为ON
 */
function extractAction(text) {
  const cleaned = String(text || '').replace(/开关/g, '');
  if (cleaned.includes('打开') || cleaned.includes('开')) {
    return 'ON';
  } else if (cleaned.includes('关闭') || cleaned.includes('关')) {
    return 'OFF';
  }
  return 'NULL';
}


/**
 * 生成可能的指令建议
 */
async function generateSuggestions() {
  const suggestions = [];
  
  // 收集所有可用的设备单元和设备组
  const unitNames = new Set();
  const groupNames = new Set();
  const locations = new Set();
  
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    groupNames.add(config.displayName || groupName);
    if (config.location) {
      locations.add(config.location);
    }
    
    for (const unit of config.units) {
      if (unit.name) {
        unitNames.add(unit.name);
      }
    }
  }
  
  // 生成建议指令
  const actions = ['打开', '关闭'];
  
  // 生成不含"只"的建议（先设备组，再单元）
  for (const action of actions) {
    for (const groupName of groupNames) {
      suggestions.push(`${action}${groupName}`);
    }
  }
  
  // 生成含"只"的建议
  for (const action of actions) {
    for (const unitName of unitNames) {
      suggestions.push(`只${action}${unitName}`);
    }
  }
  
  // 生成带位置的建议
  for (const action of actions) {
    for (const location of locations) {
      for (const groupName of groupNames) {
        suggestions.push(`${action}${location}${groupName}`);
      }
      for (const unitName of unitNames) {
        suggestions.push(`只${action}${location}${unitName}`);
      }
    }
  }
  
  // 随机选择一些建议返回
  const shuffled = suggestions.sort(() => 0.5 - Math.random());
  return shuffled.slice(0, 5); // 返回最多5个建议
}




// 处理单个AI解析结果，查找实际的单元ID
function processSingleAiResult(aiResult) {
  console.log(`处理AI解析结果:`, aiResult);
  
  // 优先使用AI返回的slot字段，如果无法找到对应的单元ID，则通过其他方式查找
  if (aiResult.slot) {
    // 如果AI返回的slot是有效的单元ID，直接使用
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      const foundUnit = config.units.find(unit => unit.id === aiResult.slot);
      if (foundUnit) {
        console.log(`AI返回的slot ${aiResult.slot} 是有效的单元ID，直接使用`);
        return {
          ...aiResult,
          slot: aiResult.slot,
          actualSlotId: aiResult.slot,
          deviceGroup: groupName,
          unitType: foundUnit.type || 'control'
        };
      }
    }
    
    // 如果AI返回的slot不是有效的单元ID，尝试通过设备名和单元名查找
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      if (aiResult.device && (config.displayName === aiResult.device || groupName === aiResult.device)) {
        // 在该设备组中查找匹配的单元
        const matchingUnit = config.units.find(unit => 
          unit.name === aiResult.slot || unit.id === aiResult.slot
        );
        if (matchingUnit) {
          console.log(`在设备组 ${groupName} 中找到匹配的单元 ${matchingUnit.id}`);
          return {
            ...aiResult,
            actualSlotId: matchingUnit.id,
            deviceGroup: groupName,
            unitType: matchingUnit.type || 'control'
          };
        }
      }
    }
  }
  
  // 如果仍然找不到，尝试在所有设备中查找
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    for (const unit of config.units) {
      if (unit.name === aiResult.device || unit.id === aiResult.device) {
        console.log(`在所有设备中找到匹配的单元 ${unit.id}`);
        return {
          ...aiResult,
          actualSlotId: unit.id,
          deviceGroup: groupName,
          unitType: unit.type || 'control'
        };
      }
    }
  }
  
  // 如果都找不到，返回原结果
  return {
    ...aiResult,
    actualSlotId: aiResult.slot,
    deviceGroup: null,
    unitType: aiResult.unitType || 'control'
  };
}

// 处理单个AI解析结果，执行实际操作
async function processAiResult(parsed, originalText = '') {
  const processed = processSingleAiResult(parsed);
  
  // 检查原始文本是否包含"只"字
  const containsOnly = originalText && originalText.includes('只');
  
  // 根据动作和设备类型执行相应的操作
  if (processed.action === 'ON' || processed.action === 'OFF') {
    if (processed.actualSlotId) {
      // 查找设备信息
      const devices = await dataManager.getDevices();
      let deviceInfo = null;
      
      for (const [groupName, config] of Object.entries(devices)) {
        for (const unit of config.units) {
          if (unit.id === processed.actualSlotId) {
            deviceInfo = {
              deviceType: groupName,
              deviceId: config.id || groupName,
              category: 'relay',
              unitId: unit.id,
              unitType: unit.type || 'control'
            };
            break;
          }
        }
        if (deviceInfo) break;
      }
      
      if (deviceInfo) {
        if (deviceInfo.unitType === 'control') {
            const success = sendMqttControl(processed.action, deviceInfo.unitId);
            if (success) {
              // 更新数据库中的状态
              await dataManager.updateDeviceStatus(processed.actualSlotId, processed.action);
              return {
                code: 200,
                msg: `AI解析：通过内网TCP执行${processed.action}成功，目标：插槽 ${processed.actualSlotId} (type: ${deviceInfo.unitType})`,
                success: true,
                slot: processed.actualSlotId,
                unitType: deviceInfo.unitType
              };
            } else {
              return {
                code: 500,
                msg: 'MQTT TCP连接失败，指令未发送',
                success: false,
                slot: processed.actualSlotId,
                unitType: deviceInfo.unitType
              };
            }
          } else if (deviceInfo.unitType === 'state') {
            // 状态类型：通过WebSocket获取，这里只是模拟返回状态查询
            return {
              code: 200,
              msg: `AI解析：状态查询${processed.action}成功，目标：插槽 ${processed.actualSlotId} (type: ${deviceInfo.unitType})`,
              success: true,
              slot: processed.actualSlotId,
              unitType: deviceInfo.unitType
            };
          } else if (deviceInfo.unitType === 'text') {
            // 文本类型：返回文本值
            return {
              code: 200,
              msg: `AI解析：文本值查询${processed.action}成功，目标：插槽 ${processed.actualSlotId} (type: ${deviceInfo.unitType})`,
              success: true,
              slot: processed.actualSlotId,
              unitType: deviceInfo.unitType
            };
          } else if (deviceInfo.unitType === 'data') {
            // 数据类型：返回数值
            return {
              code: 200,
              msg: `AI解析：数值查询${processed.action}成功，目标：插槽 ${processed.actualSlotId} (type: ${deviceInfo.unitType})`,
              success: true,
              slot: processed.actualSlotId,
              unitType: deviceInfo.unitType
            };
          } else {
            return {
              code: 400,
              msg: `无效的单元类型: ${deviceInfo.unitType}`,
              success: false,
              slot: processed.actualSlotId,
              unitType: deviceInfo.unitType
            };
          }
      } else {
        return {
          code: 400,
          msg: '无法找到对应设备',
          success: false,
          slot: processed.actualSlotId,
          unitType: processed.unitType
        };
      }
    } else {
      // 如果没有指定具体插槽但指定了设备组，检查是否需要特殊处理
      if (processed.device) {
        const devices = await dataManager.getDevices();
        let matchedUnits = [];
        
        // 遍历设备组寻找匹配的单元
        for (const [groupName, config] of Object.entries(devices)) {
          // 检查设备组名或显示名是否匹配
          if (groupName === processed.device || config.displayName === processed.device) {
            // 检查设备组名称和单元名称是否相同或相近
            let hasSimilarNames = false;
            for (const unit of config.units) {
              if (unit.name && (unit.name.includes(config.displayName || groupName) || 
                  (config.displayName || groupName).includes(unit.name))) {
                hasSimilarNames = true;
                break;
              }
            }
            
            // 如果设备组名称和单元名称相同或相近，且指令包含"只"字
            if (hasSimilarNames && containsOnly) {
              // 提取"只"字后面的关键词
              const match = originalText.match(/只[\s\u4e00-\u9fa5]*([\u4e00-\u9fa5]+)/);
              if (match && match[1]) {
                const keyword = match[1];
                // 只匹配名称中包含关键词的control类型单元
                for (const unit of config.units) {
                  if (isControlUnit(unit) && unit.name && unit.name.includes(keyword)) {
                    matchedUnits.push({
                      deviceType: groupName,
                      deviceId: config.id || groupName,
                      category: 'relay',
                      unitId: unit.id,
                      unitType: unit.type || 'control',
                      unitName: unit.name
                    });
                  }
                }
              }
            } else {
              // 否则控制整个设备组的所有control类型单元
              for (const unit of config.units) {
                if (isControlUnit(unit)) {
                  matchedUnits.push({
                    deviceType: groupName,
                    deviceId: config.id || groupName,
                    category: 'relay',
                    unitId: unit.id,
                    unitType: unit.type || 'control',
                    unitName: unit.name
                  });
                }
              }
            }
            
            break; // 找到设备组后退出外层循环
          }
        }
        
        // 如果找到了匹配的单元，执行批量操作
        if (matchedUnits.length > 0) {
          const results = [];
          
          for (const unit of matchedUnits) {
            const success = sendMqttControl(processed.action, unit.unitId);
            if (success) {
              // 更新数据库中的状态
              await dataManager.updateDeviceStatus(unit.unitId, processed.action);
              results.push({
                code: 200,
                msg: `AI解析：通过内网TCP执行${processed.action}成功，目标：插槽 ${unit.unitId} (type: ${unit.unitType})`,
                success: true,
                slot: unit.unitId,
                unitType: unit.unitType
              });
            } else {
              results.push({
                code: 500,
                msg: 'MQTT TCP连接失败，指令未发送',
                success: false,
                slot: unit.unitId,
                unitType: unit.unitType
              });
            }
          }
          
          return {
            code: 200,
            msg: `AI批量操作完成，共处理 ${matchedUnits.length} 个设备单元`,
            success: true,
            details: results
          };
        }
      }
      
      return {
        code: 400,
        msg: '未指定插槽',
        success: false,
        slot: null,
        unitType: processed.unitType
      };
    }
  } else {
    return {
      code: 400,
      msg: '无法解析指令',
      success: false,
      slot: processed.actualSlotId,
      unitType: processed.unitType
    };
  }
}


// 获取设备列表用于AI解析
function getDeviceListForAI() {
  const deviceList = [];
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    deviceList.push(config.displayName || config.name);
    for (const unit of config.units) {
      deviceList.push(unit.name || unit.id);
    }
  }
  return [...new Set(deviceList)]; // 去重
}

// 接口：AI自然语言控制（基础版）
app.post('/api/ai', async (req, res) => {
  try {
    const { text } = req.body;

    // 输入验证
    if (!text || typeof text !== 'string') {
      return res.status(400).json({ 
        code: 400, 
        cmd: 'NULL', 
        slot: null,
        unitType: null,
        msg: '无效的输入，需要文本内容' 
      });
    }

    console.log(`==================== AI指令请求 ====================`);
    console.log(`用户输入（原始指令）: ${text}`);
    console.log(`-----------------------------------------------------`);

    const { cmd, slot, unitType, targets } = await parseCommand(text);

    // 确定性解析命中多个目标单元时（如"打开氧气"命中多个同名单元），批量执行
    if ((cmd === 'ON' || cmd === 'OFF') && Array.isArray(targets) && targets.length > 1) {
      const batchResults = [];
      for (const target of targets) {
        const success = sendMqttControl(cmd, target.unitId);
        if (success) {
          await dataManager.updateDeviceStatus(target.unitId, cmd);
        }
        batchResults.push({ slot: target.unitId, unitName: target.unitName || target.unitId, success });
      }
      const okResults = batchResults.filter(r => r.success);
      if (okResults.length > 0) {
        return res.json({
          code: 200,
          cmd,
          slot: okResults[0].slot,
          unitType: 'control',
          msg: `AI解析：通过内网TCP执行${cmd}成功，共 ${okResults.length}/${batchResults.length} 个目标：${okResults.map(r => r.unitName).join('、')}`
        });
      }
      return res.status(500).json({ code: 500, cmd: 'NULL', slot: null, unitType: 'control', msg: 'MQTT TCP连接失败，指令未发送' });
    }

    if (cmd === 'ON' || cmd === 'OFF') {
      // 通过TCP/MQTT发送控制指令
      if (slot) {
        // 查找设备信息
        const devices = await dataManager.getDevices();
        let deviceInfo = null;
        
        for (const [groupName, config] of Object.entries(devices)) {
          for (const unit of config.units) {
            if (unit.id === slot) {
              deviceInfo = {
                deviceType: groupName,
                deviceId: config.id || groupName,
                category: 'relay',
                unitId: unit.id,
                unitType: unit.type || 'control' // 默认为control类型
              };
              break;
            }
          }
          if (deviceInfo) break;
        }
        
        if (deviceInfo) {
          if (deviceInfo.unitType === 'control') {
            const success = sendMqttControl(cmd, deviceInfo.unitId);
            if (success) {
              res.json({ code: 200, cmd, slot, unitType: deviceInfo.unitType, msg: `AI解析：通过内网TCP执行${cmd}成功，目标：插槽 ${slot} (type: ${deviceInfo.unitType})` });
            } else {
              res.status(500).json({ 
                code: 500, 
                cmd: 'NULL', 
                slot: null,
                unitType: deviceInfo.unitType,
                msg: 'MQTT TCP连接失败，指令未发送' 
              });
            }
          } else if (deviceInfo.unitType === 'state') {
            // 状态类型：通过WebSocket获取，这里只是模拟返回状态查询
            res.json({ code: 200, cmd, slot, unitType: deviceInfo.unitType, msg: `AI解析：状态查询${cmd}成功，目标：插槽 ${slot} (type: ${deviceInfo.unitType})` });
          } else if (deviceInfo.unitType === 'text') {
            // 文本类型：返回文本值
            res.json({ code: 200, cmd, slot, unitType: deviceInfo.unitType, msg: `AI解析：文本值查询${cmd}成功，目标：插槽 ${slot} (type: ${deviceInfo.unitType})` });
          } else if (deviceInfo.unitType === 'data') {
            // 数据类型：返回数值
            res.json({ code: 200, cmd, slot, unitType: deviceInfo.unitType, msg: `AI解析：数值查询${cmd}成功，目标：插槽 ${slot} (type: ${deviceInfo.unitType})` });
          } else {
            res.status(400).json({ code: 400, cmd: 'NULL', slot: null, unitType: deviceInfo.unitType, msg: '无效的单元类型' });
          }
        } else {
          res.status(400).json({ code: 400, cmd: 'NULL', slot: null, unitType: null, msg: '无法找到对应设备' });
        }
      } else {
        res.status(400).json({ code: 400, cmd: 'NULL', slot: null, unitType: null, msg: '未指定插槽' });
      }
    } else {
      res.status(400).json({ code: 400, cmd: 'NULL', slot: null, unitType: null, msg: '无法解析指令' });
    }
  } catch (error) {
    console.error('AI接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      cmd: 'NULL', 
      slot: null,
      unitType: null,
      msg: '服务器内部错误' 
    });
  }
});

/**
 * 从用户原始输入重新解析绝对时间，验证并修正AI返回的时间
 * （AI可能转换错误，如 "十九点二十五分" 被返回为 21:25）
 */
function correctScheduleTimeFromInput(validated, text) {
  const userTod = parseTimeOfDay(text);
  if (!userTod || userTod.hour > 24 || userTod.minute > 59) {
    return;
  }
  const aiTimeMatch = validated.time.match(/^(\d{1,2}):(\d{2})$/);
  if (!aiTimeMatch || validated.recurring === 'interval') {
    return;
  }
  const aiHour = parseInt(aiTimeMatch[1], 10);
  const aiMinute = parseInt(aiTimeMatch[2], 10);
  if (aiHour !== userTod.hour || aiMinute !== userTod.minute) {
    const corrected = `${String(userTod.hour).padStart(2, '0')}:${String(userTod.minute).padStart(2, '0')}`;
    console.log(`[定时验证] AI时间与用户输入不符，已修正: AI返回 ${validated.time} -> 用户输入 ${corrected}`);
    validated.time = corrected;
  }
}

/**
 * AI定时指令解析函数
 * 支持的指令格式：
 * - "晚上九点打开扫地机" - 一次性定时任务
 * - "每天早上8:00打开电视" - 每日定时任务
 * - "每周二早上8:00打开电视" - 每周定时任务
 */
async function parseScheduleCommand(text) {
  // 输入验证
  if (!text || typeof text !== 'string' || text.trim().length === 0) {
    console.log('AI定时指令解析失败：输入为空');
    return null;
  }

  try {
    // 创建详细的设备信息，用于AI理解
    const deviceInfo = [];
    
    for (const [groupName, config] of Object.entries(cachedDevices)) {
      const unitsInfo = config.units.map(unit => 
        `"${unit.name || unit.id}": "${unit.id}" (type: ${unit.type || 'control'}, location: ${config.location || 'unknown'})`
      ).join(', ');
      
      deviceInfo.push(
        `设备组名: "${groupName}", ` +
        `设备显示名: "${config.displayName || config.name}", ` +
        `位置: "${config.location || ''}", ` +
        `控制单元: {${unitsInfo}}`
      );
    }
    
    const deviceDetails = deviceInfo.join('; ');

    const prompt = `
你是智能家居定时任务指令解析器，需要从用户输入中提取定时任务信息。

当前系统设备配置:
${deviceDetails}

时间格式说明:
- 时间可以是具体时刻如"晚上九点"、"早上8:00"、"10点"、"21:00"
- 日期可以是"明天"、"周一"到"周日"、"每周一"到"每周日"
- 周期性间隔可以是"每隔X分钟"、"每X小时"、"每隔X小时"等格式
- 时段说明：早上/早晨/上午指6:00-12:00，下午指12:00-18:00，晚上指18:00-24:00
- 时间转换规则：早上9点=09:00，上午10点=10:00，下午3点=15:00，晚上8点=20:00
- 严格按照中文时间习惯转换：
  - 上午/早上/早晨 时间保持不变（如"上午九点" → "09:00"）
  - 下午时间需要加12（如"下午三点" → "15:00"，"下午四点" → "16:00"）
      ✅ 正确示例：
        下午一点 → 13:00 | 下午两点 → 14:00 | 下午三点 → 15:00 | 下午四点 → 16:00 | 下午五点 → 17:00
        晚上六点 → 18:00 | 晚上七点 → 19:00 | 晚上十二点 → 24:00（或00:00）
     ❌ 错误示例（禁止返回）：
        下午四点 → 14:00（错误！）| 下午五点 → 15:00（错误！）
  - 晚上/晚间 时间需要加12（如"晚上七点" → "19:00"）
- 时间格式统一使用24小时制：HH:MM格式（如"08:00", "15:30", "20:45"）
- 校验要求：
   - 生成time字段前，先核对：下午X点 = X+12，确认无误后再输出

输出格式（JSON）:
{
  "action": "打开|关闭",
  "device": "设备显示名",
  "slot": "设备单元ID",
  "unitType": "control|state|null",
  "time": "具体时间字符串（HH:MM格式，如09:00、14:30）",
  "recurring": "daily|weekly|once|interval",
  "weekday": "周一|周二|周三|周四|周五|周六|周日|null",
  "location": "设备位置|null",
  "interval": 周期间隔毫秒数（仅当recurring为interval时需要）
}

重要说明:
- 如果指令是"每天"或"每天早上/晚上"，recurring设为"daily"
- 如果指令是"每周X"，recurring设为"weekly"，并设置weekday为单个值（如"周一"）
- 如果指令是"每隔X分钟"或"每X小时"（以"每"或"每隔"开头），recurring设为"interval"，time设为间隔描述（如"10分钟"），interval设为毫秒数
- 如果指令是"X分钟后"、"X小时后"、"X秒后"（表示从现在开始的延迟），recurring必须设为"once"，time设为延迟时间（如"5分钟"），**禁止设为interval**
- 关键区分规则：
  ✅ "五分钟后开灯" → recurring: "once", time: "5分钟"（一次性，5分钟后执行）
  ✅ "每五分钟开灯" → recurring: "interval", time: "5分钟", interval: 300000（周期性，每5分钟执行一次）
  ✅ "每隔五分钟开灯" → recurring: "interval", time: "5分钟", interval: 300000（周期性）
- 如果没有重复指示，recurring设为"once"
- daily任务的weekday字段必须设为null
- 严格按照JSON格式输出，不要包含任何解释文字

用户输入：${text.trim()}
    `.trim();

    const result = await llm.invoke(prompt);
    const response = result.content.trim();
    
    console.log(`AI定时解析原始响应: ${response}`);
    
    try {

      // 在 JSON.parse(response) 之前添加清理逻辑
      const cleanResponse = response
        .replace(/^```\s*json\s*/i, '')  // 移除开头的 ```json
        .replace(/\s*```\s*$/, '')        // 移除结尾的 ```
        .replace(/\/\/.*$/gm, '')         // 移除单行注释 //...
        .replace(/\s+/g, ' ')              // 将多个空白字符替换为单个空格
        .trim();


        const parsed = JSON.parse(cleanResponse);

      
      // 验证和标准化结果
      const validated = {
        action: parsed.action || '',
        device: parsed.device || '',
        slot: parsed.slot || null,
        unitType: parsed.unitType || 'control',
        time: parsed.time ? String(parsed.time).trim() : '',
        recurring: parsed.recurring || 'once',
        weekday: parsed.weekday || null,
        location: parsed.location || null,
        interval: parsed.interval || null
      };

      // 验证：如果用户输入包含"后"字（如"五分钟后"、"二十分钟后"），强制修正为一次性相对时间
      if (text.includes('后')) {
        // 提取相对时间值（支持阿拉伯数字和中文数字）
        const relativeTime = extractRelativeTime(text);
        if (relativeTime) {
          console.log(`[定时验证] 检测到"后"关键字，修正为一次性相对时间: ${relativeTime}`);
          validated.recurring = 'once';
          validated.time = relativeTime;
          validated.interval = null;
        }
      }

      // 验证：如果用户输入包含"每"或"每隔"，确保是interval类型
      if ((text.includes('每隔') || (text.includes('每') && !text.includes('每天') && !text.includes('每周') && !text.includes('每月') && !text.includes('每年'))) && validated.recurring === 'once') {
        console.log('[定时验证] 检测到"每/每隔"关键字，将recurring修正为interval');
        validated.recurring = 'interval';
      }

      // 验证：从用户原始输入重新解析绝对时间，修正AI时间转换错误
      correctScheduleTimeFromInput(validated, text);

      console.log(`[定时验证] 最终结果: recurring=${validated.recurring}, time=${validated.time}`);

      // 如果slot不是有效的单元ID，尝试通过设备名查找
      if (validated.slot && !isValidSlotId(validated.slot)) {
        const foundSlot = findSlotByName(validated.slot, validated.device);
        if (foundSlot) {
          validated.slot = foundSlot;
        } else {
          validated.slot = null;
        }
      }
      
      return validated;
    } catch (e) {
      console.error('无法从AI响应中提取有效的JSON，使用备用解析...');
      return fallbackParseSchedule(text);
    }
  } catch (error) {
    console.error('AI定时指令解析错误:', error);
    return null;
  }
}

/**
 * 验证slot是否是有效的单元ID
 */
function isValidSlotId(slot) {
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    if (config.units && config.units.some(unit => unit.id === slot)) {
      return true;
    }
  }
  return false;
}

/**
 * 通过设备名和单元名查找单元ID
 */
function findSlotByName(unitName, deviceName) {
  let fuzzyConfig = null;
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    const displayName = config.displayName || groupName;
    
    // 检查设备名是否精确匹配
    if (!deviceName || displayName === deviceName || groupName === deviceName) {
      const slot = findUnitInConfig(config, unitName);
      if (slot) {
        return slot;
      }
    } else if (!fuzzyConfig && deviceName && displayName &&
      (deviceName.includes(displayName) || displayName.includes(deviceName))) {
      // 模糊匹配设备名（如 "电视机" 匹配 "电视"），精确匹配优先
      fuzzyConfig = config;
    }
  }
  if (fuzzyConfig) {
    return findUnitInConfig(fuzzyConfig, unitName);
  }
  return null;
}

function findUnitInConfig(config, unitName) {
  // 按单元名/单元ID匹配（unitName 过短时跳过ID包含匹配，避免误命中）
  if (unitName) {
    for (const unit of config.units) {
      if (unit.name === unitName || (unitName.length >= 3 && unit.id.includes(unitName))) {
        return unit.id;
      }
    }
    return null;
  }
  // 未指定单元名时，回退到第一个control类型单元
  const controlUnits = config.units.filter(isControlUnit);
  return controlUnits.length > 0 ? controlUnits[0].id : null;
}

/**
 * 判断是否为control类型控制单元
 */
function isControlUnit(unit) {
  return unit.type === 'control' || unit.type === undefined;
}

/**
 * 解析AI定时指令的目标控制单元列表（与即时指令共用同一套优先级规则，见 [AI-RESOLVER-CORE]）：
 * 优先级：位置+设备组+单元 > 设备组+单元 > 位置+单元 > 单元 > 位置+设备组 > 设备组 > 位置
 * 例外1：设备组与下属控制单元同名且指令不含"只" -> 设备组优先（整组展开）
 * 例外2：指令含"只" -> 控制单元优先于同名设备组
 */
function resolveScheduleTargets(text, parsed) {
  const onlyFlag = typeof text === 'string' && text.includes('只');

  // 1. 确定性解析：剥离时间表达后，按统一优先级匹配
  const cleanedText = stripScheduleWords(text);
  const targets = resolveTargetsCore(cleanedText, onlyFlag);
  if (targets.length > 0) {
    return targets.map(t => ({ slot: t.unitId, device: t.groupDisplayName, unitName: t.unitName }));
  }

  // 2. 确定性解析无结果：用LLM返回的 device/slot 提示兜底（同一套冲突规则）
  const hintTargets = resolveFromAiHint(parsed.device || '', parsed.slot || null, onlyFlag);
  if (hintTargets.length > 0) {
    return hintTargets.map(t => ({ slot: t.unitId, device: t.groupDisplayName, unitName: t.unitName }));
  }

  return [];
}

/**
 * 备用定时指令解析逻辑
 */
function fallbackParseSchedule(text) {
  console.log(`备用定时解析: ${text}`);
  
  // 提取动作
  const action = text.includes('打开') || text.includes('开') ? '打开' : 
                 (text.includes('关闭') || text.includes('关') ? '关闭' : '');
  
  if (!action) {
    return null;
  }
  
  // 提取重复周期
  let recurring = 'once';
  let weekday = null;
  let interval = null;
  
  // 优先检查周期性间隔（每隔X分钟/小时）
  const intervalMatch = text.match(/(每(隔)?\s*)(\d+)\s*(分钟|分|小时|时)/);
  if (intervalMatch) {
    recurring = 'interval';
    const value = parseInt(intervalMatch[3]);
    const unit = intervalMatch[4];
    if (unit === '分钟' || unit === '分') {
      interval = value * 60 * 1000;  // 转换为毫秒
    } else if (unit === '小时' || unit === '时') {
      interval = value * 60 * 60 * 1000;  // 转换为毫秒
    }
  } else if (text.includes('每周')) {
    recurring = 'weekly';
    // 提取周几
    const weekdayMatch = text.match(/每周(一|二|三|四|五|六|日)/);
    if (weekdayMatch) {
      weekday = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][
        ['一', '二', '三', '四', '五', '六', '日'].indexOf(weekdayMatch[1])
      ];
    }
  } else if (text.includes('每天') || text.includes('天天')) {
    recurring = 'daily';
  }
  
  // 提取时间
  let timeStr = '';

  // 首先检查时长格式 + 后（App 快速选择，如 "01:00:00后" 表示 1 小时后）
  const durationAfterMatch = text.match(/(\d{1,2}):(\d{2}):(\d{2})\s*后/);
  if (durationAfterMatch) {
    timeStr = `${durationAfterMatch[1]}:${durationAfterMatch[2]}:${durationAfterMatch[3]}`;
    recurring = 'once';
    console.log(`检测到时长格式: ${timeStr}, recurring: ${recurring}`);
  }

  // 首先检查相对时间格式（如 "5分钟后"、"1小时后"、"30秒后"）
  const relativeTimeMatch = text.match(/(\d+)\s*(分钟|分|小时|时|秒)\s*后/);
  if (relativeTimeMatch) {
    const value = parseInt(relativeTimeMatch[1]);
    const unit = relativeTimeMatch[2];
    // 设置相对时间格式，convertTimeToDateTime 会处理这个
    if (unit === '分钟' || unit === '分') {
      timeStr = `${value}分钟`;
      recurring = 'once';  // 相对时间通常是一次性的
    } else if (unit === '小时' || unit === '时') {
      timeStr = `${value}小时`;
      recurring = 'once';
    } else if (unit === '秒') {
      timeStr = `${value}秒`;
      recurring = 'once';
    }
    console.log(`检测到相对时间: ${timeStr}, recurring: ${recurring}`);
  }
  
  // 如果没有相对时间，尝试匹配绝对时间格式
  if (!timeStr) {
    // 匹配时间格式：
    // 1. 晚上九点、早上8点、下午3点
    // 2. 9点、8:00、21:00
    // 3. 九点、八点半
    // 4. 上午10点、早晨8点
    
    const timePatterns = [
      /(早上|早晨|上午|下午|晚上)?\s*(\d{1,2})(?::(\d{2}))?\s*点\s*(半|(\d{1,2})\s*分?)?/,
      /(早上|早晨|上午|下午|晚上)?\s*(\d{1,2}):(\d{2})/,
      /(早上|早晨|上午|下午|晚上)?\s*([零一二三四五六七八九十]+)\s*点\s*(半|([零一二三四五六七八九十]+)\s*分?)?/
    ];
    
    for (const pattern of timePatterns) {
      const match = text.match(pattern);
      if (match) {
        // 确定匹配的是哪个模式
        let period, hourStr, minuteStr, isHalf;
        
        if (pattern === timePatterns[2]) {
          // 中文数字模式
          period = match[1];
          hourStr = match[2];
          isHalf = match[3] === '半';
          if (!isHalf && match[4] !== undefined) {
            minuteStr = match[4];
          }
        } else {
          period = match[1];
          hourStr = match[2];
          minuteStr = match[3];
          isHalf = match[4] === '半';
          if (minuteStr === undefined && match[5] !== undefined) {
            minuteStr = match[5];
          }
        }
        
        // 解析小时
        let hour = parseInt(hourStr);
        if (isNaN(hour)) {
          // 尝试中文数字转换
          hour = chineseToNumber(hourStr);
        }
        
        // 解析分钟（支持阿拉伯数字与中文数字，如 "25"、"二十五"）
        let minute = parseInt(minuteStr) || 0;
        if (!minute && minuteStr) {
          minute = chineseToNumber(minuteStr) || 0;
        }
        if (!minute && isHalf) {
          minute = 30;
        }
        
        // 根据时段调整小时
        if (period === '晚上' && hour < 12) hour += 12;
        if (period === '下午' && hour < 12) hour += 12;
        // 早上、早晨、上午保持原样（上午10点就是10:00）
        
        // 验证时间有效性
        if (hour >= 0 && hour < 24 && minute >= 0 && minute < 60) {
          timeStr = `${hour.toString().padStart(2, '0')}:${minute.toString().padStart(2, '0')}`;
        }
        break;
      }
    }
  }
  
  if (!timeStr) {
    console.log('无法解析时间');
    return null;
  }
  
  // 提取设备名
  let deviceName = '';
  let unitName = '';
  
  // 移除时间和动作词，提取设备名
  let remaining = text;
  remaining = remaining.replace(/(打开|关闭|开|关)/g, '');
  remaining = remaining.replace(/(每天|天天|每周[一二三四五六日])/g, '');
  remaining = remaining.replace(/(早上|上午|下午|晚上)/g, '');
  remaining = remaining.replace(/\d{1,2}:\d{2}/g, '');
  remaining = remaining.replace(/\d{1,2}\s*点(半)?/g, '');
    remaining = remaining.replace(/[零一二三四五六七八九十]+点(半)?/g, '');
    remaining = remaining.replace(/[零一二三四五六七八九十]+\s*分(钟)?/g, '');
    remaining = remaining.replace(/\d{1,2}\s*分(钟)?/g, '');
    remaining = remaining.trim();
  
  // 在设备列表中查找匹配
  for (const [groupName, config] of Object.entries(cachedDevices)) {
    const displayName = config.displayName || groupName;
    
    if (remaining.includes(displayName) || displayName.includes(remaining)) {
      deviceName = displayName;
      // 如果设备组只有一个控制单元，直接使用
      const controlUnits = config.units.filter(u => u.type === 'control' || u.type === undefined);
      if (controlUnits.length === 1) {
        unitName = controlUnits[0].id;
      } else {
        // 尝试匹配单元名
        for (const unit of controlUnits) {
          if (remaining.includes(unit.name)) {
            unitName = unit.id;
            break;
          }
        }
      }
      break;
    }
  }
  
  if (!deviceName) {
    console.log('无法解析设备名');
    return null;
  }
  
  // 对于interval类型，设置time为间隔描述
  const finalTimeStr = recurring === 'interval' && interval ? 
    `${Math.round(interval / 60000)}分钟` : timeStr;
  
  return {
    action,
    device: deviceName,
    slot: unitName || null,
    unitType: 'control',
    time: finalTimeStr,
    recurring,
    weekday,
    location: null,
    interval
  };
}

/**
 * 将时间字符串转换为完整的日期时间
 * 支持格式：
 * 1. 绝对时间格式："14:30", "9:00"
 * 2. 相对时间格式："20分钟", "1小时", "30秒"
 */
function convertTimeToDateTime(timeStr, recurring, weekday) {
  if (!timeStr || typeof timeStr !== 'string' || !timeStr.trim()) {
    return null;
  }
  const now = new Date();
  let targetDate = new Date(now);
  
  // 首先尝试解析相对时间格式（如 "20分钟", "1小时"）
  const relativeMatch = timeStr.match(/^\s*(\d+)\s*(分钟|分|小时|时|秒)\s*$/);
  if (relativeMatch && recurring === 'once') {
    // 相对时间格式：从现在开始计算
    const value = parseInt(relativeMatch[1]);
    const unit = relativeMatch[2];
    
    let milliseconds = 0;
    if (unit === '分钟' || unit === '分') {
      milliseconds = value * 60 * 1000;
    } else if (unit === '小时' || unit === '时') {
      milliseconds = value * 60 * 60 * 1000;
    } else if (unit === '秒') {
      milliseconds = value * 1000;
    }
    
    targetDate.setTime(now.getTime() + milliseconds);
    return targetDate;
  }

  // 时长格式 "H:MM:SS"（App 快速选择，如 "01:00:00" 表示 1 小时后）：
  // 按从现在开始的延迟计算，而不是拆成 clock time 的 01:00
  const durationMatch = timeStr.match(/^\s*(\d{1,2}):(\d{2}):(\d{2})\s*$/);
  if (durationMatch && recurring === 'once') {
    const dh = parseInt(durationMatch[1], 10);
    const dm = parseInt(durationMatch[2], 10);
    const ds = parseInt(durationMatch[3], 10);
    if (dh <= 99 && dm <= 59 && ds <= 59) {
      targetDate.setTime(now.getTime() + (dh * 3600 + dm * 60 + ds) * 1000);
      return targetDate;
    }
  }
  
  let hour = NaN;
  let minute = NaN;
  const chineseMatch = timeStr.match(/^\s*(凌晨|早上|早晨|上午|中午|下午|晚上)?\s*([0-9]{1,2}|[零一二三四五六七八九十]{1,3})\s*[点时]\s*(半|[0-9]{1,2}|[零一二三四五六七八九十]{1,3})?\s*分?\s*$/);
  if (chineseMatch) {
    const period = chineseMatch[1];
    hour = parseInt(chineseMatch[2], 10);
    if (isNaN(hour)) {
      hour = chineseToNumber(chineseMatch[2]) || 0;
    }
    if (chineseMatch[3] === '半') {
      minute = 30;
    } else if (chineseMatch[3] !== undefined) {
      minute = parseInt(chineseMatch[3], 10);
      if (isNaN(minute)) {
        minute = chineseToNumber(chineseMatch[3]) || 0;
      }
    } else {
      minute = 0;
    }
    if ((period === '下午' || period === '晚上') && hour < 12) {
      hour += 12;
    } else if (period === '中午' && hour < 11) {
      hour += 12;
    } else if (period === '凌晨' && hour === 12) {
      hour = 0;
    }
  } else {
    const parts = timeStr.split(':');
    hour = Number(parts[0]);
    minute = parts.length > 1 ? Number(parts[1]) : 0;
  }
  
  // 验证时间是否有效
  if (isNaN(hour) || isNaN(minute)) {
    console.error(`[时间解析] 无效的时间格式: ${timeStr}`);
    return null;  // 返回null表示解析失败
  }
  
  const finalMinute = minute;
  
  if (recurring === 'once') {
    // 一次性任务：今天或明天
    targetDate.setHours(hour, finalMinute, 0, 0);
    
    // 如果时间已过，设置为明天
    if (targetDate.getTime() < now.getTime()) {
      targetDate.setDate(targetDate.getDate() + 1);
    }
  } else if (recurring === 'daily') {
    // 每日任务
    targetDate.setHours(hour, finalMinute, 0, 0);
    
    // 如果今天的时间已过，设置为明天
    if (targetDate.getTime() < now.getTime()) {
      targetDate.setDate(targetDate.getDate() + 1);
    }
  } else if (recurring === 'weekly') {
    // 每周任务
    const weekdayOrder = {'周一':1, '周二':2, '周三':3, '周四':4, '周五':5, '周六':6, '周日':0};
    const targetDay = weekdayOrder[weekday];
    const currentDay = now.getDay();
    
    // 计算到目标日期的天数
    let daysToAdd = targetDay - currentDay;
    if (daysToAdd <= 0) daysToAdd += 7;
    
    targetDate.setDate(now.getDate() + daysToAdd);
    targetDate.setHours(hour, finalMinute, 0, 0);
  }
  
  return targetDate;
}

function formatLocalDateTime(date) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  const second = String(date.getSeconds()).padStart(2, '0');
  return `${year}-${month}-${day}T${hour}:${minute}:${second}`;
}

function parseRecurringTimePoint(timeValue) {
  if (!timeValue) return null;
  // 首先尝试按 Date 解析（处理 ISO Z 或带偏移的字符串，得到本地时刻）
  const parsed = new Date(timeValue);
  if (!isNaN(parsed.getTime())) return parsed;

  // 回退：从简单的 T/H:M 模式提取小时分钟，构造本地时间点
  const str = String(timeValue);
  const match = str.match(/T(\d{2}):(\d{2})/);
  if (match) {
    const now = new Date();
    const point = new Date(now);
    point.setHours(Number(match[1]), Number(match[2]), 0, 0);
    return point;
  }
  // 回退：纯 "H:mm" / "HH:mm" 格式（App旧版本快速选择提交的裸时间字符串）
  const plainMatch = str.match(/^(\d{1,2}):(\d{2})$/);
  if (plainMatch) {
    const hour = Number(plainMatch[1]);
    const minute = Number(plainMatch[2]);
    if (hour >= 0 && hour < 24 && minute >= 0 && minute < 60) {
      const now = new Date();
      const point = new Date(now);
      point.setHours(hour, minute, 0, 0);
      return point;
    }
  }
  return null;
}

// 接口：AI定时指令（自然语言创建定时任务）
// AI定时指令处理器（独立命名函数：/api/ai-advanced 检测定时意图后直接内部转交，避免"19:25开电视"被立即执行）
async function handleAiSchedule(req, res) {
  try {
    const { text } = req.body;

    // 输入验证
    if (!text || typeof text !== 'string') {
      return res.status(400).json({ 
        code: 400, 
        msg: '无效的输入，需要文本内容' 
      });
    }

    console.log(`==================== AI定时指令请求 ====================`);
    console.log(`用户输入（原始指令）: ${text}`);
    console.log(`-----------------------------------------------------`);

    // 解析定时指令
    const parsed = await parseScheduleCommand(text);
    
    if (!parsed) {
      return res.status(400).json({ 
        code: 400, 
        msg: '无法解析定时指令' 
      });
    }

    console.log(`AI定时解析结果:`, parsed);

    // 验证解析结果
    if (!parsed.action || !parsed.device || !parsed.time) {
      return res.status(400).json({ 
        code: 400, 
        msg: '解析结果不完整，请检查指令格式' 
      });
    }

    // 解析目标控制单元列表（与即时指令共用7级优先级+2例外规则，详见 resolveScheduleTargets）：
    // - 指令含"只"：控制单元优先于同名设备组（如"只开电视" -> 电视单元）
    // - 指令不含"只"且组与单元同名：设备组优先（如"打开电视" -> 电视+机顶盒）
    // - 同名控制单元全部命中（如"打开氧气" -> 各鱼缸氧气单元）
    const targets = resolveScheduleTargets(text, parsed);
    if (targets.length === 0) {
      return res.status(400).json({ 
        code: 400, 
        msg: '无法找到对应的设备控制单元' 
      });
    }

    // 多目标时的任务名称（列出各单元名，如"电视、机顶盒"）
    const unitNames = targets.map(target => target.unitName).filter(name => name && name.length > 0);
    const targetLabel = unitNames.length > 1 ? unitNames.join('、') : (targets[0].device || parsed.device);

    // 转换动作
    const cmd = parsed.action === '打开' ? 'ON' : 'OFF';

    // 根据重复类型为每个目标创建定时任务
    const taskIds = [];
    let responseMsg = '';

    for (const target of targets) {
      const slot = target.slot;
      const taskId = `${slot}-${Date.now()}`;
      taskIds.push(taskId);

      if (parsed.recurring === 'once') {
      // 一次性任务
      const targetDate = convertTimeToDateTime(parsed.time, 'once', null);
      
      // 检查时间解析是否成功
      if (!targetDate || isNaN(targetDate.getTime())) {
        return res.status(400).json({ 
          code: 400, 
          msg: `无法解析时间格式: ${parsed.time}` 
        });
      }
      
      const delay = targetDate.getTime() - Date.now();

      if (delay <= 0) {
        return res.status(400).json({ 
          code: 400, 
          msg: '定时时间必须在未来' 
        });
      }

      const timer = setTimeout(() => {
        console.log(`[定时任务] 执行 ${taskId}: ${slot} -> ${cmd}`);
        sendMqttControl(cmd, slot);
        delete scheduledTasks[taskId];
        saveSchedules(getSchedulesForSave());
        console.log(`[定时任务] 已从列表中移除已执行的一次性任务: ${taskId}`);
      }, delay);

      // 保存任务信息（与原有定时任务格式保持一致）
      scheduledTasks[taskId] = {
        timer,
        id: taskId,
        name: `${parsed.time} ${parsed.action}${targetLabel}`,
        unitId: slot,
        cmd,
        time: targetDate.toISOString(),
        enabled: true,
        createdAt: new Date().toISOString()
      };

      // 保存到文件
      saveSchedules(getSchedulesForSave());
      console.log(`[AI定时任务] 一次性任务已保存到文件: ${taskId}`);
      responseMsg = `一次性定时任务已设置：${targetDate.toLocaleString('zh-CN')} ${parsed.action}${targetLabel}`;

    } else if (parsed.recurring === 'daily') {
      // 每日任务
      const targetDate = convertTimeToDateTime(parsed.time, 'daily', null);
      const initialDelay = targetDate.getTime() - Date.now();

      const startTimer = setTimeout(() => {
        console.log(`[日任务] 执行 ${taskId}: ${slot} -> ${cmd}`);
        sendMqttControl(cmd, slot);

        const timer = setInterval(() => {
          console.log(`[日任务] 执行 ${taskId}: ${slot} -> ${cmd}`);
          sendMqttControl(cmd, slot);
        }, 86400000); // 24小时

        scheduledTasks[taskId].timer = timer;
        console.log(`[日任务] 已启动循环定时器: ${taskId}`);
      }, initialDelay);

      // 保存任务信息（与原有定时任务格式保持一致）
      scheduledTasks[taskId] = {
        timer: startTimer,
        id: taskId,
        name: `每天${parsed.time} ${parsed.action}${targetLabel}`,
        unitId: slot,
        cmd,
        interval: 86400000,
        time: targetDate.toISOString(),
        enabled: true,
        createdAt: new Date().toISOString(),
        recurring: true
      };

      // 保存到文件
      saveSchedules(getSchedulesForSave());
      console.log(`[AI定时任务] 每日任务已保存到文件: ${taskId}`);
      responseMsg = `每日定时任务已设置：每天${parsed.time} ${parsed.action}${targetLabel}`;

    } else if (parsed.recurring === 'weekly') {
      // 每周任务
      const targetDate = convertTimeToDateTime(parsed.time, 'weekly', parsed.weekday);
      const initialDelay = targetDate.getTime() - Date.now();

      const startTimer = setTimeout(() => {
        console.log(`[周任务] 执行 ${taskId}: ${slot} -> ${cmd}`);
        sendMqttControl(cmd, slot);

        const timer = setInterval(() => {
          console.log(`[周任务] 执行 ${taskId}: ${slot} -> ${cmd}`);
          sendMqttControl(cmd, slot);
        }, 604800000); // 7天

        scheduledTasks[taskId].timer = timer;
        console.log(`[周任务] 已启动循环定时器: ${taskId}`);
      }, initialDelay);

      // 计算周几对应的日期
      const weekdayIndex = ['日', '一', '二', '三', '四', '五', '六'].indexOf(parsed.weekday.slice(-1));
      const dateDay = weekdayIndex === 0 ? 7 : weekdayIndex;

      // 保存任务信息（与原有定时任务格式保持一致）
      scheduledTasks[taskId] = {
        timer: startTimer,
        id: taskId,
        name: `每周${parsed.weekday}${parsed.time} ${parsed.action}${targetLabel}`,
        unitId: slot,
        cmd,
        interval: 604800000,
        time: targetDate.toISOString(),
        enabled: true,
        createdAt: new Date().toISOString(),
        recurring: true
      };

      // 保存到文件
      saveSchedules(getSchedulesForSave());
      console.log(`[AI定时任务] 每周任务已保存到文件: ${taskId}`);
      responseMsg = `每周定时任务已设置：每周${parsed.weekday}${parsed.time} ${parsed.action}${targetLabel}`;

    } else if (parsed.recurring === 'interval') {
      // 周期性间隔任务（每隔X分钟/小时）
      let intervalMs = parsed.interval;
      
      // 如果AI返回的interval为空，尝试从time字段解析
      if (!intervalMs && parsed.time) {
        const timeMatch = parsed.time.match(/(\d+)\s*(分钟|分|小时|时)/);
        if (timeMatch) {
          const value = parseInt(timeMatch[1]);
          const unit = timeMatch[2];
          if (unit === '分钟' || unit === '分') {
            intervalMs = value * 60 * 1000;
          } else if (unit === '小时' || unit === '时') {
            intervalMs = value * 60 * 60 * 1000;
          }
        }
      }
      
        // 从用户原始输入中提取正确的时间间隔（用于验证AI返回值）
        const text = req.body.text;
        const userIntervalMatch = text.match(/(每(隔)?\s*)(\d+)\s*(分钟|分|小时|时)/);
  
        // 验证并修正AI返回的interval值
        if (userIntervalMatch) {
          const userValue = parseInt(userIntervalMatch[3]);
          const userUnit = userIntervalMatch[4];
          let expectedInterval = 0; 
    
        if (userUnit === '分钟' || userUnit === '分') {
          expectedInterval = userValue * 60 * 1000;
        } else if (userUnit === '小时' || userUnit === '时') {
          expectedInterval = userValue * 60 * 60 * 1000;
        } 
    
        // 如果AI返回的值与用户预期不符（差异超过1分钟），使用用户输入的值
          if (expectedInterval > 0 && (!intervalMs || Math.abs(intervalMs - expectedInterval) > 60000)) {
            console.log(`[AI定时任务] 修正interval值: AI返回${intervalMs || 'null'} -> 用户输入${expectedInterval} (${userValue}${userUnit})`); 
      intervalMs = expectedInterval;
    }
  }


      // 验证间隔时间
      if (!intervalMs || intervalMs < 60000) { // 最小1分钟
        return res.status(400).json({ 
          code: 400, 
          msg: '无效的间隔时间，最小为1分钟' 
        });
      }

      // 创建周期性任务，立即开始执行
      const timer = setInterval(() => {
        console.log(`[周期任务] 执行 ${taskId}: ${slot} -> ${cmd}`);
        sendMqttControl(cmd, slot);
      }, intervalMs);

      // 立即执行一次
      console.log(`[周期任务] 首次执行 ${taskId}: ${slot} -> ${cmd}`);
      sendMqttControl(cmd, slot);

      // 保存任务信息
      const minutes = Math.round(intervalMs / 60000);
      scheduledTasks[taskId] = {
        timer,
        id: taskId,
        name: `每${minutes}分钟 ${parsed.action}${targetLabel}`,
        unitId: slot,
        cmd,
        interval: intervalMs,
        time: new Date().toISOString(),
        enabled: true,
        createdAt: new Date().toISOString(),
        recurring: true
      };

      // 保存到文件
      saveSchedules(getSchedulesForSave());
      console.log(`[AI定时任务] 周期任务已保存到文件: ${taskId}`);
      responseMsg = `周期定时任务已设置：每${minutes}分钟 ${parsed.action}${targetLabel}`;
      }
    }

    console.log(`[AI定时任务] ${responseMsg}`);

    // 获取当前任务列表用于确认
    const currentTasks = {};
    for (const [tid, task] of Object.entries(scheduledTasks)) {
      const { timer, ...taskData } = task;
      currentTasks[tid] = taskData;
    }
    console.log(`[AI定时任务] 当前任务列表:`, Object.keys(currentTasks));

    res.json({
      code: 200,
      msg: responseMsg,
      taskId: taskIds[0],
      taskIds,
      schedule: {
        action: parsed.action,
        device: targetLabel,
        slot: targets[0].slot,
        time: parsed.time,
        recurring: parsed.recurring,
        weekday: parsed.weekday
      },
      taskList: currentTasks
    });

  } catch (error) {
    console.error('AI定时接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      msg: '服务器内部错误' 
    });
  }
}

app.post('/api/ai-schedule', handleAiSchedule);

// 接口：AI自然语言控制（高级版）
app.post('/api/ai-advanced', async (req, res) => {
  try {
    const { text } = req.body;

    // 输入验证
    if (!text || typeof text !== 'string') {
      return res.status(400).json({ 
        code: 400, 
        msg: '无效的输入，需要文本内容' 
      });
    }

    console.log(`==================== AI高级指令请求 ====================`);
    console.log(`用户输入（原始指令）: ${text}`);
    console.log(`-----------------------------------------------------`);

    // 时间表达式守卫：含明确时刻/周期/相对时间的指令属于定时任务而非立即执行，
    // 自动转交定时任务处理器（H5前端已按关键词路由，此处兜底直接API调用）
    if (containsScheduleIntent(text)) {
      console.log(`[AI高级] 检测到定时意图，转交定时任务处理: ${text}`);
      return handleAiSchedule(req, res);
    }

    // 调用AI解析，返回多个结果
    const parsedResults = await parseAdvancedCommand(text);
    console.log(`AI解析完成，找到 ${parsedResults.length} 个目标`);

    const results = [];

    for (const parsed of parsedResults) {
      const result = await processAiResult(parsed, text);  // 传递原始文本
      // 如果是批量操作（slot为null时会返回details），展开details
      if (result.details && Array.isArray(result.details)) {
        results.push(...result.details);
        delete result.details;
      } else {
        results.push(result);
      }
    }

    res.json({ 
      code: 200, 
      msg: `AI高级解析完成，处理了 ${results.length} 个设备`,
      details: results
    });
  } catch (error) {
    console.error('AI高级接口错误:', error);
    res.status(500).json({ 
      code: 500, 
      msg: '服务器内部错误' 
    });
  }
});

// 启动服务
const server = app.listen(WEB_PORT, '0.0.0.0', async () => {
  console.log(`控制服务启动：http://${SERVER_IP}:${WEB_PORT}`);
  console.log(`内网MQTT TCP服务器: ${MQTT_INTERNAL_SERVER}`);
  console.log(`控制主题: ${MQTT_TOPIC_PREFIX}/设备单元ID/${CTRL_TOPIC_SUFFIX} (内网TCP下发)`);
  console.log(`状态主题: ${MQTT_TOPIC_PREFIX}/设备单元ID/${STATE_TOPIC_SUFFIX} (外网WebSocket获取)`);
  console.log(`心跳主题: ${MQTT_TOPIC_PREFIX}/设备单元ID/${HEARTBEAT_TOPIC_SUFFIX} (lowPower设备离线判定, retain恒为false)`);
  console.log(`基础AI接口：POST /api/ai`);
  
  // 初始化定时任务（从文件加载）
  initSchedules();
  console.log(`高级AI接口：POST /api/ai-advanced`);
  
  // 在服务器启动时加载初始设备配置
  await loadInitialDevices();

  // 配置加载完成后再建立 MQTT 连接：broker 的 retained 重放（如水位 HIGH/LOW）
  // 到达时 unitIsRegistered 已能放行，"变化才上报"的单元在服务重启后可立即恢复真实值
  connectMqttWhenReady();

  // 获取配置服务Token（设备管理代理使用），并每90分钟定时刷新（Token有效期2小时）
  // 等MQTT凭据就绪后再获取，避免启动时序下凭据尚未就绪
  (async function waitForTokenReady() {
    const _cred = auth.getMqttCredentials();
    if (_cred && _cred.username && _cred.password) {
      await refreshConfigServiceToken().catch(() => {});
      return;
    }
    setTimeout(waitForTokenReady, 500);
  })();
  setInterval(() => {
    refreshConfigServiceToken().catch(() => {});
  }, 90 * 60 * 1000);
  
  // 开始监听文件变化
  watchDevicesFile();
});

// 优雅关闭
process.on('SIGTERM', () => {
  console.log('收到关闭信号，正在关闭控制服务...');
  server.close(() => {
    console.log('控制服务已关闭');
    if (client.connected) {
      client.end(true, () => {
        console.log('MQTT TCP控制客户端已关闭');
      });
    } else {
      console.log('MQTT TCP控制客户端未建立或已关闭');
    }
  });
});