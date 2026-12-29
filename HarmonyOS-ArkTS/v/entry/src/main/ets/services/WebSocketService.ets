import hilog from '@ohos.hilog';
import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ServerConfig } from '../model/ServerConfig';
import { DeviceGroup, DeviceUnit } from '../model/DeviceModel';
import { ApiService } from './ApiService';

const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'WebSocketService';

export interface DeviceInfo {
  type: string;
  id: string;
  category: string;
  unit: string;
  unitType: string;
  topicType?: string;
  online?: boolean;
}

export interface StateUpdateMessage {
  type: string;
  device: DeviceInfo;
  state: string | number | boolean | object;
  topic: string;
  timestamp: string;
}

export interface HeartbeatMessage {
  type: string;
  timestamp: number;
}

export class WebSocketService {
  private static instance: WebSocketService | null = null;
  private isConnected: boolean = false;
  private reconnectAttempts: number = 0;
  private maxReconnectAttempts: number = 5;
  private reconnectDelay: number = 3000;
  private connectionTimeout: number = 10000; // 连接超时时间（毫秒）
  // 自愈：重连耗尽后向服务端重新发现端口（服务端可能已改 .env 端口）的轮次上限
  private rediscoveryRounds: number = 0;
  private maxRediscoveryRounds: number = 3;
  private stateUpdateCallback: ((message: StateUpdateMessage) => void) | null = null;
  private connectionCallback: ((connected: boolean) => void) | null = null;
  private socket: webSocket.WebSocket | null = null;
  private heartbeatTimer: number | undefined = undefined;
  private connectionTimer: number | undefined = undefined;
  // 全局实时状态缓存：记录每个单元最新上报的状态与在线标志（含 /api/status 注入的缓存值）
  private cachedUnitStates: Map<string, string | number | boolean | object> = new Map();
  private cachedUnitOnline: Map<string, boolean> = new Map();

  private constructor() {}

  static getInstance(): WebSocketService {
    if (!WebSocketService.instance) {
      WebSocketService.instance = new WebSocketService();
    }
    return WebSocketService.instance;
  }

  setCallback(callback: (message: StateUpdateMessage) => void): void {
    this.stateUpdateCallback = callback;
  }

  getCallback(): ((message: StateUpdateMessage) => void) | null {
    return this.stateUpdateCallback;
  }

  setConnectionCallback(callback: (connected: boolean) => void): void {
    this.connectionCallback = callback;
  }

  // 获取单元的缓存实时状态（不存在时返回 undefined）
  getCachedUnitState(unitId: string): string | number | boolean | object | undefined {
    return this.cachedUnitStates.get(unitId);
  }

  // 判断单元是否有缓存实时状态
  hasCachedUnitState(unitId: string): boolean {
    return this.cachedUnitStates.has(unitId);
  }

  // 获取单元的缓存在线标志（未知时返回 undefined）
  getCachedUnitOnline(unitId: string): boolean | undefined {
    return this.cachedUnitOnline.get(unitId);
  }

  // 将 /api/status 的 cachedStates 注入实时状态缓存（冷启动/切回前台时调用）
  seedCachedStates(states: Record<string, string | number | boolean | object>, online: Record<string, boolean>): void {
    const stateKeys = Object.keys(states);
    for (let i = 0; i < stateKeys.length; i++) {
      const key = stateKeys[i];
      let value: string | number | boolean | object = states[key];
      // online 标志优先：states 中的 OFFLINE 为服务端心跳超时残留（设备恢复在线后不再更新），
      // online=true 说明设备已恢复，用正常心跳值 '1' 覆盖，避免设备组被持续判定离线
      if (String(value) === 'OFFLINE' && online[key] === true) {
        value = '1';
      }
      this.cachedUnitStates.set(key, value);
    }
    const onlineKeys = Object.keys(online);
    for (let i = 0; i < onlineKeys.length; i++) {
      const key = onlineKeys[i];
      this.cachedUnitOnline.set(key, online[key]);
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, `Seeded cached states: ${stateKeys.length} states, ${onlineKeys.length} online flags`);
  }

