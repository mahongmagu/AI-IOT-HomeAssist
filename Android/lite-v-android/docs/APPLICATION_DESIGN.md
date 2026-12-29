# AI-IoT 设备控制系统 — Android app设计与实现文档

## 一、项目概述

**AI-IoT 设备控制系统** 是一款基于 Android 原生 Kotlin + Jetpack Compose 开发的智能物联网设备控制客户端。通过 HTTP REST API 与远程服务器通信，结合 WebSocket 实时推送，实现对 IoT 设备组的状态监控、开关控制、定时任务编排和 AI 语音/文字指令交互。

| 项目 | 内容 |
|------|------|
| 包名 | `com.mh.ai_iot_android` |
| 语言 | Kotlin |
| UI 框架 | Jetpack Compose（Material 3） |
| 最低 SDK | Android 8.0 (API 26) |
| 目标 SDK | Android 14 (API 34) |
| 版本 | 1.0.0 |

---

## 二、架构设计

### 2.1 分层架构

```
┌──────────────────────────────────────────────┐
│  UI Layer (Compose Screens)                  │
│  MainScreen / DeviceDetailScreen             │
│  ConfigDialog / ScheduleEditDialog / etc.    │
├──────────────────────────────────────────────┤
│  Service Layer                               │
│  ApiService / WebSocketService / ScheduleSvc │
├──────────────────────────────────────────────┤
│  Model Layer                                 │
│  DeviceGroup / DeviceUnit / Schedule / etc.  │
├──────────────────────────────────────────────┤
│  Util Layer                                  │
│  LoginStorage / CryptoUtil / ScreenAdaptUtil │
├──────────────────────────────────────────────┤
│  Config Layer                                │
│  DeviceIcons / ServerConfig                  │
└──────────────────────────────────────────────┘
```

### 2.2 技术栈

| 类别 | 技术 | 用途 |
|------|------|------|
| UI | Jetpack Compose + Material 3 | 声明式 UI 构建 |
| 导航 | Navigation Compose | 主界面 ↔ 设备详情页导航 |
| HTTP | OkHttp 4.12 | REST API 通信（30s 超时） |
| WebSocket | OkHttp WebSocket | 设备状态实时推送 + 心跳保活 |
| JSON | Gson 2.10 | 请求/响应序列化 |
| 异步 | Kotlin Coroutines | 异步任务调度 |
| 存储 | DataStore Preferences | 凭证持久化 |
| 加密 | Android Keystore + AES-256-GCM | 凭证硬件级加密 |
| 语音 | 华为 HMS ML Kit ASR SDK 3.11.0 | 语音指令输入（标准 SpeechRecognizer 在 HarmonyOS 4.x 不可用时的替代方案） |
| 云服务 | 华为 AGC (AppGallery Connect) 1.9.4 | ML Kit 鉴权与云端识别 |

### 2.3 导航结构

```
MainActivity
  └─ NavHost (startDestination = "main")
       ├─ "main"           → MainScreen
       │   ├─ ConfigurationPage（未配置时）
       │   ├─ DeviceCard 网格（主界面）
       │   ├─ AiControlPanel（AI语音文字控制）
       │   └─ ConfigDialog（菜单→配置）
       └─ "detail/{groupName}" → DeviceDetailScreen
           ├─ UnitCard 网格（设备单元）
           ├─ ScheduleListDialog（定时任务列表）
           ├─ ScheduleEditDialog（添加定时任务）
           ├─ DataEditDialog（数值编辑）
           └─ TextEditDialog（文本编辑）
```

---

## 三、功能清单

### 3.1 设备管理
| 功能 | 说明 | 实现位置 |
|------|------|----------|
| 设备组列表 | 网格展示所有设备组卡片，支持 2/3 列自适应 | `MainScreen` LazyVerticalGrid |
| 设备组详情 | 展示设备组名称、ID，设备单元列表 | `DeviceDetailScreen` |
| 图标颜色映射 | 根据 control 单元状态显示不同颜色 | `DeviceCard` bgColor |
| 离线状态 | 离线卡片灰度化 (alpha=0.6) + 灰色背景；control 和 state 类型均参与检测 | `DeviceCard` cardAlpha |
| 一键开关 | 设备卡片上的全部 ON/OFF 切换 | `DeviceCard` onToggleAll |
| 设备单元控制 | control/state/data/text 四种类型单元操作 | `UnitCard` |
| 手动/自动模式切换 | modeCapable 控制单元显示 AUTO/MANUAL 切换按钮，切换前确认、失败回滚 | `UnitCard` + `DeviceDetailScreen`（V12 新增） |

