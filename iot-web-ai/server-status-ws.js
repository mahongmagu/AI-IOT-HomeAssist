// server-status-ws.js - WebSocket状态推送服务（外网）
require('dotenv').config({ path: __dirname + '/.env' });
const WebSocket = require('ws');
const mqtt = require('mqtt');
const fs = require('fs');
const path = require('path');
const auth = require('./auth');  // 引入统一认证模块
const { readRequiredPort } = require('./ports');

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

// 外网MQTT WebSocket服务器配置
const MQTT_EXTERNAL_WS_SERVER = process.env.MQTT_EXTERNAL_WS_SERVER || 'ws://<your-IP>:8083/mqtt'; // EMQX WebSocket端口

// 自动获取服务器IP
function getServerIP() {
  try {
    const os = require('os');
    const interfaces = os.networkInterfaces();
    
    for (const name of Object.keys(interfaces)) {
      for (const iface of interfaces[name]) {
        // 跳过IPv6和本地回环地址
        if (iface.family === 'IPv4' && !iface.internal) {
          return iface.address;
        }
      }
    }
  } catch (error) {
    console.warn('无法自动获取服务器IP:', error.message);
  }
  return '127.0.0.1'; // 回退到本地地址
}

// 配置优先级：环境变量 > 自动获取 > 默认值
const SERVER_IP = process.env.SERVER_IP || getServerIP();
// 端口强制从 .env 读取，缺失/非法时启动报错（ports.js），禁止硬编码回退
const WS_PORT = readRequiredPort('WS_PORT'); // 外网WebSocket状态服务端口

// MQTT主题配置（必须在loadDeviceConfigs之前定义）
const MQTT_TOPIC_PREFIX = process.env.MQTT_TOPIC_PREFIX || 'iot/device';
const STATE_TOPIC_SUFFIX = 'state'; // 状态主题
const CTRL_TOPIC_SUFFIX = 'control';   // 控制主题
const TEXTSETTING_TOPIC_SUFFIX = 'textsetting';  // 文本设置主题
const DATASETTING_TOPIC_SUFFIX = 'datasetting';  // 数据设置主题
const HEARTBEAT_TOPIC_SUFFIX = 'heartbeat';  // 心跳主题（lowPower 设备专用，retain 恒为 false）
const HEARTBEAT_UNIT_TYPE = 'heartbeat';

// WebSocket客户端集合（必须在loadDeviceConfigs之前定义）
let wsClients = new Set();

// 设备配置缓存
let deviceConfigs = {};

// 设备最后活跃时间记录 { unitId: timestamp }
let deviceLastActive = {};

// 当前被判为离线的单元集合（用于去重离线广播 + 检测恢复在线）
let offlineUnits = new Set();

// 判断某设备组是否包含 heartbeat 单元（离线判定分流依据，向后兼容过渡）
function groupHasHeartbeatUnit(groupConfig) {
  if (!groupConfig || !Array.isArray(groupConfig.units)) return false;
  return groupConfig.units.some(u => u.type === HEARTBEAT_UNIT_TYPE);
}

// 缓存设备状态值（与 server-control-tcp.js 的 cachedStates 保持同步）  ← 新增这行
let cachedStatusStates = {}; 

// 初始化设备活跃时间（含 heartbeat 单元 → 只监控 heartbeat；不含 → 监控 control/state，过渡兼容）
function initDeviceActiveTime() {
   for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
     if (groupName === 'lastUpdated') continue;
     
     if (groupConfig && groupConfig.units) {
       const hasHeartbeat = groupHasHeartbeatUnit(groupConfig);
       for (const unit of groupConfig.units) {
         const isTracked = hasHeartbeat
           ? unit.type === HEARTBEAT_UNIT_TYPE
           : (unit.type === 'control' || unit.type === 'state');
         if (isTracked && !deviceLastActive[unit.id]) {
           deviceLastActive[unit.id] = Date.now();
           console.log(`[离线检测] 初始化设备活跃时间: ${unit.id} (type: ${unit.type})`);
         }
       }
     }
   }
 }