  // 根据单元状态计算设备组离线状态（心跳单元OFFLINE / 任一control单元OFFLINE / 全部state单元OFFLINE）
  // 配置解析的 isOffline 为初始值 false，配置加载/轮询/实时合并后必须依据单元状态重算，
  // 防止离线标记被配置初始值短暂清除（离线闪消、state值闪现）
  private computeGroupOffline(units: DeviceUnit[]): boolean {
    const heartbeatOffline = units.some(unit => {
      if (unit.type !== 'heartbeat') {
        return false;
      }
      const s = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      if (s !== 'OFFLINE') {
        return false;
      }
      // online 标志优先：心跳 OFFLINE 为服务端超时残留，online=true 时视为已恢复在线
      return this.cachedUnitOnline.get(unit.id) !== true;
    });
    if (heartbeatOffline) {
      return true;
    }
    const controlOffline = units.some(unit => {
      if (unit.type !== 'control') {
        return false;
      }
      const s = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      return s === 'OFFLINE';
    });
    if (controlOffline) {
      return true;
    }
    const stateUnits = units.filter(unit => unit.type === 'state');
    return stateUnits.length > 0 && stateUnits.every(unit => {
      const s = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      return s === 'OFFLINE';
    });
  }

  // 用实时状态缓存合并设备组（仅覆盖有缓存值的单元），返回新数组；无变化时返回原数组
  mergeGroupsLiveStates(deviceGroups: DeviceGroup[]): DeviceGroup[] {
    let anyChange = false;
    const result = deviceGroups.map((group: DeviceGroup): DeviceGroup => {
      let groupChanged = false;
      const mergedUnits = (group.units || []).map((unit: DeviceUnit): DeviceUnit => {
        const liveStatus = this.cachedUnitStates.get(unit.id);
        if (liveStatus === undefined) {
          return unit;
        }
        const oldStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
        const newStr = typeof liveStatus === 'object' ? JSON.stringify(liveStatus) : String(liveStatus);
        if (oldStr === newStr) {
          return unit;
        }
        groupChanged = true;
        const newUnit = new DeviceUnit();
        newUnit.id = unit.id;
        newUnit.name = unit.name;
        newUnit.type = unit.type;
        newUnit.status = liveStatus;
        newUnit.customIcon = unit.customIcon || '';
        // 重建时保留模式字段（modeCapable 为持久标识，实时状态只写 status）
        newUnit.modeCapable = unit.modeCapable;
        newUnit.modeManual = unit.modeManual;
        newUnit.autoState = unit.autoState;
        newUnit.manualState = unit.manualState;
        return newUnit;
      });
      // 合并后重算离线状态：配置解析的 isOffline 为初始值，必须以单元状态（心跳OFFLINE等）为准，
      // 确保离线设备在配置轮询期间持续显示离线标记、不闪现state单元值
      const newIsOffline = this.computeGroupOffline(mergedUnits);
      if (!groupChanged && newIsOffline === group.isOffline) {
        return group;
      }
      anyChange = true;
      const newGroup = new DeviceGroup();
      newGroup.id = group.id;
      newGroup.name = group.name;
      newGroup.displayName = group.displayName;
      newGroup.location = group.location;
      newGroup.lowPower = group.lowPower;
      newGroup.units = mergedUnits;
      newGroup.groupName = group.groupName;
      newGroup.icon = group.icon;
      newGroup.hasControlUnit = group.hasControlUnit;
      newGroup.isOffline = newIsOffline;
      return newGroup;
    });
    if (!anyChange) {
      return deviceGroups;
    }
    return result;
  }

  // 记录消息中的实时状态到缓存
  private recordCachedState(message: StateUpdateMessage): void {
    this.cachedUnitStates.set(message.device.unit, message.state);
    if (message.device.online !== undefined) {
      this.cachedUnitOnline.set(message.device.unit, message.device.online === true);
    }
  }

  connect(): void {
    if (this.isConnected) {
      return;
    }

    // 清除之前的连接定时器
    if (this.connectionTimer !== undefined) {
      clearTimeout(this.connectionTimer);
      this.connectionTimer = undefined;
    }

    const wsUrl = this.buildWsUrl();
    if (!wsUrl) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Cannot build WebSocket URL - server not configured');
      return;
    }

    hilog.info(LOG_DOMAIN, LOG_TAG, `Connecting to WebSocket: ${wsUrl}`);

