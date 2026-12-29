// server-config.js - 设备配置管理服务
require('dotenv').config({ path: __dirname + '/.env' });
const express = require('express');
const cors = require('cors');
const path = require('path');
const rateLimit = require('express-rate-limit');
const DataManager = require('./data-manager');
const fs = require('fs');
const { readRequiredPort } = require('./ports');

// 引入拼音转换库
const { pinyin } = require('pinyin');

// 日志记录函数
function logOperation(operation, details, success = true) {
  const timestamp = new Date().toISOString();
  const status = success ? 'SUCCESS' : 'FAILED';
  console.log(`[${timestamp}] ${operation} - ${status} - ${details}`);
}

// IP获取函数
function getClientIP(req) {
  return req.headers['x-forwarded-for'] ||
         req.headers['x-real-ip'] ||
         req.connection.remoteAddress ||
         req.socket.remoteAddress ||
         (req.connection.socket ? req.connection.socket.remoteAddress : null) ||
         'UNKNOWN';
}

// 位置信息处理函数：将中文转换为拼音
function processLocation(location) {
  if (!location || typeof location !== 'string') {
    return '0000';
  }
  
  // 检查是否包含中文字符
  const hasChinese = /.*[\u4e00-\u9fa5]+.*/.test(location);
  
  if (hasChinese) {
    try {
      // 转换为拼音并连接
      const pinyinResult = pinyin(location, {
        heteronym: false, // 不启用多音字
        segment: false,   // 不分词
        style: pinyin.STYLE_NORMAL // 普通风格，不带声调
      });
      
      // 展平数组并连接
      const processedLocation = pinyinResult.flat().join('').toLowerCase();
      
      // 确保不为空，如果是空则返回'0000'
      return processedLocation || '0000';
    } catch (e) {
      console.warn('Pinyin conversion failed:', e);
      // 如果转换失败，返回原始位置或'0000'
      return location.replace(/[^a-zA-Z0-9_-]/g, '_') || '0000';
    }
  } else {
    // 如果没有中文字符，只保留字母数字下划线连字符
    return location.replace(/[^a-zA-Z0-9_-]/g, '_') || '0000';
  }
}

const app = express();
const dataManager = new DataManager('./devices.json');

// ========== 设备单元类型 ==========
// heartbeat：lowPower 设备的专用心跳单元，仅用于服务端离线判定，不显示在界面上
// 业务类型（可由前端手动添加/修改）不含 heartbeat；heartbeat 仅由系统为 lowPower 设备自动生成
const BUSINESS_UNIT_TYPES = ['control', 'state', 'text', 'data'];
const UNIT_TYPE_CONTROL = 'control';
const UNIT_TYPE_STATE = 'state';
const UNIT_TYPE_TEXT = 'text';
const UNIT_TYPE_DATA = 'data';
const UNIT_TYPE_HEARTBEAT = 'heartbeat';
const HEARTBEAT_ID_SUFFIX = '-heartbeat';
const WAKEUP_UNIT_NAME = '唤醒时间';
const WAKEUP_DEFAULT_STATUS = '5'; // 唤醒时间缺省值（分钟）
const VALID_UNIT_TYPES = [UNIT_TYPE_CONTROL, UNIT_TYPE_STATE, UNIT_TYPE_TEXT, UNIT_TYPE_DATA, UNIT_TYPE_HEARTBEAT];

// 生成设备的心跳单元（固定 id：{设备组id}-heartbeat，无随机后缀；所有设备均可带）
function createHeartbeatUnit(groupId) {
  return {
    id: `${groupId}${HEARTBEAT_ID_SUFFIX}`,
    name: '心跳',
    status: '1',
    type: UNIT_TYPE_HEARTBEAT
  };
}

// 确保设备组包含心跳单元：所有设备（不论 lowPower）缺失时均补加；
// 已存在但 type 被污染（如旧客户端改写为 control）时纠正回 heartbeat（返回是否发生变更）
function ensureHeartbeatUnit(deviceGroup) {
  if (!deviceGroup) return false;
  if (!Array.isArray(deviceGroup.units)) return false;
  const heartbeatId = `${deviceGroup.id || ''}${HEARTBEAT_ID_SUFFIX}`;
  let corrected = false;
  for (const unit of deviceGroup.units) {
    // [V12 纠错] id 为心跳但 type 被污染的单元，恢复系统管理类型（旧客户端/直连 API 防御）
    if (unit.id === heartbeatId && unit.type !== UNIT_TYPE_HEARTBEAT) {
      console.log(`[heartbeat] 检测到心跳单元 type 被污染（${unit.type}），已纠正回 ${UNIT_TYPE_HEARTBEAT}: ${heartbeatId}`);
      unit.type = UNIT_TYPE_HEARTBEAT;
      corrected = true;
    }
  }
  const hasHeartbeat = deviceGroup.units.some(unit => unit.id === heartbeatId || unit.type === UNIT_TYPE_HEARTBEAT);
  if (hasHeartbeat) return corrected;
  deviceGroup.units.push(createHeartbeatUnit(heartbeatId.replace(HEARTBEAT_ID_SUFFIX, '')));
  return true;
}

