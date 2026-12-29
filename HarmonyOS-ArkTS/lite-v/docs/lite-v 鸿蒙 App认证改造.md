## lite-v 鸿蒙 App认证改造

---

### 问题汇总

| 问题               | 现状                                               | 应该（符合 v11 统一认证）                    |
| ------------------ | -------------------------------------------------- | -------------------------------------------- |
| 启动时无自动认证   | 直接用本地存储的 username/password 登录            | 先调 `GET /api/auth/config` 检测 `.env` 凭据 |
| 存储凭据非 Token   | `LoginCredentials` 存 `username` + `password` 明文 | 应存 `token`                                 |
| API 请求不带 Token | 所有请求无 `Authorization` 头                      | 所有请求带 `Authorization: Bearer <token>`   |
| Token 响应丢弃     | `login()` 返回 `{code:200, data:{token}}` 但未提取 | 登录成功后保存 `result.data.token`           |
| Token 过期无感知   | 不处理 Token 过期                                  | Token 过期后引导重新登录                     |

---

### 根本原因

**`ApiService.ets` 中所有受保护 API 请求缺少 `Authorization` 头**：

```javascript
// ❌ 当前 — getDevices() 请求（无 Token）
const options: http.HttpRequestOptions = {
  method: http.RequestMethod.GET,
  connectTimeout: HTTP_TIMEOUT,
  readTimeout: HTTP_TIMEOUT
  // ← 缺少 header: { 'Authorization': 'Bearer <token>' }
};

// ✅ 应该 — 所有请求统一加 Token
const options: http.HttpRequestOptions = {
  method: http.HttpRequest,
  header: {
    'Content-Type': 'application/json',
    'Authorization': 'Bearer ' + token  // ← 新增
  },
  // ...
};
```

`/api/auth` 登录接口本身是公开的没问题，但登录后所有其他 API（`/api/config`、`/api/status` 等）都会被 `authMiddleware` 拦截返回 401。

---

### 需要的修改（4 处）

**1. 新增 Token 存储字段** — `LoginCredentials` 类型中：
```typescript
// 新增 token 字段
interface LoginCredentials {
  serverAddress: string;
  serverPort: number;
  username: string;
  password: string;
  token: string;   // ← 新增
}
```

**2. 新增 `checkAuthConfig()` 自动认证** — `Index.ets` 启动时：
```typescript
// 启动时检测 .env 凭据是否可自动认证
async checkAuthConfig(): Promise<{ autoAuthSuccess: boolean, token?: string }> {
  const response = await ApiService.getInstance().checkAuthConfig();
  if (response.autoAuthSuccess && response.token) {
    await this.loginStorage.saveToken(response.token);
    return { autoAuthSuccess: true, token: response.token };
  }
  return { autoAuthSuccess: false };
}
```

**3. 登录成功后提取并保存 Token** — `Index.ets` `performLogin()` 中：
```typescript
if (response.success) {
  const token = (response as any).data?.token;  // ← 从响应中提取 token
  const credentials: LoginCredentials = {
    // ...其他字段...
    token: token || ''
  };
  await this.loginStorage.saveCredentials(credentials);
}
```

**4. `ApiService.ets` 全局 `authFetch` 等效方法** — 所有请求统一加 Token：
```typescript
// 新增私有方法
private async authRequest(url: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
  const token = AppStorage.get<string>('authToken') || '';
  if (token) {
    options.header['Authorization'] = 'Bearer ' + token;
  }
  return this.request(url, options);
}

// 将所有 this.request(url, options) 替换为 this.authRequest(url, options)
// 影响方法：getDevices(), getDeviceStatus(), getScheduleList(), 
//          addSchedule(), deleteSchedule(), controlDevice(), setData(), setText() 等
```

---

### 影响范围

`ApiService.ets` 中以下方法均需改造为带 Token：

```
getDevices()           L299    ❌
getDeviceStatus()      L344    ❌
getScheduleList()      L468    ❌
addSchedule()          L535    ❌
deleteSchedule()       L580    ❌
updateSchedule()       L624    ❌
controlDevice()        L676    ❌
setData()              L751    ❌
setText()              L797    ❌
sendAiRequest()        L953    ❌
getAiScheduleList()    L1007   ❌
```