    try {
      // Create WebSocket instance
      this.socket = webSocket.createWebSocket();
      const socket = this.socket as webSocket.WebSocket;
      
      // Set up event listeners


      socket.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
        if (err) {
          const errorMsg = err?.message || 'Unknown error';
          const errorCode = err?.code || 'N/A';
          hilog.error(LOG_DOMAIN, LOG_TAG, `WebSocket message error: ${errorMsg}, code: ${errorCode}`);
          return;
        }
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Received WebSocket message');
        try {
            if (typeof data === 'string') {
              const parsedData: object = JSON.parse(data);
              // Check if parsedData has the required properties of StateUpdateMessage
              if (this.isValidStateUpdateMessage(parsedData)) {
                const message = parsedData as StateUpdateMessage;
                this.recordCachedState(message);
                this.stateUpdateCallback?.(message);
              } else {
                hilog.warn(LOG_DOMAIN, LOG_TAG, 'Received message is not in expected StateUpdateMessage format');
              }
            } else {
              // Handle object case - validate it as a StateUpdateMessage
              const validatedMessage = this.validateAsStateUpdateMessage(data);
              if (validatedMessage) {
                this.recordCachedState(validatedMessage);
                this.stateUpdateCallback?.(validatedMessage);
              } else {
                hilog.warn(LOG_DOMAIN, LOG_TAG, 'Received message is not in expected StateUpdateMessage format');
              }
            }
        } catch (error) {
          const errorMsg = error instanceof Error ? error.message : 'Unknown error';
          hilog.error(LOG_DOMAIN, LOG_TAG, `Error parsing WebSocket message: ${errorMsg}`);
        }
      });

      this.socket.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
        // 清除连接超时定时器
        if (this.connectionTimer !== undefined) {
          clearTimeout(this.connectionTimer);
          this.connectionTimer = undefined;
        }
        
        const errorMsg = err?.message || 'No error';
        const errorCode = value?.code || 'N/A';
        const reason = value?.reason || 'Unknown reason';
        hilog.info(LOG_DOMAIN, LOG_TAG, `WebSocket closed: code=${errorCode}, reason=${reason}, error=${errorMsg}`);
        this.isConnected = false;
        this.connectionCallback?.(false);

        // Attempt to reconnect
        this.attemptReconnect();
      });

      this.socket.on('error', (err: BusinessError) => {
        // 清除连接超时定时器
        if (this.connectionTimer !== undefined) {
          clearTimeout(this.connectionTimer);
          this.connectionTimer = undefined;
        }
        
        const errorMsg = err?.message || 'Unknown error';
        const errorCode = err?.code || 'N/A';
        hilog.error(LOG_DOMAIN, LOG_TAG, `WebSocket error: ${errorMsg}, code: ${errorCode}`);
        this.isConnected = false;
        this.connectionCallback?.(false);
      });

      this.socket.on('open', (err: BusinessError, value: Object) => {
        // 清除连接超时定时器
        if (this.connectionTimer !== undefined) {
          clearTimeout(this.connectionTimer);
          this.connectionTimer = undefined;
        }
        
        if (err) {
          const errorMsg = err?.message || 'Unknown error';
          const errorCode = err?.code || 'N/A';
          hilog.error(LOG_DOMAIN, LOG_TAG, `WebSocket open error: ${errorMsg}, code: ${errorCode}`);
          this.isConnected = false;
          this.connectionCallback?.(false);
          return;
        }
        hilog.info(LOG_DOMAIN, LOG_TAG, 'WebSocket connected');
        this.isConnected = true;
        this.reconnectAttempts = 0;
        this.rediscoveryRounds = 0;
        this.connectionCallback?.(true);
        
        // Start heartbeat
        this.startHeartbeat();
      });

      // Connect to WebSocket (headers not supported, use URL query params for auth)
      try {
        // 设置连接超时定时器
        this.connectionTimer = setTimeout(() => {
          if (!this.isConnected && this.socket) {
            hilog.warn(LOG_DOMAIN, LOG_TAG, 'WebSocket connection timeout after 10 seconds');
            try {
              const socket = this.socket as webSocket.WebSocket;
              socket.close((err: BusinessError) => {
                if (err) {
                  hilog.error(LOG_DOMAIN, LOG_TAG, `Error closing WebSocket on timeout: ${err.message}`);
                }
              });
            } catch (error) {
              const errorMsg = error instanceof Error ? error.message : 'Unknown error';
              hilog.error(LOG_DOMAIN, LOG_TAG, `Exception closing WebSocket on timeout: ${errorMsg}`);
            }
            this.socket = null;
            this.isConnected = false;
            this.connectionCallback?.(false);
            
            // 清除定时器
            if (this.connectionTimer !== undefined) {
              clearTimeout(this.connectionTimer);
              this.connectionTimer = undefined;
            }
          }
        }, this.connectionTimeout);
        
        socket.connect(wsUrl, (err: BusinessError, value: boolean) => {
          // 清除连接超时定时器
          if (this.connectionTimer !== undefined) {
            clearTimeout(this.connectionTimer);
            this.connectionTimer = undefined;
          }
          
          if (err) {
            const errorMsg = err?.message || 'Unknown error';
            const errorCode = err?.code || 'N/A';
            hilog.error(LOG_DOMAIN, LOG_TAG, `WebSocket connect failed: ${errorMsg}, code: ${errorCode}`);
            this.isConnected = false;
            this.connectionCallback?.(false);
          }
        });
      } catch (error) {
        // 清除连接超时定时器
        if (this.connectionTimer !== undefined) {
          clearTimeout(this.connectionTimer);
          this.connectionTimer = undefined;
        }
        
        const errorMsg = error instanceof Error ? error.message : 'Unknown error';
        hilog.error(LOG_DOMAIN, LOG_TAG, `WebSocket connect exception: ${errorMsg}`);
        this.isConnected = false;
        this.connectionCallback?.(false);
      }
    } catch (error) {
      const errorMsg = error instanceof Error ? error.message : 'Unknown error';
      hilog.error(LOG_DOMAIN, LOG_TAG, `Failed to create WebSocket connection: ${errorMsg}`);
      this.isConnected = false;
      this.connectionCallback?.(false);
    }
  }

  private startHeartbeat(): void {
    this.stopHeartbeat(); // Clear any existing timer
    
    const timerId: number = setInterval(() => {
      if (this.isConnected && this.socket) {
        const socket = this.socket as webSocket.WebSocket;
        try {
          // Send a ping/heartbeat message
          const heartbeatMsg = JSON.stringify({ type: 'ping', timestamp: Date.now() });
          socket.send(heartbeatMsg, (err: BusinessError, value: boolean) => {
            if (err) {
              const errorMsg = err?.message || 'Unknown error';
              const errorCode = err?.code || 'N/A';
              hilog.error(LOG_DOMAIN, LOG_TAG, `Error sending heartbeat: ${errorMsg}, code: ${errorCode}`);
            }
          });
        } catch (error) {
          const errorMsg = error instanceof Error ? error.message : 'Unknown error';
          hilog.error(LOG_DOMAIN, LOG_TAG, `Error sending heartbeat: ${errorMsg}`);
        }
      }
    }, 30000);
    
    // Store the timer ID by converting it to number
    this.heartbeatTimer = Number(timerId);
  }

  private stopHeartbeat(): void {
    if (this.heartbeatTimer !== undefined) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = undefined;
    }
  }

  // 重连策略：常规重连耗尽后，向服务端重新发现端口（服务端可能已改 .env 端口）再重试，实现端口自愈
  private attemptReconnect(): void {
    if (this.reconnectAttempts < this.maxReconnectAttempts) {
      this.reconnectAttempts++;
      hilog.info(LOG_DOMAIN, LOG_TAG, `Attempting to reconnect (${this.reconnectAttempts}/${this.maxReconnectAttempts})`);
      setTimeout(() => {
        this.connect();
      }, this.reconnectDelay);
    } else if (this.rediscoveryRounds < this.maxRediscoveryRounds) {
      this.rediscoveryRounds++;
      hilog.warn(LOG_DOMAIN, LOG_TAG,
        `Max reconnect attempts reached, re-discovering server ports (round ${this.rediscoveryRounds}/${this.maxRediscoveryRounds})`);
      ApiService.getInstance().checkAuthConfig().then(() => {
        this.reconnectAttempts = 0;
        setTimeout(() => {
          this.connect();
        }, this.reconnectDelay);
      }).catch((error: Error) => {
        hilog.warn(LOG_DOMAIN, LOG_TAG, `Port re-discovery failed: ${error.message}`);
        this.reconnectAttempts = 0;
        setTimeout(() => {
          this.connect();
        }, this.reconnectDelay);
      });
    } else {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Max reconnection and re-discovery attempts reached');
    }
  }

  disconnect(): void {
    this.isConnected = false;

    // 清除连接超时定时器
    if (this.connectionTimer !== undefined) {
      clearTimeout(this.connectionTimer);
      this.connectionTimer = undefined;
    }

    if (this.socket) {
      const socket = this.socket as webSocket.WebSocket;
      try {
        socket.close((err: BusinessError) => {
          if (err) {
            const errorMsg = err?.message || 'Unknown error';
            const errorCode = err?.code || 'N/A';
            hilog.error(LOG_DOMAIN, LOG_TAG, `Error closing WebSocket: ${errorMsg}, code: ${errorCode}`);
          }
        });
      } catch (error) {
        const errorMsg = error instanceof Error ? error.message : 'Unknown error';
        hilog.error(LOG_DOMAIN, LOG_TAG, `Error closing WebSocket: ${errorMsg}`);
      }
      this.socket = null;
    }

    this.stopHeartbeat();
    this.reconnectAttempts = 0;
    this.rediscoveryRounds = 0;
    this.connectionCallback?.(false);
  }

  isSocketConnected(): boolean {
    return this.isConnected;
  }

  send(message: StateUpdateMessage | HeartbeatMessage | string): void {
    if (!this.isConnected || !this.socket) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Cannot send message - WebSocket not connected');
      return;
    }
    
    const socket = this.socket as webSocket.WebSocket;
    try {
      const msgStr = typeof message === 'string' ? message : JSON.stringify(message);
      socket.send(msgStr, (err: BusinessError, value: boolean) => {
        if (err) {
          const errorMsg = err?.message || 'Unknown error';
          const errorCode = err?.code || 'N/A';
          hilog.error(LOG_DOMAIN, LOG_TAG, `Error sending message: ${errorMsg}, code: ${errorCode}`);
          // Check for fatal errors that indicate connection is lost
          if (errorMsg.includes('session is closed') || 
              errorMsg.includes('wsi is nullptr') || 
              errorMsg.includes('Unknown Other Error')) {
            hilog.warn(LOG_DOMAIN, LOG_TAG, 'Fatal WebSocket error detected, forcing disconnect');
            this.isConnected = false;
            this.connectionCallback?.(false);
          }
        }
      });
    } catch (error) {
      const errorMsg = error instanceof Error ? error.message : 'Unknown error';
      hilog.error(LOG_DOMAIN, LOG_TAG, `Error sending message: ${errorMsg}`);
    }
  }

  private buildWsUrl(): string | null {
    const wsUrl = ServerConfig.getWebSocketUrl();
    if (!wsUrl) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Cannot build WebSocket URL - server address not configured');
      return null;
    }
    
    hilog.info(LOG_DOMAIN, LOG_TAG, `Built WebSocket URL: ${wsUrl}`);
    return wsUrl;
  }

  updateDeviceGroupState(deviceGroups: DeviceGroup[], message: StateUpdateMessage): DeviceGroup[] {
    const unitId = message.device.unit;
    
    const stateValue = typeof message.state === 'object' ? JSON.stringify(message.state) : String(message.state);
    hilog.info(LOG_DOMAIN, LOG_TAG, 
      `updateDeviceGroupState: unitId=${unitId}, state=${stateValue}, type=${typeof message.state}`);
    
    // 双重匹配策略：前缀匹配 + 遍历匹配
    const matchedGroupIndex = this.findMatchingGroupIndex(deviceGroups, unitId);
    
    if (matchedGroupIndex !== -1) {
      const originalGroup = deviceGroups[matchedGroupIndex];
      const targetUnit = originalGroup.units.find(unit => unit.id === unitId);
      
      // 创建更新后的单元数组（复制对象以触发响应式更新）
      const updatedUnits = originalGroup.units.map(unit => {
        if (unit.id === unitId) {
          const oldStatus = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
          const newStatus = typeof message.state === 'object' ? JSON.stringify(message.state) : String(message.state);
          hilog.info(LOG_DOMAIN, LOG_TAG, 
            `  Updating unit ${unit.id} status from ${oldStatus} to ${newStatus}`);
          const newUnit = new DeviceUnit();
          newUnit.id = unit.id;
          newUnit.name = unit.name;
          newUnit.type = unit.type;
          newUnit.status = message.state;
          newUnit.customIcon = unit.customIcon || '';
          // 重建时保留模式字段（modeCapable 为持久标识，实时状态只写 status）
          newUnit.modeCapable = unit.modeCapable;
          newUnit.modeManual = unit.modeManual;
          newUnit.autoState = unit.autoState;
          newUnit.manualState = unit.manualState;
          return newUnit;
        }
        return unit;
      });

      // 更新离线状态：device-level offline 或单元状态判定（心跳/control OFFLINE、state 全 OFFLINE）
      const deviceOffline = message.device.online === false;
      const isOffline = deviceOffline || this.computeGroupOffline(updatedUnits);
      hilog.info(LOG_DOMAIN, LOG_TAG,
        `Updated group ${originalGroup.id}, isOffline=${isOffline} (unit type: ${targetUnit?.type})`);

      // 创建新的设备组对象以触发响应式更新（手动复制属性，ArkTS不支持对象展开）
      const updatedGroup = new DeviceGroup();
      updatedGroup.id = originalGroup.id;
      updatedGroup.name = originalGroup.name;
      updatedGroup.displayName = originalGroup.displayName;
      updatedGroup.location = originalGroup.location;
      updatedGroup.units = updatedUnits;
      updatedGroup.groupName = originalGroup.groupName;
      updatedGroup.icon = originalGroup.icon;
      updatedGroup.hasControlUnit = originalGroup.hasControlUnit;
      updatedGroup.isOffline = isOffline;
      updatedGroup.lowPower = originalGroup.lowPower;
      
      // 创建新数组并替换更新的组
      const newDeviceGroups = [...deviceGroups];
      newDeviceGroups[matchedGroupIndex] = updatedGroup;
      
      return newDeviceGroups;
    } else {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 
        `No matching group found for unitId: ${unitId}`);
    }

    // 返回新数组引用以触发 V2 装饰器响应式更新
    return [...deviceGroups];
  }

  private findMatchingGroupIndex(deviceGroups: DeviceGroup[], unitId: string): number {
    // 策略1：前缀匹配（优先）
    const prefixGroupId = unitId.split('_')[0];
    const prefixIndex = deviceGroups.findIndex(group => group.id === prefixGroupId);
    
    if (prefixIndex !== -1) {
      hilog.debug(LOG_DOMAIN, LOG_TAG, 
        `Found group via prefix matching: ${deviceGroups[prefixIndex].id}`);
      return prefixIndex;
    }
    
    // 策略2：遍历匹配（回退）
    const traversalIndex = deviceGroups.findIndex(group => {
      return group.units.some(unit => unit.id === unitId);
    });
    
    if (traversalIndex !== -1) {
      hilog.debug(LOG_DOMAIN, LOG_TAG, 
        `Found group via traversal matching: ${deviceGroups[traversalIndex].id}`);
      return traversalIndex;
    }
    
    return -1;
  }

  checkGroupOfflineStatus(group: DeviceGroup): boolean {
    const controlUnits = group.units?.filter(unit => unit.type === 'control') || [];
    if (controlUnits.length === 0) {
      return false;
    }
    return controlUnits.some(unit => {
      const statusStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      return statusStr === 'OFFLINE';
    });
  }

  private isValidStateUpdateMessage(data: object): boolean {
    if (data === null || typeof data !== 'object') {
      return false;
    }
    
    // Type guard checks for StateUpdateMessage properties
    const typedData = data as Partial<StateUpdateMessage>;
    if (typeof typedData.type !== 'string') {
      return false;
    }
    
    if (!typedData.device) {
      return false;
    }
    
    if (typedData.state === undefined || typedData.state === null) {
      return false;
    }
    
    if (typeof typedData.topic !== 'string') {
      return false;
    }
    
    if (typeof typedData.timestamp !== 'string') {
      return false;
    }
    
    return true;
  }

  private validateAsStateUpdateMessage(data: object): StateUpdateMessage | null {
    if (this.isValidStateUpdateMessage(data)) {
      return data as StateUpdateMessage;
    }
    return null;
  }
}