### 3.2 图标颜色规则（6.3 章节）

| 条件 | 颜色 | 十六进制 |
|------|------|----------|
| 设备离线 | 灰色 | `#9E9E9E` |
| 全部 control 单元 ON | 绿色 | `#4CAF50` |
| 部分 control 单元 ON | 橙色 | `#FF9800` |
| 全部 control 单元 OFF | 黑色 | `#000000` |
| 无 control 单元 | 中性灰 | `#757575` |

### 3.2 图标颜色规则（6.3 章节）

| 条件 | 颜色 | 十六进制 |
|------|------|----------|
| 设备离线 | 灰色 | `#9E9E9E` |
| 全部 control 单元 ON | 绿色 | `#4CAF50` |
| 部分 control 单元 ON | 橙色 | `#FF9800` |
| 全部 control 单元 OFF | 黑色 | `#000000` |
| 无 control 单元 | 中性灰 | `#757575` |

**离线判定策略（V11 更新）**：
- **control 一票否决**：任意 1 个 control 单元离线 → 整个设备组灰色
- **state 全军覆没**：仅当所有 state 单元都离线时 → 整个设备组灰色
- 两个策略为"或"关系：`isOffline = control_任一离线 || state_全部离线`

### 3.3 连接状态
| 功能 | 说明 |
|------|------|
| HTTP 连接状态 | 顶部栏显示服务器地址 + 已连接/未连接 |
| WebSocket 连接状态 | 底部栏显示控制连接：已连接/未连接 |
| 自动重连 | WebSocket 断线自动重连，最多 5 次，间隔 3 秒 |
| 心跳保活 | 每 30 秒发送 ping 消息 |
| 连接超时 | 10 秒未建立连接则关闭并重试 |

### 3.4 认证与安全
| 功能 | 说明 |
|------|------|
| 用户登录 | 用户名/密码通过 `/api/auth` 验证 |
| 凭证加密存储 | AES-256-GCM + Android Keystore 硬件加密 |
| 自动登录 | 启动时自动加载加密凭证，静默跳转主界面 |
| 登录锁定 | 5 次失败后锁定 30 分钟 |
| 旧数据兼容 | 支持明文存储数据自动迁移至加密格式 |
| 输入校验 | 用户名仅字母数字下划线，长度 ≤100 |

### 3.5 AI 语音/文字控制
| 功能 | 说明 |
|------|------|
| 文字指令 | 输入框 + 发送按钮，发送到 `/api/ai-advanced` |
| 语音识别 | 长按 🎤 按钮录音，松手自动填入识别结果并发送指令 |
| 多引擎适配 | Google/Android SpeechRecognizer 优先，不可用时降级到华为 HMS ML Kit ASR |
| 权限请求 | 运行时 `RECORD_AUDIO` 权限申请 |
| 按钮状态 | 录音中按钮变红，无法识别时变灰 |
| 实时识别 | 使用 `FEATURE_WORDFLUX` 流式模式，`onRecognizingResults` 持续更新缓存 |
| 错误处理 | 分类提示音频错误/网络错误/无匹配/服务异常 |
| 定时指令路由 | 包含时间关键词的指令路由到 `/api/ai-schedule` |

### 3.6 定时任务
| 功能 | 说明 |
|------|------|
| 任务列表 | 查看所有定时任务，支持删除 |
| 创建任务 | 支持一次性/每天/每周，选择时间+命令 |
| 任务命名 | 自动生成：位置-设备组-设备单元-任务N |
| 类型 | ONCE / DAILY / WEEKLY |

### 3.7 配置管理
| 功能 | 说明 |
|------|------|
| 初始配置页 | 输入服务器地址、端口、用户名、密码 |
| 运行时修改 | 菜单 → 配置，修改后即时生效 |
| 配置预填 | 修改配置时自动填充当前服务器信息 |

### 3.8 屏幕适配
| 宽度 | 设备组列数 | 设备单元列数 |
|------|-----------|-------------|
| ≥840dp（平板横屏） | 3 | 2 |
| 600-839dp（平板竖屏/大屏手机） | 2 | 2 |
| <600dp（手机） | 2 | 1 |

---

## 四、代码结构