// 遍历所有设备，修复缺失的 heartbeat 单元（返回是否发生修复）
function repairAllHeartbeatUnits(devices) {
  let repaired = false;
  for (const [groupName, groupConfig] of Object.entries(devices)) {
    if (groupName === 'lastUpdated' || !groupConfig || typeof groupConfig !== 'object') continue;
    if (ensureHeartbeatUnit(groupConfig)) repaired = true;
  }
  return repaired;
}

// 遍历所有 lowPower 设备，修复缺失的「唤醒时间」单元（返回是否发生修复）
function repairWakeupUnits(devices) {
  let repaired = false;
  for (const [groupName, groupConfig] of Object.entries(devices)) {
    if (groupName === 'lastUpdated' || !groupConfig || typeof groupConfig !== 'object') continue;
    if (groupConfig.lowPower !== true) continue;
    if (ensureWakeupUnit(groupConfig)) repaired = true;
  }
  return repaired;
}

// 判断某单元是否为指定设备组的 heartbeat 单元
function isHeartbeatUnit(deviceGroup, unitId) {
  if (!deviceGroup) return false;
  const expected = `${deviceGroup.id || ''}${HEARTBEAT_ID_SUFFIX}`;
  const unit = (deviceGroup.units || []).find(u => u.id === unitId);
  if (!unit) return false;
  return unitId === expected || unit.type === UNIT_TYPE_HEARTBEAT;
}

// 判断某单元是否为「唤醒时间」单元（低功耗设备低功耗周期的离线超时依据，name 恒为「唤醒时间」）
function isWakeupUnit(unit) {
  return !!(unit && unit.name === WAKEUP_UNIT_NAME);
}

// 生成「唤醒时间」data 单元（缺省值 5 分钟，用于 lowPower 设备离线超时 = 唤醒周期×倍率）
function createWakeupUnit(groupId) {
  return {
    id: `${groupId}_wakeup-${generateRandomDigits(4)}`,
    name: WAKEUP_UNIT_NAME,
    status: WAKEUP_DEFAULT_STATUS,
    type: UNIT_TYPE_DATA
  };
}

// 确保 lowPower 设备组包含「唤醒时间」单元：缺失时自动补加（缺省值 5），返回是否补加
function ensureWakeupUnit(deviceGroup) {
  if (!deviceGroup) return false;
  if (!Array.isArray(deviceGroup.units)) return false;
  if (deviceGroup.units.some(u => isWakeupUnit(u))) return false;
  deviceGroup.units.push(createWakeupUnit(deviceGroup.id || 'group'));
  return true;
}

// 从设备组移除「唤醒时间」单元（lowPower 转正常时自动删除），返回是否删除了唤醒时间单元
function removeWakeupUnit(deviceGroup) {
  if (!deviceGroup || !Array.isArray(deviceGroup.units)) return false;
  const before = deviceGroup.units.length;
  deviceGroup.units = deviceGroup.units.filter(u => !isWakeupUnit(u));
  return deviceGroup.units.length !== before;
}

// 辅助函数：生成随机数字字符串
function generateRandomDigits(count) {
  let result = '';
  for (let i = 0; i < count; i++) {
    result += Math.floor(Math.random() * 10);
  }
  return result;
}

// 检查ID是否已存在
async function isGroupIdExists(groupId) {
  const devices = await dataManager.getDevices();
  return Object.keys(devices).some(key => devices[key].id === groupId);
}