共约 **11 个方法**需改造，加上 `LoginCredentials` 类型扩展和 `Index.ets` 登录流程改造。
以下是需要修改的 4 个文件的详细步骤：

---

## 修改 1：`LoginStorage.ets`

**文件**：`lite-v\entry\src\main\ets\utils\LoginStorage.ets`

### A. `LoginCredentials` 接口（第 6 行）— 新增 `token` 字段

**找到**：
```typescript
export interface LoginCredentials {
  serverAddress: string;
  serverPort: number;
  username: string;
  password: string;
}
```

**改为**：
```typescript
export interface LoginCredentials {
  serverAddress: string;
  serverPort: number;
  username: string;
  password: string;
  token: string;   // 新增：Bearer Token
}
```

---

### B. `saveCredentials` 方法（约第 70 行）— 无需修改

序列化时会自动包含 `token` 字段，无需改动。

---

### C. `loadCredentials` 方法（约第 96 行）— 新增 token 兼容读取

**找到**（约第 107-109 行）：
```typescript
const credentials: LoginCredentials = JSON.parse(credentialsJson);
return credentials;
```

**改为**：
```typescript
const credentials: LoginCredentials = JSON.parse(credentialsJson);
if (!credentials.token) {
  credentials.token = '';  // 兼容旧版本存储（无 token 字段）
}
return credentials;
```

---

### D. 新增 `saveToken` 和 `loadToken` 方法

**在 `LoginStorage` 类中，`loadCredentials` 方法之后添加**：

```typescript
async saveToken(token: string): Promise<boolean> {
  try {
    await this.ensureInitialized();
    const credentials = await this.loadCredentials();
    if (credentials) {
      credentials.token = token;
      return await this.saveCredentials(credentials);
    }
    return false;
  } catch (error) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'saveToken failed: %{public}s', [error instanceof Error ? error.message : String(error)]);
    return false;
  }
}

async loadToken(): Promise<string> {
  try {
    await this.ensureInitialized();
    const credentials = await this.loadCredentials();
    return credentials?.token || '';
  } catch (error) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'loadToken failed: %{public}s', [error instanceof Error ? error.message : String(error)]);
    return '';
  }
}
```

---

## 修改 2：`ApiService.ets`

**文件**：`lite-v\entry\src\main\ets\services\ApiService.ets`

### A. 新增接口和常量

**在文件顶部（约第 100 行，常量定义之后、class 之前）添加**：

```typescript
// 认证配置响应体（对应 GET /api/auth/config）
export interface AuthConfigResponse {
  code: number;
  hasCredentials: boolean;
  requireAuth: boolean;
  autoAuthSuccess: boolean;
  username: string | null;
  token?: string;
  msg?: string;
}
```

---

### B. 新增 `authFetch` 私有方法

**在 `request` 方法之后（约第 149 行）、`checkDestroyed` 之前添加**：

```typescript
// 统一认证请求方法：自动携带 Bearer Token
private async authFetch(url: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
  try {
    const credentials = await LoginStorage.getInstance().loadCredentials();
    const token = credentials?.token || '';
    if (token) {
      const headers = options.header as Record<string, string> || {};
      headers['Authorization'] = 'Bearer ' + token;
      options.header = headers;
    }
    return this.request(url, options);
  } catch (error) {
    return this.request(url, options);
  }
}
```

**注意**：需要在文件顶部 import 中添加：
```typescript
import { LoginStorage } from '../utils/LoginStorage';
```

---

### C. 新增 `checkAuthConfig` 公开方法

**在 `login` 方法之后（约第 298 行）添加**：