```
app/src/main/java/com/mh/ai_iot_android/
├── AIIoTApplication.kt          # Application 入口，初始化 LoginStorage
├── MainActivity.kt              # 唯一 Activity，配置 NavHost 导航
│
├── config/
│   └── DeviceIcons.kt           # 设备图标映射表（60+ 设备类型 → emoji）
│
├── model/
│   ├── DeviceModel.kt           # DeviceGroup / DeviceUnit 数据类
│   ├── ServerConfig.kt          # 服务器配置单例（地址/端口/WebSocket）
│   ├── ScheduleModel.kt         # Schedule / ScheduleRequest / ScheduleUtil
│   └── IndexData.kt             # 全局状态数据类（遗留）
│
├── service/
│   ├── ApiService.kt            # HTTP API 服务（登录/设备/控制/AI/定时）
│   ├── WebSocketService.kt      # WebSocket 服务（连接/重连/心跳/状态更新）
│   └── ScheduleService.kt       # 定时任务 CRUD 服务
│
├── ui/
│   ├── theme/
│   │   ├── Color.kt             # 颜色常量定义
│   │   └── Theme.kt             # Material 3 主题配置
│   └── screen/
│       ├── MainScreen.kt        # 主界面（设备网格 + AI控制面板）
│       └── DeviceDetailScreen.kt # 设备详情页（单元控制 + 定时任务）
│
└── util/
    ├── LoginStorage.kt          # 凭证加密持久化（DataStore + AES-256-GCM）
    ├── CryptoUtil.kt            # 加密工具（Android Keystore）
    ├── ScreenAdaptUtil.kt       # 屏幕适配工具（列数/平板判断）
    └── HuaweiAsrHelper.kt       # 华为 HMS ML Kit ASR 语音识别封装
```

### 4.1 文件职责详解

#### `AIIoTApplication.kt`
应用入口，在 `onCreate()` 中初始化 `LoginStorage`（绑定 ApplicationContext 到 DataStore）和 `AGConnectInstance`（华为 AGC 服务初始化，用于 ML Kit 鉴权）。

#### `MainActivity.kt`
唯一 Activity，使用 `setContent` 搭建 Compose 界面。通过 `NavHost` 管理两个路由：
- `"main"` → `MainScreen`（携带 `onNavigateToDetail` 回调）
- `"detail/{groupName}"` → `DeviceDetailScreen`（携带 `groupName` 和 `onNavigateBack` 回调）

#### `config/DeviceIcons.kt`
定义 60+ 设备类型的 key → emoji 映射表，提供 `getIconByKey(key)` 查找函数。默认图标 🏠。

#### `model/DeviceModel.kt`
核心数据模型：
- `DeviceGroup`：设备组（id, name, displayName, location, units, icon, hasControlUnit, isOffline）
- `DeviceUnit`：设备单元（id, name, type, status, customIcon）+ 模式字段（V12 新增）：
  - `modeCapable: Boolean` — 持久标识，控制单元是否支持手动/自动切换（设备实时状态只写 status，不会覆盖该字段）
  - `modeManual: Boolean` — 运行模式（true=手动，false=自动），作为界面初始模式
  - `autoState` / `manualState: String` — 自动/手动模式各自的状态（默认 "OFF"）
- type 枚举：`control`（开关） / `state`（状态传感器） / `text`（文本） / `data`（数值）

#### `model/ServerConfig.kt`
运行时服务器配置单例：
- `serverAddress` / `serverPort`：HTTP API 地址
- `wsPort=8090` / `wsPath="/"`：WebSocket 地址
- `getApiBaseUrl()`：`http://serverAddress:serverPort`
- `getWebSocketUrl()`：`ws://serverAddress:wsPort/wsPath`

#### `model/ScheduleModel.kt`
定时任务相关：
- `Schedule`：定时任务数据类
- `ScheduleRequest`：API 请求体
- `ScheduleUtil`：时间格式化工具（本地时区 → UTC、每周下次时间计算等）

#### `service/ApiService.kt`
HTTP 通信层，单例模式，基于 OkHttp：
| 方法 | 端点 | 说明 |
|------|------|------|
| `login()` | POST `/api/auth` | 用户认证 |
| `getDevices()` | GET `/api/config` | 获取设备配置 → 转换为 DeviceGroup 列表 |
| `controlUnit()` | POST `/api/control-slot` | 控制设备单元 |
| `sendAiCommand()` | POST `/api/ai-advanced` 或 `/api/ai-schedule` | AI 指令 |
| `setTextValue()` | POST `/api/set-text` | 设置 text 类型单元值 |
| `setDataValue()` | POST `/api/set-data` | 设置 data 类型单元值 |