// 加载设备配置
function loadDeviceConfigs() {
  try {
    const data = fs.readFileSync(path.join(__dirname, 'devices.json'), 'utf8');
    
    if (!data || data.trim() === '') {
      console.warn('设备配置文件为空，使用上次缓存的配置');
      return;
    }
    
    const parsed = JSON.parse(data);
    const newConfigs = parsed.devices || parsed;
    
    const oldUnits = new Set();
    for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
      if (groupName === 'lastUpdated' || !groupConfig?.units) continue;
      for (const unit of groupConfig.units) {
        oldUnits.add(unit.id);
      }
    }
    
    deviceConfigs = newConfigs;
    console.log('设备配置加载完成');
    
    initDeviceActiveTime();
    // 状态缓存仅补充缺失单元，不整体重置（排除 heartbeat 单元，不向前端暴露）：
    // 保留 MQTT 已捕获的实时/retained 真实值（如水位 HIGH/LOW、开关 ON/OFF），
    // devices.json 静态 status 仅作初始兜底，避免热重载时占位值覆盖真实值
    for (const [g, c] of Object.entries(deviceConfigs)) {
      if (g === 'lastUpdated' || !c?.units) continue;
      for (const u of c.units) {
        if (u.type === HEARTBEAT_UNIT_TYPE) continue;
        if (cachedStatusStates[u.id] === undefined) {
          cachedStatusStates[u.id] = u.status;
        }
      }
    }
    
    const newUnits = [];

    for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
      if (groupName === 'lastUpdated' || !groupConfig?.units) continue;
      const deviceId = groupConfig.id || groupName;
      for (const unit of groupConfig.units) {
        // 排除 heartbeat 单元，不向前端广播
        if (unit.type === HEARTBEAT_UNIT_TYPE) continue;
        if (!oldUnits.has(unit.id)) {
          newUnits.push({
            groupName,
            deviceId,
            unit
          });
        }
      }
    }
    
    if (newUnits.length > 0) {
      console.log(`检测到 ${newUnits.length} 个新设备单元，正在通知所有客户端...`);
      for (const { groupName, deviceId, unit } of newUnits) {
        const stateUpdate = {
          type: 'state-update',
          device: {
            type: groupName,
            id: deviceId,
            category: 'relay',
            unit: unit.id,
            unitType: unit.type || 'control'
          },
          state: (unit.status !== undefined && unit.status !== null) ? unit.status : 'OFF',
          topic: `${MQTT_TOPIC_PREFIX}/${unit.id}/state`,
          timestamp: new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })
        };
        
        for (const client of wsClients) {
          try {
            client.send(JSON.stringify(stateUpdate));
          } catch (error) {
            console.error('推送新设备状态失败:', error.message);
          }
        }
        
        console.log(`  已推送新设备: ${unit.id} (${unit.name})`);
      }
    }
  } catch (error) {
    console.error('加载设备配置失败:', error.message);
    console.warn('使用上次缓存的配置，等待下次文件变化');
  }
}

// 监听设备配置文件变化（监听目录而非文件，避免rename导致inotify失效）
let configReloadTimer = null;
function watchDevicesFile() {
  try {
    // 监听目录而非文件
    const dirPath = path.join(__dirname);
    fs.watch(dirPath, (eventType, filename) => {
      // 过滤掉临时文件（writeData 使用唯一名字：devices.json.tmp-<pid>-<ts>-<rand>）
      if (filename && filename.startsWith('devices.json.tmp')) return;
      
      // 处理change和rename事件（原子写入会触发rename事件）
      if ((eventType === 'change' || eventType === 'rename') && filename === 'devices.json') {
        console.log('检测到设备配置变化，正在更新缓存...');
        
        // 防抖：如果在50ms内再次触发，则重新计时
        if (configReloadTimer) {
          clearTimeout(configReloadTimer);
        }
        
        configReloadTimer = setTimeout(() => {
          loadDeviceConfigs();
        }, 50);
      }
    });
  } catch (error) {
    console.error('无法监听设备配置文件:', error);
  }
}

// 启动配置监听
watchDevicesFile();

// 初始化加载设备配置
loadDeviceConfigs();


// MQTT连接选项（已迁移到延迟初始化）

// 从环境变量读取离线检测配置
const OFFLINE_TIMEOUT = parseInt(process.env.OFFLINE_TIMEOUT) || 5 * 60 * 1000; // 默认5分钟
const CHECK_INTERVAL = parseInt(process.env.CHECK_INTERVAL) || 30 * 1000; // 默认30秒
// 低功耗设备超时倍率（唤醒周期×N），默认3倍
const LOW_POWER_TIMEOUT_MULTIPLIER = parseInt(process.env.LOW_POWER_TIMEOUT_MULTIPLIER) || 3;

