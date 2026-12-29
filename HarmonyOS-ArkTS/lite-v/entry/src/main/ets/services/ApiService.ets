import hilog from '@ohos.hilog';
import { ServerConfig } from '../model/ServerConfig';
import http from '@ohos.net.http';

import { DeviceIcons } from '../config/DeviceIcons';
import { LoginStorage } from '../utils/LoginStorage';

// API响应接口
import { DeviceGroup, DeviceUnit, ScheduleTask } from '../model/DeviceModel';

// 定义API响应的接口类型
export interface ApiResponse<T = object | string | number | boolean | null> {
  success: boolean;
  message?: string;
  data?: T;
}

// 定义API响应数据结构的接口
// 服务器配置项的接口定义
export interface ServerConfigUnitItem {
  id?: string;
  name?: string;
  type?: string;
  status?: string;
  customIcon?: string;
  // 手动/自动模式切换字段（服务端V12，仅 modeCapable 单元有意义）
  modeCapable?: boolean;
  modeManual?: boolean;
  autoState?: string;
  manualState?: string;
}

// 设备单元数据接口（用于API请求）
export interface DeviceUnitData {
  id: string;
  name: string;
  type: string;
  status: string;
  customIcon?: string;
}

export interface ServerConfigUnit {
  id?: string;
  name?: string;
  type?: string;
  status?: string;
  displayName?: string;
  location?: string;
  units?: ServerConfigUnitItem[];
  lowPower?: boolean;
}

// 创建设备组请求体接口
export interface CreateDeviceGroupRequest {
  name: string;
  displayName: string;
  location: string;
  units: DeviceUnit[];
  lowPower?: boolean;
}

// 更新设备组请求体接口
export interface UpdateDeviceGroupRequest {
  name: string;
  displayName: string;
  location: string;
  units: DeviceUnitData[];
  lowPower?: boolean;
}

// 排序请求体接口（PUT /api/devices/reorder 与 PUT /api/devices/:groupName/units/reorder）
// order 须恰好覆盖全部设备组名/全部单元ID（含界面上隐藏的心跳单元）
export interface ReorderRequest {
  order: string[];
}

export type ServerConfigGroup = Record<string, ServerConfigUnit>;

// 服务端下发的端口信息（/api/config、/api/auth/config 响应中的 ports 对象）
// App 仅配置服务器地址+CONTROL_SERVICE_PORT，其余端口均由服务端 .env 下发自动发现
export interface PortsInfo {
  configServicePort?: number;
  controlServicePort?: number;
  wsPort?: number;
}

export interface ApiResponseBody {
  code?: number;
  msg?: string;
  success?: boolean;
  message?: string;
  data?: object | string | number | boolean | null | DeviceGroup[];
  configs?: ServerConfigGroup;
  ports?: PortsInfo;
  wsPort?: number;
}

export interface AiApiResponseBody {
  code: number;
  msg?: string;
  message?: string;
  details?: object[];
  data?: object;
}

// /api/auth 登录接口响应体（服务端v11统一认证模块返回格式）
export interface LoginTokenData {
  token: string;
}

interface AuthResponseBody {
  code?: number;
  msg?: string;
  message?: string;
  success?: boolean;
  data?: LoginTokenData | null;
}

// GET /api/auth/config 响应体（服务端v11 .env凭据自动认证检测；ports/wsPort 为服务端下发的端口，用于自动发现）
export interface AuthConfigResponse {
  code?: number;
  hasCredentials?: boolean;
  requireAuth?: boolean;
  autoAuthSuccess?: boolean;
  username?: string | null;
  token?: string;
  msg?: string;
  ports?: PortsInfo;
  wsPort?: number;
}

// /api/status 响应体
export interface StatusApiResponseBody {
  code?: number;
  mqttConnected?: boolean;
  states?: Record<string, string | boolean | number>;
  online?: Record<string, boolean>;
  configs?: object;
}

// 设备状态快照
export interface DeviceStatusResult {
  states: Record<string, string>;
  online: Record<string, boolean>;
}

// 用于设备相关API的响应类型
export type DeviceApiResponse = ApiResponse<DeviceGroup[]>;