设备类型校验 `validateDeviceUnitType()`：仅 `control/state/text/data` 四种合法类型，其余映射为 `"other"` 避免污染颜色计算。

配置转换 `transformServerConfigToDeviceGroups()`（V12 更新）：`GET /api/config` 响应中的 `ServerConfigUnitItem` 含 `modeCapable/modeManual/autoState/manualState` 四字段，转换时映射到 `DeviceUnit`；识别依据仅为持久标志 `modeCapable`，不依赖 status 组合（与 Web 端 `parseUnitModeCfg()` 原则一致）。

#### `service/WebSocketService.kt`
WebSocket 通信层，单例模式：
- **全局状态持有**：`deviceGroupsState: MutableState<List<DeviceGroup>>`，跨 Composable 生命周期
- **自动重连**：最多 5 次，间隔 3 秒
- **心跳保活**：每 30 秒发送 `{"type":"ping","timestamp":...}`
- **连接超时**：10 秒未建立连接自动关闭重试
- **callback 机制**：`stateUpdateCallback`（状态更新） + `connectionCallback`（连接状态）
- **状态归一化**：`normalizeStateValue()` 将 Boolean/Any 统一转为 "ON"/"OFF" 字符串
- **设备组匹配**：按 unitId 前缀匹配或遍历查找所属 DeviceGroup
- **离线判定**：`updateDeviceGroupState()` 实现 control 一票否决 + state 全军覆没双策略：
  - `deviceOffline` = WebSocket 消息中 `online: false`
  - `stateAllOffline` = 所有 state 单元 status 均为 "OFFLINE"
  - `isOffline` = `deviceOffline || stateAllOffline`

#### `service/ScheduleService.kt`
定时任务 CRUD 服务，单例模式：
| 方法 | 端点 | 说明 |
|------|------|------|
| `getAllSchedules()` | GET `/api/schedule` | 获取全部任务 |
| `createSchedule()` | POST `/api/schedule` | 创建一次性/每天任务 |
| `createRecurringSchedule()` | POST `/api/schedule/recurring` | 创建周期任务 |
| `updateSchedule()` | PUT `/api/schedule/{id}` | 更新任务 |
| `deleteSchedule()` | DELETE `/api/schedule/{id}` | 删除任务 |

#### `ui/screen/MainScreen.kt`
主界面 Composable（~970 行），包含 6 个子组件：

| 组件 | 职责 |
|------|------|
| `MainScreen` | 主入口，状态管理，三态渲染（loading/配置/主界面） |
| `DeviceCard` | 设备组卡片，图标颜色映射 + 一键开关 |
| `AiControlPanel` | AI 语音/文字控制面板，含权限请求和语音识别 |
| `BottomStatusBar` | 底部状态栏（设备组数/在线设备/WebSocket 连接状态） |
| `ConfigurationPage` | 首次配置登录页面 |
| `ConfigDialog` | 运行时修改配置弹窗 |

关键状态管理：
```
isStartupLoading  → 启动加载中 → CircularProgressIndicator
isServerConfigured → 未配置 → ConfigurationPage
                 → 已配置 → 主界面（设备网格 + AI面板 + 状态栏）
```

启动流程：
```
app 启动
  → LaunchedEffect(Unit) → tryAutoLogin()
    → loadCredentials()（解密 DataStore）
    → ServerConfig.setServerAddress()（恢复配置）
    → login() API（重新认证）
    → 成功：isServerConfigured = true，加载设备 + 连接 WebSocket
    → 失败：显示 ConfigurationPage
    → finally: isStartupLoading = false
```

WebSocket 回调：
```kotlin
wsService.setCallback { message ->
    deviceGroups = wsService.updateDeviceGroupState(deviceGroups, message)
    // 实时更新设备状态，触发 UI 重组
}
```

控制操作乐观更新：点击设备卡片的全部 ON/OFF 按钮后，立即翻转本地 `deviceGroupsState` 中对应 control 单元的状态，WebSocket 推送到达后自动覆盖为真实值。

#### `ui/screen/DeviceDetailScreen.kt`
设备详情页 Composable（~1130 行），包含 7 个子组件：