// 获取设备的离线超时时间
// lowPower设备：N倍唤醒周期（分钟→毫秒），兜底使用OFFLINE_TIMEOUT
// 普通设备：OFFLINE_TIMEOUT
function getOfflineTimeout(unitId) {
  for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
    if (groupName === 'lastUpdated' || !groupConfig?.units) continue;
    if (groupConfig.lowPower === true) {
      // 查找该设备组中是否有此unitId
      const unit = groupConfig.units.find(u => u.id === unitId);
      if (unit) {
        // 查找"唤醒时间"data单元
        const wakeupUnit = groupConfig.units.find(u =>
          u.name === '唤醒时间' || u.id.includes('huanxingshijian')
        );
        if (wakeupUnit && wakeupUnit.status) {
          const wakeMinutes = parseInt(wakeupUnit.status) || 5;
          return wakeMinutes * LOW_POWER_TIMEOUT_MULTIPLIER * 60 * 1000; // N倍唤醒周期（毫秒）
        }
        return OFFLINE_TIMEOUT * LOW_POWER_TIMEOUT_MULTIPLIER; // 有lowPower标记但无唤醒时间，兜底N倍默认超时
      }
    }
  }
  return OFFLINE_TIMEOUT;
}

// 更新设备活跃时间
// 分流规则（过渡兼容）：含 heartbeat 单元 → 只认 heartbeat；不含 → control/state
function updateDeviceActive(unitId) {
  let isTracked = false;
  for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
    if (groupConfig && groupConfig.units) {
      const unit = groupConfig.units.find(u => u.id === unitId);
      if (unit) {
        if (groupHasHeartbeatUnit(groupConfig)) {
          isTracked = unit.type === HEARTBEAT_UNIT_TYPE;
        } else {
          isTracked = unit.type === 'control' || unit.type === 'state';
        }
        break;
      }
    }
  }
  if (isTracked) {
    deviceLastActive[unitId] = Date.now();
    // 设备恢复在线：若此前被标记离线，则广播恢复在线状态，前端自动取消离线显示
    if (offlineUnits.has(unitId)) {
      offlineUnits.delete(unitId);
      console.log(`设备恢复在线: ${unitId}`);
      broadcastOnlineStatus(unitId);
    }
  }
}

// 检查设备是否离线
function checkOfflineDevices() {
  const now = Date.now();

  for (const [unitId, lastActive] of Object.entries(deviceLastActive)) {
    const timeout = getOfflineTimeout(unitId);
    if (now - lastActive > timeout) {
      // 设备离线（仅首次判定时广播，去重）
      if (!offlineUnits.has(unitId)) {
        offlineUnits.add(unitId);
        console.log(`设备离线: ${unitId}`);
        broadcastOfflineStatus(unitId);
      }
    }
  }
}

// 构建离线状态消息（实时广播与客户端连接初始下发共用）
function buildOfflineUpdate(unitId) {
  // 从设备配置中查找单元信息
  let deviceType = 'unknown';
  let deviceId = 'unknown';
  let category = 'relay';
  let unitType = 'state';
  
  for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
    if (groupConfig && groupConfig.units) {
      const unit = groupConfig.units.find(u => u.id === unitId);
      if (unit) {
        deviceType = groupName;
        deviceId = groupConfig.id || groupName;
        unitType = unit.type || 'state';
        break;
      }
    }
  }
  
  const offlineUpdate = {
    type: 'state-update',
    device: {
      type: deviceType,
      id: deviceId,
      category: category,
      unit: unitId,
      unitType: unitType,
      online: false  // 新增：标识设备离线
    },
    state: 'OFFLINE',  // 状态设为OFFLINE
    topic: `${MQTT_TOPIC_PREFIX}/${unitId}/state`,
    timestamp: new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })
  };
  
  return offlineUpdate;
}

// 广播离线状态
function broadcastOfflineStatus(unitId) {
  broadcastToWebSockets(buildOfflineUpdate(unitId));
}

