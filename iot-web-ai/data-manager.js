// data-manager.js
const fs = require('fs').promises;
const path = require('path');

class DataManager {
  constructor(filePath = './devices.json') {
    this.filePath = filePath;
  }

  // 读取设备数据
  async readData() {
    try {
      const data = await fs.readFile(this.filePath, 'utf8');
      return JSON.parse(data);
    } catch (error) {
      if (error.code === 'ENOENT') {
        // 文件不存在，创建默认数据
        const defaultData = {
          devices: {},
          lastUpdated: new Date().toISOString()
        };
        await this.writeData(defaultData);
        return defaultData;
      }
      throw error;
    }
  }

  // 写入设备数据（原子写入，避免其他进程读取到不完整的文件）
  // 注意：临时文件名必须每次唯一（进程PID+时间戳+随机后缀）。
  // 若 AI-CTL / AI-CFG / AI-STA 等多进程共用固定的 devices.json.tmp，
  // 并发 open('w') 截断 + 交错写入 + rename 会产生"合法JSON尾部多出/丢失字符"的损坏。
  async writeData(data) {
    data.lastUpdated = new Date().toISOString();
    const tmpPath = `${this.filePath}.tmp-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
    
    // 先写入临时文件
    await fs.writeFile(tmpPath, JSON.stringify(data, null, 2), 'utf8');
    
    // 再原子替换原文件
    await fs.rename(tmpPath, this.filePath);
  }

  // 获取所有设备
  async getDevices() {
    const data = await this.readData();
    // 如果数据结构是直接的设备组（而不是嵌套在devices键下），直接返回整个数据
    if (data.devices) {
      return data.devices;
    }
    
    // 过滤掉元数据字段，只返回设备组
    const devices = {};
    for (const key in data) {
      if (key !== 'lastUpdated') {  // 排除元数据字段
        devices[key] = data[key];
      }
    }
    return devices;
  }

  // 获取特定设备
  async getDevice(deviceName) {
    const devices = await this.getDevices();
    return devices[deviceName];
  }

  // 添加设备
  async addDevice(device) {
    const data = await this.readData();
    data.devices[device.name] = device;
    await this.writeData(data);
  }

  // 更新设备
  async updateDevice(deviceName, updatedDevice) {
    const data = await this.readData();
    if (data.devices[deviceName]) {
      data.devices[deviceName] = updatedDevice;
      await this.writeData(data);
    }
  }

  // 删除设备
  async deleteDevice(deviceName) {
    const data = await this.readData();
    if (data.devices[deviceName]) {
      delete data.devices[deviceName];
      await this.writeData(data);
    }
  }

  // 更新设备状态
  async updateDeviceStatus(deviceId, status) {
    const data = await this.readData();
    
    // 确定要遍历的数据结构
    const devices = data.devices || data;
    
    // 遍历所有设备和其单元来查找匹配的ID
    for (const [groupName, groupConfig] of Object.entries(devices)) {
      // 跳过元数据字段
      if (groupName === 'lastUpdated') continue;
      
      if (groupConfig && groupConfig.units) {
        for (const unit of groupConfig.units) {
          if (unit.id === deviceId) {
            unit.status = status;
            await this.writeData(data);
            return true;
          }
        }
      }
    }
    
    return false; // 设备ID未找到
  }

  // 更新 modeCapable 单元的运行模式（modeManual）；status 传入时一并更新（仅接受 ON/OFF）
  // 模式切换由 /api/control-slot、/api/control 触发，持久化后 H5/App 多端经 /api/devices 同步
  async updateUnitMode(unitId, modeManual, status) {
    const data = await this.readData();

    const devices = data.devices || data;

    for (const [groupName, groupConfig] of Object.entries(devices)) {
      if (groupName === 'lastUpdated') continue;

      if (groupConfig && groupConfig.units) {
        for (const unit of groupConfig.units) {
          if (unit.id === unitId) {
            // 仅 modeCapable 单元支持手动/自动模式；AUTO 指令同时用于低功耗设备恢复温控，不受影响
            if (!unit.modeCapable) return false;
            unit.modeManual = !!modeManual;
            if (status !== undefined && status !== null) {
              unit.status = status;
            }
            await this.writeData(data);
            return true;
          }
        }
      }
    }

    return false; // 设备ID未找到或单元不支持模式切换
  }

  // 更新多个设备状态
  async updateMultipleDeviceStatus(statusUpdates) {
    const data = await this.readData();
    
    for (const [deviceId, status] of Object.entries(statusUpdates)) {
      // 遍历所有设备和其单元来查找匹配的ID
      for (const [groupName, groupConfig] of Object.entries(data.devices)) {
        for (const unit of groupConfig.units) {
          if (unit.id === deviceId) {
            unit.status = status;
            break;
          }
        }
      }
    }
    
    await this.writeData(data);
  }

  // 保存设备数据
  async saveDevices(devices) {
    // 检查现有数据结构
    let currentData;
    try {
      currentData = await this.readData();
    } catch (error) {
      // 如果文件不存在，创建新的数据结构
      currentData = {};
    }
    
    // 如果当前数据结构包含 devices 键，则使用该结构
    if (currentData.devices !== undefined) {
      currentData.devices = devices;
    } else {
      // 否则直接保存设备数据
      currentData = devices;
    }
    
    await this.writeData(currentData);
  }
}

module.exports = DataManager;