| 组件 | 职责 |
|------|------|
| `DeviceDetailScreen` | 设备详情主页面，顶部状态栏 + 设备单元网格 |
| `UnitCard` | 设备单元卡片，按类型显示不同控制按钮；modeCapable control 单元额外显示"当前模式 + AUTO/MANUAL 切换按钮"（V12） |
| `ControlButton` | 通用控制按钮组件 |
| `ScheduleListDialog` | 定时任务列表弹窗（查看/删除） |
| `ScheduleEditDialog` | 定时任务编辑弹窗（类型/时间/命令选择） |
| `DataEditDialog` | data 类型数值编辑弹窗 |
| `TextEditDialog` | text 类型文本编辑弹窗 |
| 模式切换确认弹窗 | AlertDialog：切手动提示"自动流程将挂起"，确认后下发 MANUAL/AUTO（V12 新增） |

WebSocket 回调生命周期管理：
```kotlin
DisposableEffect(groupName) {
    val savedCallback = wsService.getCallback()  // 保存 MainScreen 的回调
    registerWebSocketCallback()                   // 注册详情页回调
    onDispose {
        savedCallback?.let { wsService.setCallback(it) }  // 恢复 MainScreen 回调
    }
}
```
WebSocket 离线判定（V11 更新）：
- **control 单元 OFFLINE**：直接标记 `deviceGroup.isOffline = true`
- **state 单元 OFFLINE**：仅在**所有** state 单元均 OFFLINE 时标记整组离线
- 判定逻辑在 `registerWebSocketCallback()` 中实时计算，与 `WebSocketService.updateDeviceGroupState()` 保持策略一致
同时同步全局状态：
```kotlin
WebSocketService.deviceGroupsState.value =
    wsService.updateDeviceGroupState(globalGroups, message)
```

#### `util/LoginStorage.kt`
凭证持久化服务，基于 DataStore Preferences：
- `saveCredentials()`：JSON 序列化 → AES-256-GCM 加密 → 写入 `login_credentials_enc`
- `loadCredentials()`：读取 `login_credentials_enc` → 解密 → JSON 反序列化（兼容旧 key `login_credentials` 明文）
- `clearCredentials()`：清除所有存储
- `recordLoginFailure()` / `getLoginFailureRecord()` / `resetFailureRecord()`：登录失败锁定机制

#### `util/CryptoUtil.kt`
加密工具（Kotlin `object`）：
- 使用 Android Keystore 生成/获取 AES-256 密钥（永不离开硬件）
- `encrypt()`：GCM 模式加密 → Base64(IV) + ":" + Base64(密文)
- `decrypt()`：解析 → 解密，非加密格式自动回退明文
- 密钥别名：`ai_iot_encryption_key`

#### `util/ScreenAdaptUtil.kt`
屏幕适配工具：
- `getDeviceGroupColumns()`：根据屏幕宽度返回设备组列数（2 或 3）
- `getDeviceUnitColumns()`：根据屏幕宽度返回设备单元列数（1 或 2）
- `isTablet()`：判断是否为平板设备（≥600dp）

#### `util/HuaweiAsrHelper.kt`
华为 HMS ML Kit ASR 语音识别封装类，用于标准 `SpeechRecognizer` 不可用时的降级替代（如 HarmonyOS 4.x 设备）：
- `startListening(onResult, onError, onStateChange)`：启动实时流式语音识别
- `stopListening(): String`：停止识别并销毁识别器，返回缓存的最新识别结果
- `destroy()`：释放识别器资源而不返回结果
- `parseAsrResult(json)`：解析 ML Kit JSON 响应，提取 `one_best` 字段拼接文本
- 使用 `FEATURE_WORDFLUX`（流式模式）连续获取 `onRecognizingResults` 部分结果，缓存最新文本
- API Key 通过 `MLApplication.getInstance().apiKey` 设置，替代 `agconnect-services.json` 方式
- `AsrState` 枚举：`LISTENING`（开始监听）、`SPEAKING`（检测到语音）

---

## 五、核心数据流

### 5.1 启动 → 主界面