// 广播设备恢复在线状态（用于设备重新加电/心跳恢复后，前端自动取消离线显示）
function broadcastOnlineStatus(unitId) {
  // 从设备配置中查找单元信息
  let deviceType = 'unknown';
  let deviceId = 'unknown';
  let category = 'relay';
  let unitType = 'state';
  
  for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
    if (groupConfig && groupConfig.units) {
      const unit = groupConfig.units.find(u => u.id === unitId);
      if (unit) {
        deviceType = groupName;
        deviceId = groupConfig.id || groupName;
        unitType = unit.type || 'state';
        break;
      }
    }
  }
  
  // 恢复在线时携带最近一次缓存状态，若无线索则回退为设备配置初始值/ON
  let onlineState = cachedStatusStates[unitId];
  if (onlineState === undefined || onlineState === null) {
    let cfgState;
    for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
      if (groupConfig && groupConfig.units) {
        const unit = groupConfig.units.find(u => u.id === unitId);
        if (unit) {
          cfgState = unit.status;
          break;
        }
      }
    }
    onlineState = cfgState !== undefined && cfgState !== null ? cfgState : 'ON';
  }
  
  const onlineUpdate = {
    type: 'state-update',
    device: {
      type: deviceType,
      id: deviceId,
      category: category,
      unit: unitId,
      unitType: unitType,
      online: true  // 标识设备在线
    },
    state: onlineState,
    topic: `${MQTT_TOPIC_PREFIX}/${unitId}/state`,
    timestamp: new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })
  };
  
  broadcastToWebSockets(onlineUpdate);
}

// 启动定时检查
setInterval(checkOfflineDevices, CHECK_INTERVAL);
console.log(`设备离线检测已启动 - 普通设备超时: ${OFFLINE_TIMEOUT / 1000}秒, lowPower设备: ${LOW_POWER_TIMEOUT_MULTIPLIER}倍唤醒周期, 检查间隔: ${CHECK_INTERVAL / 1000}秒`);

// 创建MQTT WebSocket客户端（外网）- 延迟初始化，等待凭据就绪
let mqttClient = null;