```typescript
// 检测 .env 凭据是否可自动认证（GET /api/auth/config）
async checkAuthConfig(): Promise<AuthConfigResponse> {
  this.checkDestroyed();
  const baseUrl = ServerConfig.getApiBaseUrl();
  const url = `${baseUrl}/api/auth/config`;
  const options: http.HttpRequestOptions = {
    method: http.RequestMethod.GET,
    connectTimeout: HTTP_TIMEOUT,
    readTimeout: HTTP_TIMEOUT
  };

  return new Promise<AuthConfigResponse>((resolve) => {
    this.request(url, options).then((response: http.HttpResponse) => {
      if (response.responseCode === 200) {
        try {
          const parsed: AuthConfigResponse = JSON.parse(response.result as string);
          resolve(parsed);
        } catch {
          resolve({ code: 500, hasCredentials: false, requireAuth: true, autoAuthSuccess: false, username: null });
        }
      } else {
        resolve({ code: response.responseCode, hasCredentials: false, requireAuth: true, autoAuthSuccess: false, username: null });
      }
    }).catch(() => {
      resolve({ code: 500, hasCredentials: false, requireAuth: true, autoAuthSuccess: false, username: null });
    });
  });
}
```

---

### D. 改造所有受保护 API 请求 — 将 `this.request` 替换为 `this.authFetch`

以下 11 处方法中的 `this.request(url, options)` 全部替换为 `this.authFetch(url, options)`：

| 方法                  | 行号约 | 替换                           |
| --------------------- | ------ | ------------------------------ |
| `getDevices()`        | L299   | `this.authFetch(url, options)` |
| `getDeviceStatus()`   | L344   | `this.authFetch(url, options)` |
| `getScheduleList()`   | L468   | `this.authFetch(url, options)` |
| `addSchedule()`       | L535   | `this.authFetch(url, options)` |
| `deleteSchedule()`    | L580   | `this.authFetch(url, options)` |
| `updateSchedule()`    | L624   | `this.authFetch(url, options)` |
| `controlDevice()`     | L676   | `this.authFetch(url, options)` |
| `setData()`           | L751   | `this.authFetch(url, options)` |
| `setText()`           | L797   | `this.authFetch(url, options)` |
| `sendAiRequest()`     | L953   | `this.authFetch(url, options)` |
| `getAiScheduleList()` | L1007  | `this.authFetch(url, options)` |

**示例** — `getDevices()` 修改：

**找到**：
```typescript
return new Promise<DeviceApiResponse>((resolve, reject) => {
  this.request(url, options).then((response: http.HttpResponse) => {
```

**改为**：
```typescript
return new Promise<DeviceApiResponse>((resolve, reject) => {
  this.authFetch(url, options).then((response: http.HttpResponse) => {
```

---

## 修改 3：`Index.ets` — 启动时自动认证

**文件**：`lite-v\entry\src\main\ets\pages\Index.ets`

### A. `tryAutoLogin` 方法改为先检测 `.env` 凭据

**找到**（约 L890-918）：
```typescript
private async tryAutoLogin(): Promise<void> {
  try {
    const credentials = await this.loginStorage.loadCredentials();
    if (credentials && credentials.username && credentials.password) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Found saved credentials, attempting auto-login');
      this.indexData.isAutoLogin = true;
      this.indexData.serverIp = credentials.serverAddress;
      this.indexData.serverPort = String(credentials.serverPort);
      this.indexData.username = credentials.username;
      this.indexData.password = credentials.password;
      await this.performLogin();
    } else {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'No saved credentials found, showing login page');
    }
  } catch (error) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'Auto-login failed: %{public}s', [error instanceof Error ? error.message : String(error)]);
  }
}
```

**改为**：
```typescript
private async tryAutoLogin(): Promise<void> {
  try {
    // 步骤1：尝试从 .env 凭据自动认证（服务端自动签发 Token）
    const authResult = await ApiService.getInstance().checkAuthConfig();
    if (authResult.autoAuthSuccess && authResult.token) {
      hilog.info(LOG_DOMAIN, LOG_TAG, '[认证] .env 凭据自动认证成功');
      // 直接加载设备（无需本地存储用户名密码）
      await this.loginStorage.saveToken(authResult.token);
      this.indexData.isAutoLogin = true;
      this.connectToServer();
      return;
    }

    // 步骤2：尝试本地存储的凭据登录
    const credentials = await this.loginStorage.loadCredentials();
    if (credentials && credentials.username && credentials.password) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Found saved credentials, attempting auto-login');
      this.indexData.isAutoLogin = true;
      this.indexData.serverIp = credentials.serverAddress;
      this.indexData.serverPort = String(credentials.serverPort);
      this.indexData.username = credentials.username;
      this.indexData.password = credentials.password;
      await this.performLogin();
    } else {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'No saved credentials found, showing login page');
    }
  } catch (error) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'Auto-login failed: %{public}s', [error instanceof Error ? error.message : String(error)]);
  }
}
```