```
Application.onCreate()
  └─ LoginStorage.init(context)          # 绑定 DataStore

MainActivity.onCreate()
  └─ NavHost("main") → MainScreen
       └─ LaunchedEffect(Unit)
            └─ tryAutoLogin()
                 ├─ loadCredentials()     # 解密 DataStore → LoginCredentials?
                 ├─ ServerConfig.setServerAddress()
                 ├─ login()               # POST /api/auth
                 └─ 成功:
                      ├─ loadDeviceGroups()    # GET /api/config → List<DeviceGroup>
                      └─ connectWebSocket()    # ws://... (实时状态推送)
```

### 5.2 WebSocket 状态更新链路

```
服务器推送 stateUpdateMessage
  → WebSocketService.onMessage() 解析 JSON
  → stateUpdateCallback(message)
  → MainScreen: updateDeviceGroupState(deviceGroups, message)
     → 定位 unitId 所属 DeviceGroup
     → 更新对应 DeviceUnit.status
     → 重新计算 isOffline（control 一票否决 + state 全军覆没）
     → 刷新 onlineDevices / totalGroups
  → Compose 状态变更 → 自动重组 UI → 图标颜色实时更新
```

### 5.3 设备控制流程

```
用户点击 ON/OFF 按钮
  → 乐观更新：立即翻转本地 deviceGroupsState
  → API: POST /api/control-slot { slot: unitId, cmd: "ON"/"OFF" }
  → 服务器处理
  → WebSocket 推送真实状态 → 覆盖乐观值（确保最终一致）
```

### 5.4 AI 指令流程

```
文字: 输入框输入 → 点击发送

语音: 长按🎤按钮 → isVoiceRecording=true, 按钮变红
  → RECORD_AUDIO 权限检查
  → 引擎选择:
       ├─ 标准 SpeechRecognizer 可用 → 创建 Intent, startListening
       └─ 不可用 (HarmonyOS 4.x)    → HuaweiAsrHelper.startListening(FEATURE_WORDFLUX)
  → onRecognizingResults 实时更新 latestPartialResult 缓存
  → 松手:
       ├─ releaseVoiceAndSend() → stopListening() 返回 latestPartialResult
       ├─ 填入输入框 (onInputChange)
       └─ 自动发送 (onSend)

   → sendAiCommand(text)
      ├─ 包含时间关键词? → POST /api/ai-schedule
      └─ 否则           → POST /api/ai-advanced
   → 显示结果
   → loadDeviceGroups() 刷新设备状态
```

### 5.5 手动/自动模式切换流程（V12 新增）

```
用户点击 modeCapable 单元的 AUTO/MANUAL 按钮
  → 弹出 AlertDialog 确认
      ├─ 切手动: "确定切换到手动模式？自动控制流程将被挂起，改由手动 ON/OFF 控制。"
      └─ 切自动: "确定切换到自动模式？设备将按自动流程执行。"
  → 确认:
      → 乐观更新本地 modeManual（updateUnitMode）
      → API: POST /api/control-slot { slot: unitId, cmd: "MANUAL"/"AUTO" }
      → 成功: Toast 提示已切换
      → 失败: 回滚本地 modeManual + Toast 错误（与 Web 端 toggleMode 行为一致）
```

配套行为：modeCapable 单元 ON/OFF 控制成功后，本地模式标记为手动（与 Web 端 `toggleUnit` 及固件行为一致）。

---

## 六、关键设计决策

### 6.1 全局状态管理
`deviceGroups` 存储于 `WebSocketService.deviceGroupsState`（Compose `mutableStateOf`），而非 MainScreen 的 `remember`。原因：`remember` 在导航离开 MainScreen 时销毁，返回后状态丢失，导致 WebSocket 期间的状态更新全部丢失。

### 6.2 凭证加密
使用 Android Keystore 硬件级 AES-256-GCM 加密，密钥永不出 Keystore。加密后以 `Base64(IV):Base64(密文)` 格式存入 DataStore。具备旧明文数据自动兼容能力。

### 6.3 启动加载优化
三态渲染：`isStartupLoading`（加载中）→ `isServerConfigured`（已配置/未配置），避免配置页面在自动登录验证期间闪现。

### 6.4 WebSocket 回调生命周期
DeviceDetailScreen 进入时保存 MainScreen 的 WebSocket 回调，注册自己的回调；离开时恢复 MainScreen 回调。确保返回主界面后状态更新链不断。

### 6.5 类型安全
`validateDeviceUnitType()` 确保只有 `control/state/text/data` 四种类型参与业务逻辑，未知类型映射为 `"other"` 防止污染 color 计算。