async function isUnitIdExists(groupId, unitId) {
  const devices = await dataManager.getDevices();
  const group = devices[groupId];
  if (!group) return false;
  return group.units.some(unit => unit.id === unitId);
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

// 配置
const SERVER_IP = process.env.SERVER_IP || getServerIP();
// 端口强制从 .env 读取，缺失/非法时启动报错（ports.js），禁止硬编码回退
const WEB_PORT = readRequiredPort('CONFIG_SERVICE_PORT');
const MQTT_SERVER = process.env.MQTT_SERVER || 'mqtt://<your-IP>:1883';
const MQTT_INTERNAL_SERVER = process.env.MQTT_INTERNAL_SERVER || MQTT_SERVER;
const MQTT_TOPIC_PREFIX = process.env.MQTT_TOPIC_PREFIX || 'iot/device';

// 请求限制配置
const MAX_REQUEST_BODY_SIZE = process.env.MAX_REQUEST_BODY_SIZE || '10mb';
const CORS_ORIGINS = process.env.CORS_ORIGINS ? process.env.CORS_ORIGINS.split(',') : undefined;

// 速率限制中间件
const limiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: 400,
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

// 根路径直接返回 config.html
app.get('/', (req, res) => {
  res.sendFile(path.join(__dirname, 'config.html'));
});

// 敏感资源访问拦截
app.use((req, res, next) => {
  const p = req.path.toLowerCase();
  if (p.endsWith('.env') || p.endsWith('.json') || p.endsWith('.js') ||
      p.endsWith('.sh') || p.startsWith('/data/') ||
      p.startsWith('/.vscode') || p.startsWith('/node_modules')) {
    return res.status(403).type('text/plain').send('Forbidden');
  }
  next();
});

// 提供静态文件
app.use(express.static(path.join(__dirname, './'), { dotfiles: 'deny' }));

// ========== 认证模块（统一） ==========
const auth = require('./auth');
app.use(auth.createAuthRoutes());       // /api/auth/config  +  /api/auth
app.use('/api', auth.authMiddleware);   // 保护所有 /api/* 路由

// 接口：获取所有设备配置
app.get('/api/devices', async (req, res) => {
  try {
    const clientIP = getClientIP(req);
    const devices = await dataManager.getDevices();
    const groupCount = Object.keys(devices).length;
    logOperation('GET_ALL_DEVICES', `IP: ${clientIP}, GroupsCount: ${groupCount}`);
    res.json({ code: 200, data: devices, msg: '获取设备配置成功' });
  } catch (error) {
    console.error('获取设备配置失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '获取设备配置失败: ' + error.message });
  }
});

// 接口：获取单个设备组配置
app.get('/api/devices/:groupName', async (req, res) => {
  try {
    const { groupName } = req.params;
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    res.json({ code: 200, data: devices[groupName], msg: '获取设备组配置成功' });
  } catch (error) {
    console.error('获取设备组配置失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '获取设备组配置失败: ' + error.message });
  }
});

// 接口：设备组排序（重排 devices.json 中设备组顺序）
// 注意：必须注册在 app.put('/api/devices/:groupName') 之前，否则 reorder 会被当作 groupName 匹配
app.put('/api/devices/reorder', async (req, res) => {
  try {
    const { order } = req.body;
    const clientIP = getClientIP(req);
    if (!Array.isArray(order) || order.length === 0 || order.some(name => typeof name !== 'string')) {
      logOperation('REORDER_DEVICE_GROUPS', `IP: ${clientIP}, Status: FAILED - Invalid order array`);
      return res.status(400).json({ code: 400, data: null, msg: '缺少必要参数：order（非空设备组名数组）' });
    }
    const devices = await dataManager.getDevices();
    const existingNames = Object.keys(devices);
    if (order.length !== existingNames.length || new Set(order).size !== order.length ||
        order.some(name => !devices[name])) {
      logOperation('REORDER_DEVICE_GROUPS', `IP: ${clientIP}, Status: FAILED - Order must cover all groups exactly`);
      return res.status(400).json({ code: 400, data: null, msg: 'order 必须恰好覆盖全部设备组名（无重复、无缺失）' });
    }
    const reordered = {};
    for (const name of order) {
      reordered[name] = devices[name];
    }
    await dataManager.saveDevices(reordered);
    logOperation('REORDER_DEVICE_GROUPS', `IP: ${clientIP}, GroupsCount: ${order.length}, NewOrder: ${order.join(' -> ')}`);
    res.json({ code: 200, data: reordered, msg: '设备组排序已更新' });
  } catch (error) {
    console.error('设备组排序失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '设备组排序失败: ' + error.message });
  }
});

// 接口：创建设备组
app.post('/api/devices', async (req, res) => {
  try {
    const payload = req.body || {};
    let name = payload.name || payload.groupName || payload.deviceGroupName || payload.group_name;
    let displayName = payload.displayName || payload.display_name || payload.groupDisplayName || payload.deviceGroupDisplayName || name;
    let location = payload.location ?? payload.groupLocation ?? payload.group_location ?? null;
    let units = payload.units;
    const lowPower = payload.lowPower === true;
    if (!Array.isArray(units) && Array.isArray(payload.unitList)) units = payload.unitList;
    if (!Array.isArray(units) && Array.isArray(payload.items)) units = payload.items;
    const clientIP = getClientIP(req);
    if (!name || !displayName || !Array.isArray(units)) {
      logOperation('CREATE_DEVICE_GROUP', `IP: ${clientIP}, Name: ${name || 'unknown'}, Status: FAILED - Missing required parameters`);
      return res.status(400).json({ code: 400, data: null, msg: '缺少必要参数：name, displayName, units' });
    }
    let generatedId;
    let isUnique = false;
    const locationPrefix = processLocation(location);
    while (!isUnique) {
      generatedId = `${locationPrefix}-${name}-${generateRandomDigits(8)}`;
      isUnique = !(await isGroupIdExists(generatedId));
    }
    const id = generatedId;
    for (const unit of units) {
      const unitName = unit.name || 'unit';
      let unitGeneratedId;
      let isUnitUnique = false;
      while (!isUnitUnique) {
        unitGeneratedId = `${id}_${processLocation(unitName)}-${generateRandomDigits(4)}`;
        isUnitUnique = !(await isUnitIdExists(name, unitGeneratedId));
      }
      unit.id = unitGeneratedId;
      if (!unit.name || !unit.status || !unit.type) {
        logOperation('CREATE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${name}, Status: FAILED - Unit validation failed`);
        return res.status(400).json({ code: 400, data: null, msg: '每个设备单元必须包含name, status, type字段（id由系统自动生成）' });
      }
      if (!VALID_UNIT_TYPES.includes(unit.type)) {
        logOperation('CREATE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${name}, Status: FAILED - Invalid unit type`);
        return res.status(400).json({ code: 400, data: null, msg: `设备单元type字段只能是${VALID_UNIT_TYPES.join('、')}` });
      }
    }
    const devices = await dataManager.getDevices();
    if (devices[name]) {
      logOperation('CREATE_DEVICE_GROUP', `IP: ${clientIP}, Name: ${name}, Status: FAILED - Group already exists`);
      return res.status(400).json({ code: 400, data: null, msg: `设备组 ${name} 已存在` });
    }
    const newDeviceGroup = { name, displayName, id, location, units };
    if (location === undefined) newDeviceGroup.location = null;
    if (lowPower) newDeviceGroup.lowPower = true;
    if (lowPower) {
      // lowPower 设备必须包含「唤醒时间」单元（后续离线超时依据）；缺失则自动补加（缺省值 5）
      if (!units.some(u => isWakeupUnit(u))) {
        newDeviceGroup.units.push(createWakeupUnit(id));
      }
    }
    // 所有设备自动补加 heartbeat 心跳单元（服务端统一离线判定信号源；界面隐藏、不可操作）
    ensureHeartbeatUnit(newDeviceGroup);
    // 硬校验：lowPower 设备组无论前端是否传入，最终必须存在「唤醒时间」单元，否则拒绝保存
    if (lowPower && !newDeviceGroup.units.some(u => isWakeupUnit(u))) {
      logOperation('CREATE_DEVICE_GROUP', `IP: ${clientIP}, Name: ${name}, Status: FAILED - Missing wakeup unit`);
      return res.status(400).json({ code: 400, data: null, msg: '低功耗设备必须包含「唤醒时间」单元（用于离线判定），缺失或删除时无法保存' });
    }
    devices[name] = newDeviceGroup;
    await dataManager.saveDevices(devices);
    logOperation('CREATE_DEVICE_GROUP', `IP: ${clientIP}, Name: ${name}, DisplayName: ${displayName}, Location: ${location || 'null'}, LowPower: ${lowPower}, UnitsCount: ${units.length}`);
    res.json({ code: 200, data: newDeviceGroup, msg: '创建设备组成功' });
  } catch (error) {
    console.error('创建设备组失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '创建设备组失败: ' + error.message });
  }
});

// 接口：更新设备组
app.put('/api/devices/:groupName', async (req, res) => {
  try {
    const { groupName } = req.params;
    const payload = req.body || {};
    let name = payload.name || payload.groupName || payload.deviceGroupName || payload.group_name;
    let displayName = payload.displayName || payload.display_name || payload.groupDisplayName || payload.deviceGroupDisplayName || name;
    let location = payload.location ?? payload.groupLocation ?? payload.group_location ?? null;
    let units = payload.units;
    const lowPower = payload.lowPower === true;
    if (!Array.isArray(units) && Array.isArray(payload.unitList)) units = payload.unitList;
    if (!Array.isArray(units) && Array.isArray(payload.items)) units = payload.items;
    const clientIP = getClientIP(req);
    if (!name || !displayName || !Array.isArray(units)) {
      logOperation('UPDATE_DEVICE_GROUP', `IP: ${clientIP}, OriginalGroup: ${groupName}, Status: FAILED - Missing required parameters`);
      return res.status(400).json({ code: 400, data: null, msg: '缺少必要参数：name, displayName, units' });
    }
    const devices = await dataManager.getDevices();
    const currentGroup = devices[groupName];
    if (!currentGroup) {
      logOperation('UPDATE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const preservedId = currentGroup.id;
    for (const unit of units) {
      if (!unit.id || !unit.name || !unit.status || !unit.type) {
        logOperation('UPDATE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Unit validation failed`);
        return res.status(400).json({ code: 400, data: null, msg: '每个设备单元必须包含id, name, status, type字段' });
      }
      if (!VALID_UNIT_TYPES.includes(unit.type)) {
        return res.status(400).json({ code: 400, data: null, msg: `设备单元type字段只能是${VALID_UNIT_TYPES.join('、')}` });
      }
    }
    if (!devices[groupName]) {
      logOperation('UPDATE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const updatedDeviceGroup = { name, displayName, id: preservedId, location, units };
    if (lowPower) {
      updatedDeviceGroup.lowPower = true;
      // 转成或保持 lowPower：确保含「唤醒时间」单元（缺失自动补加，缺省值 5）
      if (!units.some(u => isWakeupUnit(u))) {
        updatedDeviceGroup.units.push(createWakeupUnit(preservedId));
        ensureHeartbeatUnit(updatedDeviceGroup);
      }
    } else {
      // 允许将设备从 lowPower 转回正常（heartbeat 单元始终保留，仅影响离线超时时长）
      updatedDeviceGroup.lowPower = false;
      // lowPower 转正常：自动删除「唤醒时间」单元
      removeWakeupUnit(updatedDeviceGroup);
    }
    // 设备组统一补加 heartbeat 心跳单元（不论 lowPower，均作为离线判定的唯一信号源）
    ensureHeartbeatUnit(updatedDeviceGroup);
    // 硬校验：lowPower 设备组最终必须存在「唤醒时间」单元，否则拒绝保存
    if (lowPower && !updatedDeviceGroup.units.some(u => isWakeupUnit(u))) {
      logOperation('UPDATE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Missing wakeup unit`);
      return res.status(400).json({ code: 400, data: null, msg: '低功耗设备必须包含「唤醒时间」单元（用于离线判定），缺失或删除时无法保存' });
    }
    if (location === undefined) updatedDeviceGroup.location = currentGroup.location || null;
    devices[name] = updatedDeviceGroup;
    if (name !== groupName) delete devices[groupName];
    await dataManager.saveDevices(devices);
    logOperation('UPDATE_DEVICE_GROUP', `IP: ${clientIP}, OriginalGroup: ${groupName}, UpdatedGroup: ${name}, DisplayName: ${displayName}, Location: ${location || 'null'}, LowPower: ${lowPower}, UnitsCount: ${units.length}`);
    res.json({ code: 200, data: updatedDeviceGroup, msg: '更新设备组成功' });
  } catch (error) {
    console.error('更新设备组失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '更新设备组失败: ' + error.message });
  }
});

// 接口：删除设备组
app.delete('/api/devices/:groupName', async (req, res) => {
  try {
    const { groupName } = req.params;
    const clientIP = getClientIP(req);
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      logOperation('DELETE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const deletedDeviceGroup = devices[groupName];
    delete devices[groupName];
    await dataManager.saveDevices(devices);
    logOperation('DELETE_DEVICE_GROUP', `IP: ${clientIP}, Group: ${groupName}, DisplayName: ${deletedDeviceGroup.displayName}, UnitsCount: ${deletedDeviceGroup.units.length}`);
    res.json({ code: 200, data: deletedDeviceGroup, msg: '删除设备组成功' });
  } catch (error) {
    console.error('删除设备组失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '删除设备组失败: ' + error.message });
  }
});

// 接口：添加设备单元
app.post('/api/devices/:groupName/units', async (req, res) => {
  try {
    const { groupName } = req.params;
    const { name, status, type, customIcon, modeCapable, modeManual, autoState, manualState } = req.body;
    const clientIP = getClientIP(req);
    if (!name || !status || !type) {
      logOperation('ADD_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Missing required parameters`);
      return res.status(400).json({ code: 400, data: null, msg: '缺少必要参数：name, status, type（id由系统自动生成）' });
    }
    if (!BUSINESS_UNIT_TYPES.includes(type)) {
      logOperation('ADD_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitName: ${name}, Status: FAILED - Invalid unit type`);
      return res.status(400).json({ code: 400, data: null, msg: '设备单元type字段只能是control、state、text或data' });
    }
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      logOperation('ADD_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitName: ${name}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const groupInfo = devices[groupName];
    const groupId = groupInfo.id || groupName;
    let generatedId;
    let isUnique = false;
    while (!isUnique) {
      generatedId = `${groupId}_${processLocation(name)}-${generateRandomDigits(4)}`;
      isUnique = !(await isUnitIdExists(groupName, generatedId));
    }
    const id = generatedId;
    const existingUnit = devices[groupName].units.find(unit => unit.id === id);
    if (existingUnit) {
      logOperation('ADD_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitName: ${name}, UnitID: ${id}, Status: FAILED - Unit ID already exists`);
      return res.status(400).json({ code: 400, data: null, msg: `设备单元ID ${id} 在组 ${groupName} 中已存在` });
    }
    const newUnit = { id, name, status, type, customIcon };
    if (modeCapable) {
      newUnit.modeCapable = true;
      newUnit.modeManual = !!modeManual;
      newUnit.autoState = autoState ?? 'OFF';
      newUnit.manualState = manualState ?? 'OFF';
    }
    devices[groupName].units.push(newUnit);
    await dataManager.saveDevices(devices);
    logOperation('ADD_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitName: ${name}, UnitID: ${id}, Type: ${type}, Status: ${status}`);
    res.json({ code: 200, data: newUnit, msg: '添加设备单元成功' });
  } catch (error) {
    console.error('添加设备单元失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '添加设备单元失败: ' + error.message });
  }
});

// 接口：设备单元排序（重排组内 units 数组顺序）
// 注意：必须注册在 app.put('/api/devices/:groupName/units/:unitId') 之前，否则 reorder 会被当作 unitId 匹配
app.put('/api/devices/:groupName/units/reorder', async (req, res) => {
  try {
    const { groupName } = req.params;
    const { order } = req.body;
    const clientIP = getClientIP(req);
    if (!Array.isArray(order) || order.length === 0 || order.some(id => typeof id !== 'string')) {
      logOperation('REORDER_DEVICE_UNITS', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Invalid order array`);
      return res.status(400).json({ code: 400, data: null, msg: '缺少必要参数：order（非空设备单元ID数组）' });
    }
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      logOperation('REORDER_DEVICE_UNITS', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const units = devices[groupName].units;
    const existingIds = units.map(unit => unit.id);
    if (order.length !== existingIds.length || new Set(order).size !== order.length ||
        order.some(id => !existingIds.includes(id))) {
      logOperation('REORDER_DEVICE_UNITS', `IP: ${clientIP}, Group: ${groupName}, Status: FAILED - Order must cover all units exactly`);
      return res.status(400).json({ code: 400, data: null, msg: 'order 必须恰好覆盖该组全部设备单元ID（无重复、无缺失）' });
    }
    devices[groupName].units = order.map(id => units.find(unit => unit.id === id));
    await dataManager.saveDevices(devices);
    logOperation('REORDER_DEVICE_UNITS', `IP: ${clientIP}, Group: ${groupName}, UnitsCount: ${order.length}, NewOrder: ${order.join(' -> ')}`);
    res.json({ code: 200, data: devices[groupName], msg: '设备单元排序已更新' });
  } catch (error) {
    console.error('设备单元排序失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '设备单元排序失败: ' + error.message });
  }
});

// 接口：更新设备单元
app.put('/api/devices/:groupName/units/:unitId', async (req, res) => {
  try {
    const { groupName, unitId } = req.params;
    const { name, status, type, customIcon, modeCapable, modeManual, autoState, manualState } = req.body;
    const clientIP = getClientIP(req);
    if (name === undefined || status === undefined || type === undefined) {
      logOperation('UPDATE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Missing required parameters`);
      return res.status(400).json({ code: 400, data: null, msg: '缺少必要参数：name, status, type' });
    }
    if (!BUSINESS_UNIT_TYPES.includes(type)) {
      logOperation('UPDATE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Invalid unit type`);
      return res.status(400).json({ code: 400, data: null, msg: '设备单元type字段只能是control、state、text或data' });
    }
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      logOperation('UPDATE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const unitIndex = devices[groupName].units.findIndex(unit => unit.id === unitId);
    if (unitIndex === -1) {
      logOperation('UPDATE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Unit not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 中不存在单元ID ${unitId}` });
    }
    // [V12] heartbeat 单元由服务端统一管理（离线检测信号源），禁止任何修改（与删除守护对称）
    if (isHeartbeatUnit(devices[groupName], unitId)) {
      logOperation('UPDATE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Cannot modify heartbeat unit`);
      return res.status(400).json({ code: 400, data: null, msg: '心跳单元服务于设备离线检测，不可修改' });
    }
    const originalUnit = { ...devices[groupName].units[unitIndex] };
    // [V12] lowPower 设备的「唤醒时间」单元只允许修改 status，其它字段（name/type/customIcon）一律屏蔽保持原值；
    // 设备转为正常（lowPower=false）后恢复完整编辑（此时该单元通常已被自动移除）
    const isLowPowerWakeupUnit = devices[groupName].lowPower === true && isWakeupUnit(originalUnit);
    const updatedUnit = isLowPowerWakeupUnit
      ? { ...originalUnit, status }
      : { ...originalUnit, name, status, type };
    if (!isLowPowerWakeupUnit && customIcon !== undefined && customIcon !== null) updatedUnit.customIcon = customIcon;
    // modeCapable 为"手动/自动切换"持久标识，需在界面保存时一并落库；
    // 勾选则写入，取消勾选则清除，避免残留脏字段
    if (!isLowPowerWakeupUnit && modeCapable !== undefined) {
      if (modeCapable) {
        updatedUnit.modeCapable = true;
        updatedUnit.modeManual = !!modeManual;
        updatedUnit.autoState = autoState ?? 'OFF';
        updatedUnit.manualState = manualState ?? 'OFF';
      } else {
        delete updatedUnit.modeCapable;
        delete updatedUnit.modeManual;
        delete updatedUnit.autoState;
        delete updatedUnit.manualState;
      }
    }
    devices[groupName].units[unitIndex] = updatedUnit;
    await dataManager.saveDevices(devices);
    logOperation('UPDATE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, OriginalName: ${originalUnit.name}, NewName: ${name}, OriginalType: ${originalUnit.type}, NewType: ${type}, OriginalStatus: ${originalUnit.status}, NewStatus: ${status}`);
    res.json({ code: 200, data: devices[groupName].units[unitIndex], msg: '更新设备单元成功' });
  } catch (error) {
    console.error('更新设备单元失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '更新设备单元失败: ' + error.message });
  }
});

// 接口：删除设备单元
app.delete('/api/devices/:groupName/units/:unitId', async (req, res) => {
  try {
    const { groupName, unitId } = req.params;
    const clientIP = getClientIP(req);
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      logOperation('DELETE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Group not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const unitIndex = devices[groupName].units.findIndex(unit => unit.id === unitId);
    if (unitIndex === -1) {
      logOperation('DELETE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Unit not found`);
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 中不存在单元ID ${unitId}` });
    }
    // heartbeat 单元对 lowPower 设备不可删除
    if (isHeartbeatUnit(devices[groupName], unitId)) {
      logOperation('DELETE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Cannot delete heartbeat unit`);
      return res.status(400).json({ code: 400, data: null, msg: '心跳单元服务于设备离线检测，不可删除' });
    }
    // lowPower 设备组的「唤醒时间」单元不可删除（离线超时判定依据）
    const targetUnit = devices[groupName].units[unitIndex];
    if (devices[groupName].lowPower === true && isWakeupUnit(targetUnit)) {
      logOperation('DELETE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, Status: FAILED - Cannot delete wakeup unit`);
      return res.status(400).json({ code: 400, data: null, msg: '低功耗设备的「唤醒时间」单元用于离线判定，不可单独删除（需先将设备转为正常设备）' });
    }
    const deletedUnit = devices[groupName].units.splice(unitIndex, 1)[0];
    await dataManager.saveDevices(devices);
    logOperation('DELETE_DEVICE_UNIT', `IP: ${clientIP}, Group: ${groupName}, UnitID: ${unitId}, UnitName: ${deletedUnit.name}, Type: ${deletedUnit.type}, Status: ${deletedUnit.status}`);
    res.json({ code: 200, data: deletedUnit, msg: '删除设备单元成功' });
  } catch (error) {
    console.error('删除设备单元失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '删除设备单元失败: ' + error.message });
  }
});

// 接口：获取特定设备组的所有设备单元
app.get('/api/devices/:groupName/units', async (req, res) => {
  try {
    const { groupName } = req.params;
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    res.json({ code: 200, data: devices[groupName].units, msg: '获取设备单元列表成功' });
  } catch (error) {
    console.error('获取设备单元列表失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '获取设备单元列表失败: ' + error.message });
  }
});

// 接口：获取特定设备单元
app.get('/api/devices/:groupName/units/:unitId', async (req, res) => {
  try {
    const { groupName, unitId } = req.params;
    const devices = await dataManager.getDevices();
    if (!devices[groupName]) {
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 不存在` });
    }
    const unit = devices[groupName].units.find(u => u.id === unitId);
    if (!unit) {
      return res.status(404).json({ code: 404, data: null, msg: `设备组 ${groupName} 中不存在单元ID ${unitId}` });
    }
    res.json({ code: 200, data: unit, msg: '获取设备单元成功' });
  } catch (error) {
    console.error('获取设备单元失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '获取设备单元失败: ' + error.message });
  }
});

// 接口：获取所有设备单元（跨组）
app.get('/api/all-units', async (req, res) => {
  try {
    const devices = await dataManager.getDevices();
    const allUnits = [];
    for (const [groupName, groupConfig] of Object.entries(devices)) {
      for (const unit of groupConfig.units) {
        allUnits.push({ ...unit, groupName, groupDisplayName: groupConfig.displayName });
      }
    }
    res.json({ code: 200, data: allUnits, msg: '获取所有设备单元成功' });
  } catch (error) {
    console.error('获取所有设备单元失败:', error);
    res.status(500).json({ code: 500, data: null, msg: '获取所有设备单元失败: ' + error.message });
  }
});

// OTA固件升级路由
app.use(require('./OTA/ota-routes'));

// 场景自动化路由
const serverAuto = require('./server-auto');
serverAuto.setAuthMiddleware(auth.authMiddleware);
app.use(serverAuto.router);

// ========== heartbeat 心跳单元自动修复 ==========
// 作用：心跳单元缺失时自动补回；type 被污染（旧客户端/直连 API 改写）时自动纠正
let heartbeatRepairTimer = null;

async function repairHeartbeatUnits() {
  try {
    const devices = await dataManager.getDevices();
    const repairedHeartbeat = repairAllHeartbeatUnits(devices);
    const repairedWakeup = repairWakeupUnits(devices);
    if (repairedHeartbeat || repairedWakeup) {
      await dataManager.saveDevices(devices);
      console.log('[heartbeat] 检测到设备心跳单元缺失/type被污染或唤醒时间单元缺失，已自动修复');
    }
  } catch (error) {
    console.error('[heartbeat] 心跳单元自动修复失败:', error.message);
  }
}

// 监听 devices.json 文件变化（防御人工删除 heartbeat）
function watchDevicesForHeartbeat() {
  try {
    const dirPath = path.join(__dirname);
    fs.watch(dirPath, (eventType, filename) => {
      // 过滤掉临时文件（writeData 使用唯一名字：devices.json.tmp-<pid>-<ts>-<rand>）
      if ((eventType === 'change' || eventType === 'rename') && filename === 'devices.json' && (!filename.startsWith('devices.json.tmp'))) {
        // 防抖：避免原子写入（writeData 先写 tmp 再 rename）触发多次
        if (heartbeatRepairTimer) clearTimeout(heartbeatRepairTimer);
        heartbeatRepairTimer = setTimeout(() => {
          repairHeartbeatUnits();
        }, 500);
      }
    });
  } catch (error) {
    console.error('[heartbeat] 无法监听设备配置文件:', error);
  }
}

// 启动服务
app.listen(WEB_PORT, '0.0.0.0', () => {
  console.log(`配置服务启动：http://${SERVER_IP}:${WEB_PORT}`);
  console.log(`MQTT服务器: ${MQTT_SERVER}`);
  console.log(`MQTT主题前缀: ${MQTT_TOPIC_PREFIX}`);
  console.log(`设备配置文件: ./devices.json`);
  console.log(`认证: 已启用 (Token有效期 2小时)`);
  // 启动 heartbeat 自动修复：先修复一次，并监听后续文件变化
  repairHeartbeatUnits();
  watchDevicesForHeartbeat();
});

module.exports = app;