// 定时任务响应数据接口
export interface ScheduleTaskResponseData {
  taskId: string;
  scheduledAt: string;
}

// 常量定义
const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'ApiService';
const HTTP_TIMEOUT: number = 30000; // HTTP请求超时时间（毫秒）增加到30秒
const AUTH_CONFIG_TIMEOUT: number = 10000; // /api/auth/config 检测超时（服务端MQTT验证最多5秒，避免拖慢启动）

export class ApiService {
  private static instance: ApiService | null = null;
  private destroyed: boolean = false;
  private authToken: string | null = null;
  private refreshPromise: Promise<boolean> | null = null;

  static getInstance(): ApiService {
    if (!ApiService.instance) {
      ApiService.instance = new ApiService();
    }
    return ApiService.instance;
  }

  /**
   * 销毁服务实例，释放资源
   */
  destroy(): void {
    if (!this.destroyed) {
      this.destroyed = true;
      ApiService.instance = null;
    }
  }

  // 每次请求创建独立的HttpRequest实例，避免并发请求共用同一实例时互相中断
  // （共享实例上后发的request会销毁先前未完成的请求，导致状态合并静默失败）
  private async request(url: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
    const httpRequest: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await httpRequest.request(url, options);
      return response;
    } finally {
      httpRequest.destroy();
    }
  }

  // 为请求注入 Authorization: Bearer <token> 认证头（服务端v11统一认证要求）
  private applyAuthHeader(options: http.HttpRequestOptions): http.HttpRequestOptions {
    if (!this.authToken) {
      return options;
    }
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Authorization': `Bearer ${this.authToken}`
    };
    options.header = headers;
    return options;
  }

  // 401后使用本地保存的凭据重新登录刷新Token（单飞，避免并发401触发重复登录）
  private async refreshAuthToken(): Promise<boolean> {
    if (!this.refreshPromise) {
      this.refreshPromise = this.doRefreshAuthToken();
    }
    try {
      return await this.refreshPromise;
    } finally {
      this.refreshPromise = null;
    }
  }

  private async doRefreshAuthToken(): Promise<boolean> {
    // 步骤1：使用本地保存的凭据重新登录
    try {
      const credentials = await LoginStorage.getInstance().loadCredentials();
      if (credentials) {
        const url = `${ServerConfig.getApiBaseUrl()}/api/auth`;
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.POST,
          header: {
            'Content-Type': 'application/json'
          },
          extraData: JSON.stringify({
            username: credentials.username,
            password: credentials.password
          }),
          connectTimeout: HTTP_TIMEOUT,
          readTimeout: HTTP_TIMEOUT
        };
        const response: http.HttpResponse = await this.request(url, options);
        if (response.responseCode === 200) {
          const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
          const parsedResult: AuthResponseBody = JSON.parse(responseStr);
          if (parsedResult.code === 200 && parsedResult.data && parsedResult.data.token) {
            this.authToken = parsedResult.data.token;
            hilog.info(LOG_DOMAIN, LOG_TAG, 'Auth token refreshed via re-login');
            return true;
          }
        }
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Re-login failed: HTTP %{public}d', [response.responseCode]);
      } else {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Re-login skipped: no saved credentials');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Re-login error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
    }
    // 步骤2：回退到服务端 .env 凭据自动认证（覆盖本地保存的密码已失效场景）
    const autoAuthResult: AuthConfigResponse = await this.checkAuthConfig();
    return autoAuthResult.autoAuthSuccess === true && !!autoAuthResult.token;
  }

  // 受保护API统一请求入口：注入认证头，遇401自动重登并重试一次
  async authedRequest(url: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
    this.checkDestroyed();
    this.applyAuthHeader(options);
    const response: http.HttpResponse = await this.request(url, options);
    if (response.responseCode === 401) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Received 401, refreshing auth token and retrying: %{public}s', [url]);
      const refreshed: boolean = await this.refreshAuthToken();
      if (refreshed) {
        this.applyAuthHeader(options);
        return this.request(url, options);
      }
    }
    return response;
  }

  // 检查服务是否已销毁
  private checkDestroyed(): void {
    if (this.destroyed) {
      throw new Error('ApiService has been destroyed and cannot be used');
    }
  }

  // 验证登录参数
  private validateLoginInput(username: string, password: string): void {
    if (!username || typeof username !== 'string' || username.trim() === '') {
      throw new Error('用户名不能为空');
    }
    if (!password || typeof password !== 'string' || password.trim() === '') {
      throw new Error('密码不能为空');
    }
    
    // 防止潜在的注入攻击，限制长度和字符类型
    if (username.length > 100) {
      throw new Error('用户名长度不能超过100个字符');
    }
    if (password.length > 100) {
      throw new Error('密码长度不能超过100个字符');
    }
    
    // 验证用户名格式（只允许字母数字下划线）
    if (!/^[a-zA-Z0-9_]+$/.test(username)) {
      throw new Error('用户名只能包含字母、数字和下划线');
    }
  }

  // 验证设备组和单元ID
  private validateDeviceInput(deviceGroup: string, unitId: string): void {
    if (!deviceGroup || typeof deviceGroup !== 'string' || deviceGroup.trim() === '') {
      throw new Error('设备组不能为空');
    }
    if (!unitId || typeof unitId !== 'string' || unitId.trim() === '') {
      throw new Error('设备单元ID不能为空');
    }
    
    // 限制长度
    if (deviceGroup.length > 50) {
      throw new Error('设备组名称长度不能超过50个字符');
    }
    if (unitId.length > 50) {
      throw new Error('设备单元ID长度不能超过50个字符');
    }
    
    // 验证格式（只允许字母数字和连字符）
    if (!/^[a-zA-Z0-9_-]+$/.test(deviceGroup)) {
      throw new Error('设备组名称只能包含字母、数字、下划线和连字符');
    }
    if (!/^[a-zA-Z0-9_-]+$/.test(unitId)) {
      throw new Error('设备单元ID只能包含字母、数字、下划线和连字符');
    }
  }

  // 验证控制命令
  private validateCommandInput(command: string): void {
    if (!command || typeof command !== 'string' || command.trim() === '') {
      throw new Error('控制命令不能为空');
    }
    
    if (command.length > 20) {
      throw new Error('控制命令长度不能超过20个字符');
    }
    
    // 只允许特定的命令值（AUTO供低功耗DeepSleep设备退出手动模式恢复自动温控；MANUAL供modeCapable单元切换手动模式挂起自动流程）
    const validCommands = ['ON', 'OFF', 'TOGGLE', 'AUTO', 'MANUAL'];
    if (!validCommands.includes(command.toUpperCase())) {
      throw new Error('控制命令只能是 ON、OFF、TOGGLE、AUTO 或 MANUAL');
    }
  }

  // 验证AI命令
  private validateAICommandInput(command: string): void {
    if (!command || typeof command !== 'string' || command.trim() === '') {
      throw new Error('AI命令不能为空');
    }
    
    if (command.length > 500) {
      throw new Error('AI命令长度不能超过500个字符');
    }
  }

  // 登录认证
  async login(username: string, password: string): Promise<ApiResponse> {
    this.checkDestroyed();
    this.validateLoginInput(username, password);
    
    // 添加调试日志
    const baseUrl = ServerConfig.getApiBaseUrl();
    const url = `${baseUrl}/api/auth`;
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Login URL: %{public}s', [url]);
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        username: username,
        password: password
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.request(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const parsedResult: AuthResponseBody = JSON.parse(response.result as string);
            
            // 根据后端实际返回格式：{code: 200, msg: "...", data: {token}}
            // 来源：V11/index.html 登录流程
            if (parsedResult.code === 200 && parsedResult.data && parsedResult.data.token) {
              this.authToken = parsedResult.data.token;
              hilog.info(LOG_DOMAIN, LOG_TAG, 'Login successful, auth token saved');
            }
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data || null
            };
            resolve(result);
          } catch (error) {
            // 如果解析失败，返回一个默认的ApiResponse
            resolve({
              success: true,
              message: 'Request successful',
              data: null
            });
          }
        } else {
          // 服务端认证失败返回HTTP 401/408等，解析body中的msg生成友好提示
          const responseStr = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          let errorMessage = `HTTP ${response.responseCode}`;
          try {
            const parsedError: AuthResponseBody = JSON.parse(responseStr);
            errorMessage = parsedError.msg || parsedError.message || `HTTP ${response.responseCode}: ${responseStr}`;
          } catch (parseError) {
            errorMessage = `HTTP ${response.responseCode}: ${responseStr}`;
          }
          reject(new Error(errorMessage));
        }
      }).catch((error: Error) => {
        // 添加详细的错误日志
        hilog.error(LOG_DOMAIN, LOG_TAG, 'HTTP request failed for URL: %{public}s', [url]);
        hilog.error(LOG_DOMAIN, LOG_TAG, 'HTTP request error: %{public}s', [error.message]);
        hilog.error(LOG_DOMAIN, LOG_TAG, 'HTTP request error stack: %{public}s', [error.stack || 'No stack trace']);
        
        // 检查是否是URL格式错误
        if (error.message.includes('URL') || error.message.includes('url') || error.message.includes('hostname')) {
          reject(new Error(`URL格式错误: ${url}。请检查服务器地址和端口是否正确。`));
        } else {
          reject(error);
        }
      });
    });
  }

  // 构造 /api/auth/config 检测失败的兜底响应
  private static createAuthConfigFallback(code: number): AuthConfigResponse {
    const fallback: AuthConfigResponse = {
      code: code,
      hasCredentials: false,
      requireAuth: true,
      autoAuthSuccess: false,
      username: null
    };
    return fallback;
  }

  // 应用服务端下发的端口（App 仅配置服务器地址+控制端口，其余端口由服务端 .env 下发自动发现）
  // ports 对象优先，兼容旧版顶层 wsPort 字段；无效或缺省时保持现有值；WS 重连每次重建 URL，端口纠正后自动愈合
  private applyDiscoveredPorts(ports: PortsInfo | undefined, legacyWsPort: number | undefined): void {
    if (ports && typeof ports.configServicePort === 'number' && Number.isInteger(ports.configServicePort)) {
      ServerConfig.setConfigServicePort(ports.configServicePort);
    }
    const discoveredWsPort: number | undefined =
      (ports && typeof ports.wsPort === 'number') ? ports.wsPort : legacyWsPort;
    if (typeof discoveredWsPort === 'number' && Number.isInteger(discoveredWsPort) && discoveredWsPort >= 1
      && discoveredWsPort <= 65535 && discoveredWsPort !== ServerConfig.getWebSocketPort()) {
      ServerConfig.setWebSocketConfig(discoveredWsPort, '/');
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Discovered WS port from server, applied: %{public}d', [discoveredWsPort]);
    }
  }

  // 检测服务端 .env 凭据是否可自动认证（GET /api/auth/config，公开路由）
  // 自动认证成功时服务端直接签发Token，app无需本地账号密码
  async checkAuthConfig(): Promise<AuthConfigResponse> {
    this.checkDestroyed();
    const url = `${ServerConfig.getApiBaseUrl()}/api/auth/config`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: AUTH_CONFIG_TIMEOUT,
      readTimeout: AUTH_CONFIG_TIMEOUT
    };
    try {
      const response: http.HttpResponse = await this.request(url, options);
      if (response.responseCode === 200) {
        const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
        const parsedResult: AuthConfigResponse = JSON.parse(responseStr);
        this.applyDiscoveredPorts(parsedResult.ports, parsedResult.wsPort);
        if (parsedResult.autoAuthSuccess === true && parsedResult.token) {
          this.authToken = parsedResult.token;
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Auto auth via server env credentials succeeded, token saved');
        }
        return parsedResult;
      }
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'checkAuthConfig failed: HTTP %{public}d', [response.responseCode]);
      return ApiService.createAuthConfigFallback(response.responseCode);
    } catch (error) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'checkAuthConfig error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      return ApiService.createAuthConfigFallback(500);
    }
  }

  // 探测指定服务器地址/端口的 .env 凭据配置（配置界面输入新地址时实时检测用）
  // 纯探测：不修改 ServerConfig，不保存 token；保存配置后由 checkAuthConfig 正式认证
  async probeAuthConfig(serverAddress: string, serverPort: number): Promise<AuthConfigResponse> {
    this.checkDestroyed();
    const url = `http://${serverAddress}:${serverPort}/api/auth/config`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: AUTH_CONFIG_TIMEOUT,
      readTimeout: AUTH_CONFIG_TIMEOUT
    };
    try {
      const response: http.HttpResponse = await this.request(url, options);
      if (response.responseCode === 200) {
        const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
        return JSON.parse(responseStr);
      }
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'probeAuthConfig failed: HTTP %{public}d', [response.responseCode]);
      return ApiService.createAuthConfigFallback(response.responseCode);
    } catch (error) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'probeAuthConfig error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      return ApiService.createAuthConfigFallback(500);
    }
  }

  // 获取设备列表
  async getDevices(): Promise<DeviceApiResponse> {
    this.checkDestroyed();
    const url = `${ServerConfig.getApiBaseUrl()}/api/config`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<DeviceApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            this.applyDiscoveredPorts(parsedResult.ports, parsedResult.wsPort);

            // 处理服务端返回的设备配置格式
            const serverConfigs: ServerConfigGroup = parsedResult.configs || {};
            const deviceGroups: DeviceGroup[] = this.transformServerConfigToDeviceGroups(serverConfigs);
            
            const result: DeviceApiResponse = {
              success: parsedResult.success ?? true,
              message: parsedResult.message,
              data: deviceGroups
            };
            resolve(result);
          } catch (error) {
            // 如果解析失败，返回一个默认的ApiResponse
            resolve({
              success: true,
              message: 'Request successful',
              data: []
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 获取设备状态缓存（/api/status），用于冷启动/前台恢复时获取最新状态
  async getDeviceStatus(): Promise<DeviceStatusResult> {
    this.checkDestroyed();
    const url = `${ServerConfig.getApiBaseUrl()}/api/status`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<DeviceStatusResult>((resolve) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsed: StatusApiResponseBody = JSON.parse(responseStr);
            const rawStates: Record<string, string | boolean | number> = parsed.states || {};
            const states: Record<string, string> = {};
            const stateKeys: string[] = Object.keys(rawStates);
            for (const key of stateKeys) {
              const value: string | boolean | number = rawStates[key];
              if (typeof value === 'boolean') {
                states[key] = value ? 'ON' : 'OFF';
              } else {
                states[key] = value?.toString() ?? '';
              }
            }
            const online = parsed.online || {};
            resolve({ states: states, online: online });
          } catch (error) {
            hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to parse /api/status response');
            resolve({ states: {}, online: {} });
          }
        } else {
          hilog.warn(LOG_DOMAIN, LOG_TAG, `/api/status returned HTTP ${response.responseCode}`);
          resolve({ states: {}, online: {} });
        }
      }).catch((error: Error) => {
        hilog.error(LOG_DOMAIN, LOG_TAG, `getDeviceStatus failed: ${error.message}`);
        resolve({ states: {}, online: {} });
      });
    });
  }

  private validateDeviceUnitType(type: string | undefined): 'control' | 'state' | 'text' | 'data' | 'heartbeat' | undefined {
    if (!type) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'validateDeviceUnitType: type is undefined/null, defaulting to control');
      return undefined;
    }

    const lowerType = type.toLowerCase();
    if (lowerType === 'control' || lowerType === 'state' || lowerType === 'text' || lowerType === 'data' || lowerType === 'heartbeat') {
      hilog.info(LOG_DOMAIN, LOG_TAG, `validateDeviceUnitType: ${type} -> ${lowerType}`);
      return lowerType;
    }
    
    hilog.warn(LOG_DOMAIN, LOG_TAG, `validateDeviceUnitType: unknown type ${type}, defaulting to control`);
    return undefined;
  }

  // 将服务端配置格式转换为鸿蒙应用设备组格式
  private transformServerConfigToDeviceGroups(serverConfigs: ServerConfigGroup): DeviceGroup[] {
    const deviceGroups: DeviceGroup[] = [];
    
    const keys = Object.keys(serverConfigs);
    for (let i = 0; i < keys.length; i++) {
      const groupName = keys[i];
      const config = serverConfigs[groupName];
      // 跳过特殊字段
      if (groupName === 'lastUpdated') continue;
      
      if (config && typeof config === 'object') {
        const group: DeviceGroup = new DeviceGroup();
        group.id = config.id || groupName;
        group.name = config.name || groupName;
        group.groupName = groupName;
        group.displayName = config.displayName || config.name || groupName;
        group.location = config.location || '';
        group.lowPower = config.lowPower === true;
        
        // 设置默认图标
        group.icon = this.getIconByDeviceType(groupName);
        
        // 转换设备单元
        if (Array.isArray(config.units)) {
          group.units = config.units.map((unit: ServerConfigUnitItem) => {
            const deviceUnit = new DeviceUnit();
            deviceUnit.id = unit?.id || '';
            deviceUnit.name = unit?.name || '';
            // 添加详细日志
            hilog.info(LOG_DOMAIN, LOG_TAG, `Transforming unit: id=${unit?.id}, name=${unit?.name}, type=${unit?.type}, customIcon=${unit?.customIcon}`);
            deviceUnit.type = this.validateDeviceUnitType(unit?.type) || 'control';
            hilog.info(LOG_DOMAIN, LOG_TAG, `  -> Final type: ${deviceUnit.type}`);
            deviceUnit.status = unit?.status || 'OFF';
            deviceUnit.customIcon = unit?.customIcon || '';
            // 手动/自动模式切换（V12）：仅认持久标志 modeCapable，不依赖 status 组合
            deviceUnit.modeCapable = unit?.modeCapable === true;
            deviceUnit.modeManual = unit?.modeManual === true;
            deviceUnit.autoState = unit?.autoState || 'OFF';
            deviceUnit.manualState = unit?.manualState || 'OFF';
            return deviceUnit;
          });
          
          // 判断是否包含控制类型的设备
          group.hasControlUnit = config.units.some((unit: ServerConfigUnitItem) => unit?.type === 'control');
          
          // 初始状态为在线（实际状态需要后续更新）
          group.isOffline = false;
        } else {
          group.units = [];
          group.hasControlUnit = false;
          group.isOffline = false;
        }
        
        deviceGroups.push(group);
      }
    }
    
    return deviceGroups;
  }
  
  // 根据设备类型返回对应图标
  private getIconByDeviceType(deviceType: string): string {
    const item = DeviceIcons.find(i => i.key.toLowerCase() === deviceType.toLowerCase());
    return item?.icon ?? '🏠';
  }

  // 控制设备单元
  async controlUnit(deviceGroup: string, unitId: string, command: string): Promise<ApiResponse> {
    this.checkDestroyed();
    this.validateDeviceInput(deviceGroup, unitId);
    this.validateCommandInput(command);
    const url = `${ServerConfig.getApiBaseUrl()}/api/control-slot`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        slot: unitId,
        cmd: command
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.success ?? true,
              message: parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            // 如果解析失败，返回一个默认的ApiResponse
            resolve({
              success: true,
              message: 'Request successful',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 定时任务关键字列表
  private static readonly SCHEDULE_KEYWORDS: string[] = [
    '点', '分', '秒', '时', '刻', '钟',
    '今天', '明天', '后天', '昨天', '前天',
    '每天', '每周', '每月', '每年',
    '周一', '周二', '周三', '周四', '周五', '周六', '周日', '这周', '下周', '上周',
    '上午', '下午', '早晨', '中午', '晚上', '凌晨', '深夜',
    '定时', '提醒', '预约', '计划', '稍后', '今晚', '当天', '当月', '本周', '本月', '今年'
  ];

  // 检查是否包含定时任务关键字
  private hasScheduleKeyword(command: string): boolean {
    // 明确的数字时刻（如 19:25、7：30，含全角冒号）不含任何关键词字符，必须单独检测，否则会被误路由到立即执行接口
    if (/\d{1,2}\s*[:：]\s*\d{2}/.test(command)) {
      return true;
    }
    return ApiService.SCHEDULE_KEYWORDS.some(keyword => command.includes(keyword));
  }

  // 发送AI指令
  async sendAiCommand(command: string): Promise<ApiResponse> {
    this.checkDestroyed();
    this.validateAICommandInput(command);
    
    // 根据关键字判断调用哪个接口
    const apiEndpoint = this.hasScheduleKeyword(command) ? '/api/ai-schedule' : '/api/ai-advanced';
    const url = `${ServerConfig.getApiBaseUrl()}${apiEndpoint}`;
    
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        text: command
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: 60000
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseString = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
            const parsedResult: AiApiResponseBody = JSON.parse(responseString);
            const result: ApiResponse = {
              success: parsedResult.code === 200,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.details || parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: 'Request successful',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 获取服务器配置
  async getServerConfig(): Promise<ApiResponse> {
    this.checkDestroyed();
    const url = `${ServerConfig.getApiBaseUrl()}/api/config`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const result: ApiResponseBody = typeof response.result === 'string' ? JSON.parse(response.result) : response.result;
            // 如果已是 ApiResponse 结构则直接返回，否则包装
            if (result && typeof result === 'object' && result.success !== undefined) {
              const apiResult: ApiResponse = {
                success: result.success,
                message: result.message,
                data: result.data
              };
              resolve(apiResult);
            } else {
              resolve({ success: true, message: 'Request successful', data: result as object });
            }
          } catch (err) {
            resolve({ success: true, message: 'Request successful', data: response.result as object });
          }
        } else {
          reject(new Error(`HTTP ${response.responseCode}: ${response.result}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 更新设备单元值（text类型）
  async setTextValue(unitId: string, value: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!unitId || typeof unitId !== 'string' || unitId.trim() === '') {
      throw new Error('设备单元ID不能为空');
    }
    if (value === undefined || value === null) {
      throw new Error('值不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/set-text`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        slot: unitId,
        value: value
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.success ?? true,
              message: parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: 'Request successful',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 更新设备单元值（data类型）
  async setDataValue(unitId: string, value: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!unitId || typeof unitId !== 'string' || unitId.trim() === '') {
      throw new Error('设备单元ID不能为空');
    }
    if (value === undefined || value === null) {
      throw new Error('值不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/set-data`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        slot: unitId,
        value: value
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.success ?? true,
              message: parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: 'Request successful',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 更新设备单元值（兼容旧接口，根据类型调用对应接口）
  async updateUnit(deviceGroup: string, unitId: string, value: string, unitType?: string): Promise<ApiResponse> {
    this.checkDestroyed();
    // 根据单元类型调用不同的接口
    if (unitType === 'text') {
      return this.setTextValue(unitId, value);
    } else if (unitType === 'data') {
      return this.setDataValue(unitId, value);
    } else {
      // 默认使用data接口
      return this.setDataValue(unitId, value);
    }
  }

  // 创建设备组
  async createDeviceGroup(groupName: string, displayName: string, location: string = '', units: DeviceUnit[] = [], lowPower: boolean = false): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    if (!displayName || typeof displayName !== 'string' || displayName.trim() === '') {
      throw new Error('显示名称不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices`;
    const requestBody: CreateDeviceGroupRequest = {
      name: groupName,
      displayName: displayName,
      location: location,
      units: units
    };
    if (lowPower) {
      requestBody.lowPower = true;
    }
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify(requestBody),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '创建设备组成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 获取单个设备组
  async getDeviceGroup(groupName: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '获取设备组成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 更新设备组
  async updateDeviceGroup(groupName: string, displayName: string, location: string = '', units: DeviceUnit[] = [], newName?: string, lowPower?: boolean): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}`;
    
    // 将DeviceUnit对象转换为纯数据对象，确保包含必需的字段
    const plainUnits: DeviceUnitData[] = units.map((unit: DeviceUnit): DeviceUnitData => {
      return {
        id: unit.id,
        name: unit.name,
        type: unit.type,
        status: unit.status,
        customIcon: unit.customIcon || ''
      } as DeviceUnitData;
    });
    
    const updateBody: UpdateDeviceGroupRequest = {
      name: newName || groupName,
      displayName: displayName,
      location: location,
      units: plainUnits
    };
    if (lowPower === true) {
      updateBody.lowPower = true;
    } else if (lowPower === false) {
      updateBody.lowPower = false;
    }
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.PUT,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify(updateBody),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '更新设备组成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 删除设备组
  async deleteDeviceGroup(groupName: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.DELETE,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '删除设备组成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 设备组长按拖拽排序（PUT /api/devices/reorder，服务端持久化到 devices.json）
  // order 必须为完整设备组名数组（无重复、无缺失）
  async reorderDeviceGroups(order: string[]): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!order || order.length === 0) {
      throw new Error('设备组排序列表不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/reorder`;
    const requestBody: ReorderRequest = { order: order };
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.PUT,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify(requestBody),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '设备组排序已保存',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 设备单元长按拖拽排序（PUT /api/devices/:groupName/units/reorder，服务端持久化到 devices.json）
  // order 必须恰好覆盖该组全部设备单元ID（含界面上隐藏的心跳单元）
  async reorderDeviceUnits(groupName: string, order: string[]): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    if (!order || order.length === 0) {
      throw new Error('设备单元排序列表不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}/units/reorder`;
    const requestBody: ReorderRequest = { order: order };
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.PUT,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify(requestBody),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '设备单元排序已保存',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 添加设备单元
  async addDeviceUnit(groupName: string, unitName: string, unitType: 'control' | 'state' | 'text' | 'data', status: string | number | boolean = 'OFF', customIcon: string = ''): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    if (!unitName || typeof unitName !== 'string' || unitName.trim() === '') {
      throw new Error('设备单元名称不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}/units`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        name: unitName,
        type: unitType,
        status: status,
        customIcon: customIcon
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '添加设备单元成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 获取设备单元
  async getDeviceUnit(groupName: string, unitId: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    if (!unitId || typeof unitId !== 'string' || unitId.trim() === '') {
      throw new Error('设备单元ID不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}/units/${unitId}`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '获取设备单元成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 更新设备单元
  async updateDeviceUnit(groupName: string, unitId: string, unitName: string, unitType: 'control' | 'state' | 'text' | 'data', status: string | number | boolean, customIcon?: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    if (!unitId || typeof unitId !== 'string' || unitId.trim() === '') {
      throw new Error('设备单元ID不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}/units/${unitId}`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.PUT,
      header: {
        'Content-Type': 'application/json'
      },
      extraData: JSON.stringify({
        id: unitId,
        name: unitName,
        type: unitType,
        status: status,
        customIcon: customIcon
      }),
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '更新设备单元成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }

  // 删除设备单元
  async deleteDeviceUnit(groupName: string, unitId: string): Promise<ApiResponse> {
    this.checkDestroyed();
    if (!groupName || typeof groupName !== 'string' || groupName.trim() === '') {
      throw new Error('设备组名称不能为空');
    }
    if (!unitId || typeof unitId !== 'string' || unitId.trim() === '') {
      throw new Error('设备单元ID不能为空');
    }
    const url = `${ServerConfig.getApiBaseUrl()}/api/devices/${groupName}/units/${unitId}`;
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.DELETE,
      connectTimeout: HTTP_TIMEOUT,
      readTimeout: HTTP_TIMEOUT
    };

    return new Promise<ApiResponse>((resolve, reject) => {
      this.authedRequest(url, options).then((response: http.HttpResponse) => {
        if (response.responseCode === 200) {
          try {
            const responseStr = typeof response.result === 'string' ? response.result : String(response.result);
            const parsedResult: ApiResponseBody = JSON.parse(responseStr);
            const result: ApiResponse = {
              success: parsedResult.code === 200 || parsedResult.success === true,
              message: parsedResult.msg || parsedResult.message,
              data: parsedResult.data
            };
            resolve(result);
          } catch (error) {
            resolve({
              success: true,
              message: '删除设备单元成功',
              data: response.result as object
            });
          }
        } else {
          const errorMessage = typeof response.result === 'string' ? response.result : JSON.stringify(response.result);
          reject(new Error(`HTTP ${response.responseCode}: ${errorMessage}`));
        }
      }).catch((error: Error) => {
        reject(error);
      });
    });
  }
}