### 6.6 状态归一化
WebSocket 消息中 `state` 字段可能是 Boolean 或 String，通过 `normalizeStateValue()` 统一转为 `"ON"` / `"OFF"` 字符串，确保 UI 比较逻辑一致。

### 6.7 语音识别多引擎降级
标准 Android `SpeechRecognizer` 在部分 HarmonyOS 4.x 设备（如 Mate 30 Pro）上不可用，因此实现了多引擎降级策略：
- **优先级 1**：Google Intent 方式（`ACTION_RECOGNIZE_SPEECH`），兼容性最好
- **优先级 2**：Android 原生 `SpeechRecognizer`
- **优先级 3**：华为 HMS ML Kit ASR SDK，通过 `HuaweiAsrHelper` 封装

引擎选择在 `launchSpeechRecognition()` 中完成，对上层交互逻辑透明。
### 6.8 离线检测双策略（V11 新增）

设备离线判定对 control 和 state 类型采用不对称策略，避免传感器偶发丢包误判设备组离线。

| 类型 | 策略 | 逻辑 | 设计意图 |
|------|------|------|------|
| `control` | 一票否决 | 任意 1 个 control OFFLINE → 整组灰色 | control 控制实际设备，失联即影响可控性 |
| `state` | 全军覆没 | 所有 state 均 OFFLINE → 整组灰色 | 个别传感器失效不应"冤枉"整个设备组 |
| `data` / `text` | 不参与 | — | 参数/文本类型无心跳消息 |

实现位置：
| 文件 | 函数/位置 |
|------|------|
| `WebSocketService.kt` | `updateDeviceGroupState()` — 全局状态 |
| `DeviceDetailScreen.kt` | `registerWebSocketCallback()` — 详情页实时判定 |
| `MainScreen.kt` | `DeviceCard` — 依赖 `group.isOffline` 字段渲染 |

**旧序号 6.8 → 6.9**：`### 6.8 长按录音/松手发送设计` → `### 6.9 长按录音/松手发送设计`
### 6.9 长按录音/松手发送设计
语音交互采用长按录音、松手发送的模式：
- 按下 🎤 → `isVoiceRecording=true`，按钮变红，启动语音识别
- 录音中 → 使用 `FEATURE_WORDFLUX` 流式模式，`onRecognizingResults` 持续更新 `latestPartialResult`
- 松手 → `releaseVoiceAndSend()` 调用 `stopListening()` 销毁识别器并返回缓存结果，填入输入框后自动调用 `onSend()`
- 关键：`stopListening()` 使用 `destroy()` 销毁识别器，不依赖 `onResults` 回调（`FEATURE_ALLINONE` 模式下 `destroy()` 不会触发 `onResults`）

### 6.10 手动/自动模式切换 modeCapable（V12 新增）

对齐服务端 V12 `modeCapable` 能力：部分 control 单元（如鱼缸灯）支持"手动/自动"双模式，设备自动流程可被挂起改为纯手动控制。

**单元字段**（`DeviceUnit`，配置来源 `GET /api/config`）：

| 字段 | 类型 | 说明 |
|------|------|------|
| `modeCapable` | Boolean | 持久标识，是否支持手动/自动切换；设备状态上报只写 `status`，不覆盖该字段 |
| `modeManual` | Boolean | 运行模式（true=手动，false=自动），界面初始模式 |
| `autoState` / `manualState` | String | 自动/手动模式各自的状态，默认 "OFF" |

**设计要点**：

1. **识别原则**：仅认持久标志 `unit.modeCapable`，不依赖 `ON/AUTO` 等 status 组合字符串（与 Web 端 `parseUnitModeCfg()` 一致）；普通 control 单元（风扇/水泵）不显示切换按钮，保持仅 ON/OFF。
2. **按钮标签表示目标模式**：手动 → 显示 AUTO，自动 → 显示 MANUAL（与 Web 端一致）。
3. **本地模式跟踪**：设备运行中只上报 status，不动态回传 modeManual，因此 App 本地跟踪当前模式（初始值取配置 `modeManual`，切换/ON-OFF 后乐观更新），等效于 Web 端 `unitManualModes` 缓存。
4. **乐观更新 + 失败回滚**：确认弹窗后先翻转本地 `modeManual` 再下发 `MANUAL`/`AUTO`，请求失败回滚（`updateUnitMode()`）。
5. **ON/OFF 后标记手动**：modeCapable 单元 ON/OFF 控制成功后本地标记为手动（固件新行为：手动 ON/OFF 会触发设备切入手动模式）。
6. **字段保留**：全项目 9 处 `DeviceUnit()` 重建点在重建时拷贝 4 个模式字段，防止实时状态刷新丢失模式：

