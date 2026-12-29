# lite-v 鸿蒙 App 认证适配实施总结

> **版本**: v1.1 | **日期**: 2026-10-10
> **关联文档**: [IoT设备控制统一认证模块变更文档](../../iot-web-ai/v11/docs/IoT设备控制统一认证模块变更文档.md)（服务端 v11）、[lite-v 鸿蒙 App认证改造](lite-v 鸿蒙 App认证改造.md)（改造前问题分析）
> **服务端代码**: `iot-web-ai/v11/auth.js`（统一认证模块）

---

## 1. 背景与评估结论

服务端 v11 将各服务分散认证重构为统一认证模块 `auth.js`：除公开白名单（`/api/auth`、`/api/auth/config`、`/api/ai`、`/api/ai-schedule`、`/api/advanced`）外，所有 `/api/*` 路由均要求 `Authorization: Bearer <token>` 请求头，Token 有效期 2 小时，存储于服务端进程内 Map（进程重启即失效），缺失/过期返回 `HTTP 401 {code:401, msg:...}`。

**改造前评估结论：app 无法正常工作，必须更新。**

| App 功能 | 服务端路由 | v11 认证要求 | 改造前 | 改造后 |
| --- | --- | --- | --- | --- |
| 登录 `login()` | POST /api/auth | 公开 | ✅ | ✅ |
| AI 指令 `sendAiCommand()` | POST /api/ai* | 公开白名单 | ✅ | ✅ |
| WebSocket 状态推送 | ws://:8090 | 无 HTTP 认证 | ✅ | ✅ |
| 设备列表 `getDevices()`/`getServerConfig()` | GET /api/config | 需 Token | ❌ 401 | ✅ |
| 设备状态 `getDeviceStatus()` | GET /api/status | 需 Token | ❌ 401 | ✅ |
| 设备控制 `controlUnit()` | POST /api/control-slot | 需 Token | ❌ 401 | ✅ |
| 文本/数据设置 `setTextValue()`/`setDataValue()` | POST /api/set-text、/api/set-data | 需 Token | ❌ 401 | ✅ |
| 定时任务（6 个方法） | /api/schedule* | 需 Token | ❌ 401 | ✅ |
| 设备组/单元管理（7 个方法） | /api/devices/* | 需 Token | ❌ 401 | ✅ |

**根因**：`login()` 已正确调用 `/api/auth`，但服务端返回的 `data.token` 被 app 丢弃；全项目无任何 `Authorization` 头代码；不处理 Token 过期。

---

## 2. 实施方案

### 2.1 架构设计

```
登录/自动认证 ──► ApiService.authToken（内存保存，进程生命周期）
                        │
                        ▼
        所有受保护 API ──► authedRequest(url, options)
                        │
                        ├─ 1. applyAuthHeader() 注入 Authorization: Bearer <token>
                        ├─ 2. 发起请求
                        └─ 3. 若 401 ──► refreshAuthToken()（单飞，防并发重复登录）
                                          ├─ 步骤1: 本地保存的凭据重新登录 POST /api/auth
                                          ├─ 步骤2: 回退 GET /api/auth/config（.env 自动认证）
                                          └─ 刷新成功后重试原请求一次
```

启动流程（`Index.ets tryAutoLogin()`，v1.1 增加步骤3 自愈回退与启动加载态）：

```
显示启动加载页（isStartupLoading，LoadingProgress，对齐 Android 版）
读取本地保存的凭据
  ├─ 有凭据 ──► 设置 ServerConfig（保存的地址）──► 步骤1: checkAuthConfig() 检测 .env 自动认证
  │                                                  ├─ autoAuthSuccess ──► 保存 Token，直接进入系统
  │                                                  ├─ 失败 ──► 步骤2: 本地凭据 performLogin()
  │                                                  │             ├─ 成功 ──► 进入系统
  │                                                  │             └─ 失败 ──► 步骤3: tryDefaultServerAutoAuth()
  │                                                  │                         （默认服务器 .env 自动认证自愈回退）
  │                                                  │                         ├─ 成功 ──► 修正保存的凭据地址 ──► 进入系统
  │                                                  │                         └─ 失败 ──► 显示登录页
  └─ 无凭据 ──► 步骤1: 内置默认服务器地址(<your-IP>:3002)检测 .env 自动认证
                   ├─ autoAuthSuccess ──► 保存 Token，直接进入系统（全新安装免登录）
                   └─ 失败 ──► ServerConfig.reset() 回滚 ──► 步骤2: 显示登录页
finally: isStartupLoading = false（无论成功进入主页还是显示登录页，都结束加载态）
```

### 2.2 关键设计决策

| 决策 | 原因 |
| --- | --- |
| Token 仅存内存（ApiService 单例字段），不持久化 | Token 2小时过期且存于服务端进程内存，持久化后 app 重启大概率已失效；"内存 Token + 本地凭据自动重登 + 401 刷新"更健壮，避免陈旧 Token 复杂度 |
| 401 自动重登+重试，而非引导用户手动重登 | Token 过期/服务端重启对用户无感，体验更优 |
| `refreshPromise` 单飞机制 | 多请求并发遇 401 时只触发一次重登，避免服务端 MQTT 连接风暴（每次登录服务端创建临时 MQTT 连接） |
| 重登两级回退（本地凭据 → .env 自动认证） | 覆盖本地保存的密码已在 Broker 修改失效、但服务端 .env 凭据仍有效的场景 |
| `checkAuthConfig()` 失败返回兜底响应、不抛异常 | 检测失败（服务器不可达/旧版服务端无此路由）不阻断启动，静默回退到凭据登录 |
| `/api/auth/config` 使用独立 10s 超时（`AUTH_CONFIG_TIMEOUT`） | 服务端 MQTT 验证最多 5s；避免服务器不可达时 30s 超时拖慢启动 |
| `login()` 走普通 `request()` 而非 `authedRequest()` | 避免"登录失败返回 401 → 触发重登 → 再登录"的递归/误触发 |
| 全部受保护 API 统一走 `authedRequest()`（含公开的 AI 路由） | 为将来服务端白名单收紧留余量，行为一致 |
| （v1.1）启动加载态 `isStartupLoading`：探测 `.env` 自动认证期间显示 LoadingProgress，`tryAutoLogin` 的 `finally` 结束 | 对齐 Android 版（MainScreen.kt `isStartupLoading`），避免探测期间闪现登录页 |
| （v1.1）本地凭据登录失败后回退默认服务器 `.env` 自动认证（步骤3） | 保存的服务器地址失效（如服务器 IP 由 <your-IP> 变更为 <your-IP>）时自动自愈，无需用户手动改地址；Android 版无此回退，地址失效会卡在登录页 |
| （v1.1）自愈成功后将保存的凭据修正为默认服务器地址（保留原用户名密码） | 下次启动免旧地址 10s+30s 超时，秒级进入；密码不动，服务端 `.env` 移除后仍可手动登录 |
| （v1.1）顶部"服务器: 地址"显示从 `@Computed serverDisplayAddress` 派生（`@Trace` 的 `indexData.serverIp/serverPort`） | `ServerConfig` 为普通静态类非可观察状态，直接调用 `getServerAddress()` 的 Text 在配置修改后不会刷新（ArkUI 依赖收集不跟踪静态方法）；派生属性保证配置保存后顶部显示立即更新 |

### 2.3 对《lite-v 鸿蒙 App认证改造》文档建议的取舍

| 文档建议 | 取舍 | 说明 |
| --- | --- | --- |
| 所有请求带 Authorization 头 | ✅ 采纳（前轮已实现） | 实现为 `authedRequest()`，优于文档的 `authFetch` |
| 登录成功提取保存 token | ✅ 采纳（前轮已实现） | 用类型化接口 `AuthResponseBody`/`LoginTokenData` 提取，规避文档中 `as any`、`'token' in obj` 等 ArkTS 违规写法 |
| Token 过期处理 | ✅ 采纳（前轮已实现） | 自动重登+重试，优于文档的"引导重新登录" |
| 启动时先调 GET /api/auth/config 检测 .env 凭据 | ✅ 采纳（本轮补齐） | `tryAutoLogin()` 步骤1，成功直接进入系统 |
| `LoginCredentials` 增加 token 字段、`saveToken()`/`loadToken()` 持久化 | ❌ 不采纳 | 见 2.2 设计决策第 1 条 |
| `authFetch` 每次请求读 LoginStorage 取 Token | ❌ 不采纳 | 每请求一次 Preferences 异步 IO，性能差；内存 Token 无此开销 |

---

## 3. 变更文件清单

### 3.1 `entry/src/main/ets/services/ApiService.ets`

| 变更 | 说明 |
| --- | --- |
| 新增导入 | `LoginStorage`（401 重登凭据来源） |
| 新增接口 | `LoginTokenData { token }`、`AuthResponseBody`（/api/auth 响应）、`AuthConfigResponse`（/api/auth/config 响应） |
| 新增常量 | `AUTH_CONFIG_TIMEOUT = 10000` |
| 新增成员 | `authToken`（内存 Token）、`refreshPromise`（重登单飞） |
| 新增方法 | `applyAuthHeader()`：注入 Bearer 头 |
| | `refreshAuthToken()` / `doRefreshAuthToken()`：401 后重登（本地凭据 → .env 自动认证两级回退） |
| | `authedRequest()`：受保护 API 统一入口（注入头 → 请求 → 401 重登并重试一次），公开给 ScheduleService 复用 |
| | `checkAuthConfig()`：GET /api/auth/config 检测 .env 自动认证，成功即保存 Token |
| | `createAuthConfigFallback()`：检测失败兜底响应 |
| 修改 `login()` | 成功时解析并保存 `data.token`；失败时解析服务端 `msg` 生成友好中文提示（如"认证失败：用户名或密码错误"），不再显示原始 `HTTP 401: {...}` |
| 修改 15 个 API 方法 | `getDevices`、`getDeviceStatus`、`controlUnit`、`setTextValue`、`setDataValue`、`getServerConfig`、`sendAiCommand`、设备组/单元 CRUD 7 个方法，全部由 `request` 改走 `authedRequest` |

### 3.2 `entry/src/main/ets/services/ScheduleService.ets`

6 个定时任务方法（`getAllSchedules`、`createSchedule`、`createRecurringSchedule`、`updateSchedule`、`deleteSchedule`、`toggleScheduleEnable`）改走 `ApiService.getInstance().authedRequest()`，删除各自的 `createHttp`/`destroy` 样板代码。

### 3.3 `entry/src/main/ets/pages/Index.ets`

- 导入 `AuthConfigResponse`
- `tryAutoLogin()`：设置 `ServerConfig` 后新增步骤1 —— 调 `checkAuthConfig()` 检测 `.env` 自动认证，成功则保存 Token、直接 `connectToServer()` 进入系统（提示"自动登录成功"）；失败走原步骤2 本地凭据登录
- `tryAutoLogin()` 无本地凭据分支：新增 `tryDefaultServerAutoAuth()` —— 使用内置默认服务器地址检测 `.env` 自动认证（全新安装免登录场景），成功直接进入系统，失败回滚配置显示登录页
- （v1.1）`tryAutoLogin()` 增加 `finally { this.isStartupLoading = false }`，保证探测成功/失败都正确结束启动加载态
- （v1.1）`tryAutoLogin()` 有凭据分支增加步骤3 —— `performLogin()` 失败后回退 `tryDefaultServerAutoAuth()` 自愈（保存的服务器地址失效场景）
- （v1.1）`performLogin()` 返回值由 `Promise<void>` 改为 `Promise<boolean>`（true = 登录成功进入主页面），供步骤3 回退判断；原有调用方（`saveServerConfig`/`saveConfig`）不受影响
- （v1.1）`tryDefaultServerAutoAuth()` 成功路径：若本地存有旧凭据，将保存的凭据修正为默认服务器地址（保留原用户名密码），避免下次启动再次对失效地址超时
- （v1.1）新增 `@Local isStartupLoading` 启动加载态 + `build()` 顶部 LoadingProgress 加载分支（"正在连接服务器..."）
- （v1.1）新增 `@Computed get serverDisplayAddress()`，顶部状态栏 `Text` 改用该派生属性，修复配置管理修改服务器后主页顶部地址不刷新的 bug

### 3.4 `entry/src/main/ets/model/ServerConfig.ets`

- 新增 `DEFAULT_SERVER_ADDRESS`（<your-IP>）/ `DEFAULT_SERVER_PORT`（3002）常量（与 v11 服务端部署一致）
- 新增 `reset()` 方法：默认地址自动认证失败时回滚到未配置状态，避免残留配置引发无效请求

### 3.5 未改动文件

| 文件 | 原因 |
| --- | --- |
| `utils/LoginStorage.ets` | 重登凭据来源，接口已满足需求；不持久化 Token 故无需扩展 |
| `services/WebSocketService.ets` | 服务端 8090 状态服务无 HTTP 认证 |
| `entryability/EntryAbility.ets` | LoginStorage 初始化逻辑不变 |

---

## 4. 验证情况

| 验证项 | 方法 | 结果 |
| --- | --- | --- |
| 静态检查 | `arkts_check`（ApiService.ets、ScheduleService.ets、Index.ets） | 通过，无 ArkTS 违规 |
| 编译 | `devecocli build` | BUILD SUCCESSFUL |
| 部署 | `devecocli run` → 设备 your-ip:43101 | 安装启动成功 |
| （v1.1）自愈回退实测 | 保存凭据指向失效地址 <your-IP>:3002，重启 app 抓 hilog | 旧地址探测 10s 超时 + 登录 30s 超时后，52ms 完成默认服务器 `.env` 自动认证进入主页（9 个设备组），凭据自动修正为 <your-IP> 并持久化 |
| （v1.1）自愈后启动速度 | 凭据修正后重启 app | 46ms 完成自动认证（hilog "Auto auth via server env credentials succeeded"），无超时等待 |

> 注：`devecocli run` 冒烟检查可能报 `FAIL_BLANK`，为启动加载页（白底 + LoadingProgress）触发 hamming 空白检测的已知误报，像素统计（灰度级 231、StdDev 35.3）证实页面非空白，可忽略。

### 4.1 人工联调测试点

| # | 测试项 | 预期 |
| --- | --- | --- |
| 1 | 正确账号密码登录 | 提示"登录成功"，设备列表正常加载（Token 生效） |
| 2 | 错误密码登录 | 显示"认证失败：用户名或密码错误"（非原始 HTTP 错误串） |
| 3 | 设备控制、定时任务增删改、设备组管理 | 全部操作成功，服务端无 401 |
| 4 | 服务端配置 .env 凭据后启动 app | 提示"自动登录成功"，无需本地账号密码 |
| 5 | 重启服务端进程后操作设备（Token 全部失效） | app 自动重登并操作成功，无需手动退出 |
| 6 | 本地保存密码失效（Broker 改密）+ 服务端 .env 凭据有效 | 401 后经 .env 自动认证自动恢复 |
| 7 | AI 指令（"打开客厅灯"类） | 仍正常（公开路由，回归验证） |
| 8 | WebSocket 实时状态推送 | 正常（回归验证） |

---

## 5. 兼容性与回滚

- **向后兼容**：旧服务端（v9，无认证）会忽略多余的 `Authorization` 头，改造后 app 天然兼容旧服务端。
- **服务端不可达/旧版无 /api/auth/config 路由**：`checkAuthConfig()` 返回兜底响应，静默回退到本地凭据登录，不阻断启动。
- **回滚方案**：v1.0 改动为 3 个 `.ets` 文件，`git checkout -- entry/src/main/ets/services/ApiService.ets entry/src/main/ets/services/ScheduleService.ets entry/src/main/ets/pages/Index.ets` 即可恢复；v1.1 改动仅 `entry/src/main/ets/pages/Index.ets` 一个文件；无配置、资源、权限变更。

---

## 6. 已知限制

- Token 不跨服务进程：Token 存于各服务进程内 Map。app 默认连 3002（控制服务），`/api/devices/*` 由 3002 校验后自行代理到 3001，app 无需持有 3001 的 Token。与 Web 前端行为一致。
- `.env` 自动认证的地址来源：优先使用本地保存的服务器地址；全新安装（无任何本地数据）时使用内置默认服务器地址 `<your-IP>:3002`。（v1.1 起）保存的地址失效时自动回退默认服务器自愈并修正凭据，实际部署地址与默认地址都不同时才会回退到登录页手动配置。服务端未配置 .env 凭据时该路径不生效，走正常登录。
- 默认服务器地址 `<your-IP>:3002` 为 app 内硬编码（`ServerConfig.ets`，与 Android 版 `ServerConfig.kt` 一致），服务器迁移后需改源码重新编译，或依赖 v1.1 自愈回退自动切换。
- 本地凭据仍为用户名+密码明文存储于 Preferences（既有行为，与 Web 前端 localStorage 存 token 的风险面相当），本次未改动。
- （v1.1）自愈回退触发时，`performLogin` 已先记录一次登录失败（失败计数 +1）；若随后自愈成功进入系统，登录成功后会清零失败记录，不影响正常使用；但极端情况下（保存地址失效且默认服务器 `.env` 也失效）每次启动失败计数会累积，达到阈值触发账户锁定提示，需在登录页等待锁定期或正确登录后清零。

---

**版本**: v1.1
**日期**: 2026-10-10
**适用项目**: lite-v（com.mh.ai_iot_harmony_app_lite）× IoT Web AI v11