function createMqttClient() {
  if (mqttClient) return mqttClient;
  const cred = auth.getMqttCredentials();
  mqttClient = mqtt.connect(MQTT_EXTERNAL_WS_SERVER, {
    username: cred.username,
    password: cred.password,
    clientId: `iot-ws-${Math.random().toString(16).substr(2, 8)}`,
    clean: true,
    connectTimeout: 4000,
    reconnectPeriod: 5000,
    protocolId: 'MQTT',
    protocolVersion: 4
  });

  mqttClient.on('connect', () => {
    console.log('MQTT WebSocket状态客户端（外网）连接成功');
    const stateTopicPattern = `${MQTT_TOPIC_PREFIX}/+/${STATE_TOPIC_SUFFIX}`;
    mqttClient.subscribe(stateTopicPattern, { qos: 1 }, (err) => {
      if (err) console.error('订阅状态主题失败:', err);
      else console.log(`已订阅状态主题（外网）: ${stateTopicPattern}`);
    });
    const textsettingTopicPattern = `${MQTT_TOPIC_PREFIX}/+/${TEXTSETTING_TOPIC_SUFFIX}`;
    mqttClient.subscribe(textsettingTopicPattern, { qos: 1 }, (err) => {
      if (err) console.error('订阅文本设置主题失败:', err);
      else console.log(`已订阅文本设置主题（外网）: ${textsettingTopicPattern}`);
    });
    const datasettingTopicPattern = `${MQTT_TOPIC_PREFIX}/+/${DATASETTING_TOPIC_SUFFIX}`;
    mqttClient.subscribe(datasettingTopicPattern, { qos: 1 }, (err) => {
      if (err) console.error('订阅数据设置主题失败:', err);
      else console.log(`已订阅数据设置主题（外网）: ${datasettingTopicPattern}`);
    });
    // 订阅心跳主题（lowPower 设备离线判定信号源）
    const heartbeatTopicPattern = `${MQTT_TOPIC_PREFIX}/+/${HEARTBEAT_TOPIC_SUFFIX}`;
    mqttClient.subscribe(heartbeatTopicPattern, { qos: 1 }, (err) => {
      if (err) console.error('订阅心跳主题失败（外网）:', err);
      else console.log(`已订阅心跳主题（外网）: ${heartbeatTopicPattern}`);
    });
    // 订阅定时任务变更通知（控制服务在任务创建/修改/删除/启停后发布）
    const scheduleUpdateTopic = 'iot/system/schedule-update';
    mqttClient.subscribe(scheduleUpdateTopic, { qos: 1 }, (err) => {
      if (err) console.error('订阅定时任务变更主题失败:', err);
      else console.log(`已订阅定时任务变更主题: ${scheduleUpdateTopic}`);
    });
  });

  mqttClient.on('message', (topic, message, packet) => {
    console.log(`收到MQTT状态消息（外网）- 主题: ${topic}, 内容: ${message.toString()}`);
    // 定时任务变更通知：直接广播给所有WebSocket客户端，前端收到后自动刷新任务列表
    if (topic === 'iot/system/schedule-update') {
      console.log('定时任务变更通知，广播给所有WebSocket客户端');
      broadcastToWebSockets({ type: 'schedule-update', timestamp: Date.now() });
      return;
    }
    const topicParts = topic.split('/');
    if (topicParts.length === 4) {
      const unitId = topicParts[2];
      const topicType = topicParts[3];
      // retained 消息是 broker 历史快照重放，不代表设备此刻在线：
      // 仅跳过活跃时间刷新（保留 V12 防重连重放误判离线的语义，心跳 retain 恒为 false 不受影响），
      // 但仍写状态缓存并广播——服务端重启后靠 broker 回放 retained 秒级恢复各单元当前值，
      // 低功耗设备（如温度计休眠 15 分钟）无需等下次唤醒才回填，App 一连接即可拿到当前值
      const isRetainedReplay = !!(packet && packet.retain);
      if (isRetainedReplay) {
        console.log(`retained 回放（仅恢复状态值，不刷新活跃时间）: ${topic}`);
      } else {
        updateDeviceActive(unitId);
      }
      // state/textsetting/datasetting 三类主题的最新值都写入状态缓存：
      // 否则 datasetting 类数据单元（如检测间隔）编辑后缓存仍是旧值，
      // 新接入客户端收到的初始快照会用旧值覆盖 /api/config 的新值
      // （曾导致 app 显示旧间隔 5/15，而服务端/设备实际已改为 30/60）
      if ([STATE_TOPIC_SUFFIX, TEXTSETTING_TOPIC_SUFFIX, DATASETTING_TOPIC_SUFFIX].includes(topicType)) {
        let sv;
        try { sv = JSON.parse(message.toString()); }
        catch { sv = message.toString(); }
        cachedStatusStates[unitId] = sv;
      }
      if (![STATE_TOPIC_SUFFIX, TEXTSETTING_TOPIC_SUFFIX, DATASETTING_TOPIC_SUFFIX].includes(topicType)) {
        return;
      }
      let deviceType = 'unknown';
      let deviceId = 'unknown';
      let category = 'relay';
      let unitType = 'state';
      for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
        if (groupConfig && groupConfig.units) {
          const unit = groupConfig.units.find(u => u.id === unitId);
          if (unit) {
            deviceType = groupName;
            deviceId = groupConfig.id || groupName;
            unitType = unit.type || 'state';
            break;
          }
        }
      }
      let stateValue;
      try { stateValue = JSON.parse(message.toString()); }
      catch { stateValue = message.toString(); }
      const stateUpdate = {
        type: 'state-update',
        device: { type: deviceType, id: deviceId, category: category, unit: unitId, unitType: unitType, topicType: topicType },
        state: stateValue,
        topic: topic,
        timestamp: new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })
      };
      broadcastToWebSockets(stateUpdate);
    }
  });

  mqttClient.on('error', (error) => {
    console.error('MQTT WebSocket状态客户端（外网）错误:', error);
  });

  mqttClient.on('reconnect', () => {
    console.log('MQTT WebSocket状态客户端（外网）正在重连...');
  });

  mqttClient.on('close', () => {
    console.log('MQTT WebSocket状态客户端（外网）连接已关闭');
  });

  return mqttClient;
}

// 等凭据就绪后再创建 MQTT 连接（轮询 auth.getMqttCredentials，避免依赖异步导出）
function connectMqttWhenReady() {
  const cred = auth.getMqttCredentials();
  if (cred && cred.username && cred.password) {
    createMqttClient();
  } else {
    setTimeout(connectMqttWhenReady, 300);
  }
}
connectMqttWhenReady();