---

### B. `performLogin` 成功后保存 Token

**找到**（约 L965-978）：
```typescript
if (response.success) {
  hilog.info(LOG_DOMAIN, LOG_TAG, 'Login successful');
  await this.loginStorage.clearLoginFailureRecord();

  const credentials: LoginCredentials = {
    serverAddress: this.indexData.serverIp,
    serverPort: parseInt(this.indexData.serverPort || '3002'),
    username: this.indexData.username,
    password: this.indexData.password
  };
  await this.loginStorage.saveCredentials(credentials);
```

**改为**：
```typescript
if (response.success) {
  hilog.info(LOG_DOMAIN, LOG_TAG, 'Login successful');
  await this.loginStorage.clearLoginFailureRecord();

  // 从响应中提取 token（后端返回 { code:200, data:{ token } }）
  const token = (response.data as any)?.token || '';
  const credentials: LoginCredentials = {
    serverAddress: this.indexData.serverIp,
    serverPort: parseInt(this.indexData.serverPort || '3002'),
    username: this.indexData.username,
    password: this.indexData.password,
    token: token
  };
  await this.loginStorage.saveCredentials(credentials);
```

---

### C. 手动保存 Token（设置页面）

**找到**（约 L1554-1561，`saveSettings` 相关）：
```typescript
const credentials: LoginCredentials = {
  serverAddress: this.indexData.serverIp,
  serverPort: parseInt(this.indexData.serverPort || '3002'),
  username: this.indexData.username,
  password: this.indexData.password
};
await this.loginStorage.saveCredentials(credentials);
```

**改为**（加上 `token` 字段，从当前存储读取）：
```typescript
const existing = await this.loginStorage.loadCredentials();
const credentials: LoginCredentials = {
  serverAddress: this.indexData.serverIp,
  serverPort: parseInt(this.indexData.serverPort || '3002'),
  username: this.indexData.username,
  password: this.indexData.password,
  token: existing?.token || ''
};
await this.loginStorage.saveCredentials(credentials);
```

---

## 修改 4：`ApiService.ets` — `login` 响应提取 Token

**文件**：`lite-v\entry\src\main\ets\services\ApiService.ets`

`login` 方法在 `response.success = true` 时应将 `data` 设为 `{ token }` 对象，方便前端提取：

**找到**（约 L269-277）：
```typescript
const result: ApiResponse = {
  success: parsedResult.code === 200 || parsedResult.success === true,
  message: parsedResult.msg || parsedResult.message,
  data: parsedResult.data || null
};
```

**改为**：
```typescript
const result: ApiResponse = {
  success: parsedResult.code === 200 || parsedResult.success === true,
  message: parsedResult.msg || parsedResult.message,
  // 兼容两种响应格式：{ data: { token } } 或 { token }（v11 统一认证返回前者）
  data: (parsedResult.data && typeof parsedResult.data === 'object' && 'token' in parsedResult.data)
    ? parsedResult.data
    : { token: (parsedResult as any).token || null }
};
```

---

## 修改汇总

| 文件               | 修改点 | 说明                                                         |
| ------------------ | ------ | ------------------------------------------------------------ |
| `LoginStorage.ets` | A~D    | `LoginCredentials` + token 字段、`saveToken`、`loadToken`    |
| `ApiService.ets`   | A~D    | `AuthConfigResponse` 接口、`authFetch` 方法、`checkAuthConfig` 方法、11 处 `request`→`authFetch` |
| `Index.ets`        | A~C    | 启动时自动认证流程、登录保存 Token、设置页面保存 Token       |
| `ApiService.ets`   | E      | `login` 响应提取 Token                                       |