| 文件 | 重建点 |
|------|--------|
| `ApiService.kt` | `transformServerConfigToDeviceGroups()` — config 首载映射 |
| `WebSocketService.kt` | `updateDeviceGroupState()` / `mergeGroupsLiveStates()` — WS 状态更新 |
| `MainScreen.kt` | `mergeDeviceStatus()` / ON_RESUME 状态合并 / `onToggleAll` 乐观更新 |
| `DeviceDetailScreen.kt` | 配置+实时合并 / WS 状态监听器 / `updateUnitMode()` |

7. **指令通道复用**：`MANUAL`/`AUTO` 复用现有 `controlUnit()`（POST `/api/control-slot`），无新增端点；服务端已放行，固件已支持。lowPower 空调的 AUTO/OTA 逻辑不受影响。

---

## 七、依赖清单

| 依赖 | 版本 | 用途 |
|------|------|------|
| kotlin-stdlib | 1.9.x | Kotlin 标准库 |
| core-ktx | 1.12.0 | Android KTX 扩展 |
| activity-compose | 1.8.1 | Compose Activity 集成 |
| compose-bom | 2023.10.01 | Compose 版本管理 |
| material3 | BOM | Material 3 UI 组件 |
| material-icons-extended | BOM | 扩展图标集 |
| navigation-compose | 2.7.5 | 声明式导航 |
| okhttp | 4.12.0 | HTTP + WebSocket 客户端 |
| gson | 2.10.1 | JSON 序列化/反序列化 |
| kotlinx-coroutines-android | 1.7.3 | 协程支持 |
| datastore-preferences | 1.0.0 | 键值对持久化存储 |
| hms-ml-computer-voice-asr | 3.11.0.301 | 华为 ML Kit 语音识别 |
| hms-ml-computer-voice-asr-plugin | 3.11.0.301 | 华为 ML Kit ASR 配套插件 |
| agconnect-core | 1.9.4.300 | 华为 AGC 基础鉴权服务 |

---

## 八、权限声明

| 权限 | 类型 | 用途 |
|------|------|------|
| `INTERNET` | 安装时授予 | HTTP/WebSocket 网络访问 |
| `ACCESS_NETWORK_STATE` | 安装时授予 | 网络状态检测 |
| `RECORD_AUDIO` | 运行时请求 | 语音识别麦克风访问 |
| `ACCESS_WIFI_STATE` | 安装时授予 | 华为 ML Kit ASR 网络类型检测 |

此外在 `AndroidManifest.xml` 中声明 `<queries>` 块以支持 Android 11+ / HarmonyOS 4.x 的包可见性过滤：
- `android.speech.RecognitionService` — 系统语音识别服务发现

---

## 九、华为 AGC 配置

| 项目 | 说明 |
|------|------|
| 插件 | `com.huawei.agconnect`（AGC Plugin 1.9.4.300） |
| 插件位置 | `app/build.gradle.kts`（应用级）+ `build.gradle.kts`（项目级 buildscript classpath） |
| Maven 仓库 | `https://developer.huawei.com/repo/`（项目级） |
| API Key | 通过 Gradle 属性 `huaweiMlApiKey` 或环境变量 `HUAWEI_ML_API_KEY` 注入构建；运行时设置，无需在 manifest 中声明 |
| 初始化 | `AIIoTApplication.onCreate()` 中调用 `AGConnectInstance.initialize(this)` |
| libs.versions.toml | 定义 `agp = "8.2.0"` 别名，解决 AGC 插件 1.9.4.300 对 libs catalog 的依赖 |

`app/agconnect-services.json` 必须从自己的 AppGallery Connect 项目下载并仅保存在本地；该路径已加入 `app/.gitignore`，不要提交它。配置 Huawei ML Kit API key 时，可通过 `-PhuaweiMlApiKey=<key>` 或 `HUAWEI_ML_API_KEY` 环境变量提供。该 key 会被打包进客户端，不能视为机密，应在 AppGallery Connect 中限制到本应用及所需服务。若未提供 key，Huawei ASR 会通过错误回调提示，其他语音识别路径不受影响。此前已暴露的 AGConnect client secret 应在控制台轮换。