// 创建WebSocket服务器（外网）
const wss = new WebSocket.Server({ port: WS_PORT, host: '0.0.0.0' });

wss.on('connection', (ws, req) => {
  console.log('新的WebSocket状态连接（外网）:', req.socket.remoteAddress);
  wsClients.add(ws);
  
  // 发送连接确认
  ws.send(JSON.stringify({
    type: 'connected',
    message: 'WebSocket状态服务（外网）连接成功',
    timestamp: new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })
  }));
  
  // 发送初始设备状态（包括text和data类型）
  sendInitialDeviceStates(ws);
  
  // 补发当前已离线单元状态：客户端（重）连后立即恢复离线显示。
  // sendInitialDeviceStates 跳过 heartbeat 单元，且 devices.json/config 不含离线标记，
  // 若客户端断线期间错过实时离线广播，将永远无法得知设备已离线，故连接时必须补发。
  for (const unitId of offlineUnits) {
    try {
      ws.send(JSON.stringify(buildOfflineUpdate(unitId)));
    } catch (error) {
      console.error('补发离线状态失败:', error.message);
    }
  }
  
  ws.on('close', () => {
    console.log('WebSocket状态连接（外网）断开');
    wsClients.delete(ws);
  });
  
  ws.on('error', (error) => {
    console.error('WebSocket状态错误（外网）:', error);
    wsClients.delete(ws);
  });
});

// 发送初始设备状态
function sendInitialDeviceStates(ws) {
  for (const [groupName, groupConfig] of Object.entries(deviceConfigs)) {
    if (groupName === 'lastUpdated') continue;
    
    if (groupConfig && groupConfig.units) {
      const deviceId = groupConfig.id || groupName;
      
      for (const unit of groupConfig.units) {
        // 心跳单元是系统内部离线信号源，不向前端推送状态（与实时广播行为对齐）
        if (unit.type === HEARTBEAT_UNIT_TYPE) continue;
        const stateUpdate = {
          type: 'state-update',
          device: {
            type: groupName,
            id: deviceId,
            category: 'relay',
            unit: unit.id,
            unitType: unit.type || 'control'
          },
          state: (cachedStatusStates[unit.id] !== undefined && cachedStatusStates[unit.id] !== null)
              ? cachedStatusStates[unit.id]
              : ((unit.status !== undefined && unit.status !== null) ? unit.status : 'OFF'),
          topic: `${MQTT_TOPIC_PREFIX}/${groupName}/${deviceId}/relay/${unit.id}/state`,
          timestamp: new Date().toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai' })
        };
        
        ws.send(JSON.stringify(stateUpdate));
      }
    }
  }
}

// 广播消息到所有WebSocket客户端
function broadcastToWebSockets(data) {
  const message = JSON.stringify(data);
  wsClients.forEach(client => {
    if (client.readyState === WebSocket.OPEN) {
      client.send(message);
    }
  });
}

const os = require('os');
// 版本标记：pm2 logs 中据此确认服务器加载的是修复版（loadDeviceConfigs 仅补缺失）还是旧版
console.log(`[VERSION] server-status-ws.js v11.6.0 (datasetting/textsetting 同步状态缓存, 2026-11-03)`);
console.log(`WebSocket状态服务（外网）启动: ws://${SERVER_IP}:${WS_PORT}`);
console.log(`外网MQTT WebSocket服务器: ${MQTT_EXTERNAL_WS_SERVER}`);
console.log(`状态主题模式: ${MQTT_TOPIC_PREFIX}/+/${STATE_TOPIC_SUFFIX}, ${MQTT_TOPIC_PREFIX}/+/${TEXTSETTING_TOPIC_SUFFIX}, ${MQTT_TOPIC_PREFIX}/+/${DATASETTING_TOPIC_SUFFIX}`);

// 优雅关闭
process.on('SIGTERM', () => {
  console.log('收到关闭信号，正在关闭WebSocket状态服务（外网）...');
  wss.close(() => {
    console.log('WebSocket状态服务（外网）已关闭');
    if (mqttClient) mqttClient.end(true, () => {
      console.log('MQTT WebSocket状态客户端（外网）已关闭');
    });
  });
});