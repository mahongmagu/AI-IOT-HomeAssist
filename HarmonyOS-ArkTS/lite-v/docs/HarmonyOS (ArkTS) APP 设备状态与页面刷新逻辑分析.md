# HarmonyOS (ArkTS) APP 设备状态与页面刷新逻辑分析

## 整体架构

```
┌──────────────────────────────────────────────────────────────┐
│                     Index (主页面)                            │
│  indexData.deviceGroups  (@ObservedV2/@Trace 响应式)          │
│  deviceGroupsDataSource  (LazyForEach 数据源)                 │
│                                                               │
│  ┌──────────────────┐          ┌────────────────┐            │
│  │ loadDeviceGroups  │          │ initWebSocket   │           │
│  │ GET /api/config   │          │ ws://...:8090   │           │
│  └──────────────────┘          └────────────────┘            │
│           ↓                          ↓                        │
│  ┌────────────────────────────────────────┐                   │
│  │   handleStateUpdate(message)           │                   │
│  │   → updateDeviceGroupState()           │                   │
│  │   → indexData.deviceGroups = [...]     │                   │
│  └────────────────────────────────────────┘                   │
└──────────────────────────────────────────────────────────────┘
                           ↕ router.pushUrl / router.back
┌──────────────────────────────────────────────────────────────┐
│                  DeviceDetail (控制单元页面)                   │
│  替换 WebSocket 全局 callback (包装原回调 + 自己处理)          │
│  loadDeviceGroupDetails: GET /api/config → 构建 units         │
└──────────────────────────────────────────────────────────────┘
```

---

## 一、启动 APP —— 冷启动流程

[Index.ets 第61-82行](file:///d:/.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\Index.ets#L61-L82)

```
aboutToAppear()
  │
  ├─ gridColumns = ScreenAdaptUtil.getDeviceGroupColumns()
  ├─ 注册断点监听器 (折叠屏适配)
  │
  └─ tryAutoLogin()
       ├─ loginStorage.loadCredentials() → 读取保存的凭据
       ├─ performLogin() → POST /api/auth
       │    ├─ 成功 → connectToServer()
       │    │    ├─ loadDeviceGroups()  ← GET /api/config
       │    │    │    → 填充 indexData.deviceGroups (配置初始值)
       │    │    │    → 更新 deviceGroupsDataSource
       │    │    │
       │    │    └─ initWebSocket()
       │    │         ├─ setCallback → handleStateUpdate()
       │    │         ├─ setConnectionCallback
       │    │         └─ wsService.connect() → ws://:8090/
       │    │              └─ 服务端 sendInitialDeviceStates
       │    │                   → handleStateUpdate → 覆盖初始值
       │    │
       │    └─ 失败 → 显示登录页面
       │
       └─ 无凭据 → 显示登录页面
```

| 阶段                       | 数据来源                                       | state类型单元status                        |
| -------------------------- | ---------------------------------------------- | ------------------------------------------ |
| `loadDeviceGroups()`       | `GET /api/config` → `devices.json` 初始值      | 配置中的初始值 (如 `25.0`℃)                |
| `initWebSocket()` 连接成功 | 服务端 `sendInitialDeviceStates`               | ⚠️ `devices.json` 初始值（非 cachedStates） |
| 设备上报 MQTT 消息         | WebSocket `state-update` → `handleStateUpdate` | 真实设备值                                 |

### ⚠️ 关键问题：无 `/api/status` 合并

与 Android 不同，HarmonyOS **没有调用 `GET /api/status`** 来获取服务端 `cachedStates`。这意味着：

- 如果 state 类型设备的 Interval 很长（如 30分钟），启动后要等 WebSocket 推送首个真实值才能看到变化
- `sendInitialDeviceStates` 发送的是 `devices.json` 中的配置初始值
- 但 WebSocket **连接成功前**已经通过 `loadDeviceGroups()` 显示了配置初始值，所以 WebSocket 推送的也是同样的值——但 Android 有 `mergeDeviceStatus()` 可以提前从 `/api/status` 拿到缓存的真实值覆盖

---

## 二、前台 ↔ 后台切换

### 后台 → 前台

[Index.ets 第84-88行](file:///d:/.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\Index.ets#L84-L88)

```typescript
onShow() {
    if (ServerConfig.isConfigured() && !this.indexData.showConfigPage) {
        this.loadDeviceGroups();  // ← GET /api/config
    }
}
```

- `onShow()` 触发 `loadDeviceGroups()` → 重新从 `GET /api/config` 拉取设备列表
- **但是**：`/api/config` 返回的是 `devices.json` 的配置初始值，**不是实时状态缓存**！
- 因此切回前台后，state 类型单元可能短暂显示初始值，直到 WebSocket 推送最新消息

### 前台 → 后台

[Index.ets 第91-97行](file:///d:/.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\Index.ets#L91-L97)

```typescript
aboutToDisappear() {
    ScreenAdaptUtil.getInstance().removeBreakpointListener(this.breakpointListener);
    WebSocketService.getInstance().disconnect();  // ← 断开 WebSocket！
}
```

⚠️ **致命问题**：`aboutToDisappear()` 会**断开 WebSocket**！HarmonyOS 的 `aboutToDisappear()` 在页面销毁或进入后台时都可能触发，这意味着一旦切到后台回来：

- WebSocket 已断开
- `onShow()` → `loadDeviceGroups()` 只拿配置初始值
- **需要等 WebSocket 重连 + `sendInitialDeviceStates` 才能恢复状态**
- 在重连完成前，页面显示的都是配置初始值

> **对比 Android**：Android 使用 `DisposableEffect` + `ON_RESUME` 只监听生命周期，不断开 WebSocket。返回前台时调用 `/api/status` 获取缓存状态。

---

## 三、主页面 → 控制单元页面

[DeviceDetail.ets](file:///d:/.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\DeviceDetail.ets) 进入流程：

```
aboutToAppear()
  │
  ├─ router.getParams() → groupName
  ├─ loadDeviceGroupDetails()
  │    └─ GET /api/config → 查 [DeviceGroup[]]
  │         ├─ 找到匹配 group → 取 config 初始值
  │         │    deviceUnits = foundGroup.units.map(...)  ← 纯配置值
  │         │
  │         └─ 未找到 → 使用硬编码默认值
  │
  └─ registerWebSocketCallback()
       └─ 包装原 callback + 新增本地回调
```

### `registerWebSocketCallback()` 机制

[DeviceDetail.ets 第122-140行](file:///d:/.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\DeviceDetail.ets#L122-L140)

```typescript
private registerWebSocketCallback(): void {
    this.originalCallback = wsService.getCallback();  // 保存 Index 的回调
    wsService.setCallback((message: StateUpdateMessage) => {
        this.handleWebSocketMessage(message);  // Detail 自己的处理
        if (this.originalCallback) {
            this.originalCallback(message);    // 也调 Index 的
        }
    });
}
```

这是一个**链式回调设计**，确保 Detail 和 Index 页面都能收到 WebSocket 消息。

### `handleWebSocketMessage()` 状态更新

[DeviceDetail.ets 第149-164行](file:///d:\.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\DeviceDetail.ets#L149-L164)

```typescript
private handleWebSocketMessage(message: StateUpdateMessage): void {
    const isCurrentGroup = this.deviceUnits.some(unit => unit.id === message.device.unit);
    if (isCurrentGroup) {
        targetUnit.status = message.state;  // 就地更新
        this.deviceUnitsDataSource.updateData(this.deviceUnits);
        this.deviceGroup.isOffline = message.device.online === false || message.state === 'OFFLINE';
    }
}
```

| 单元类型    | 进入时初始值来源                     | 实时更新                      |
| ----------- | ------------------------------------ | ----------------------------- |
| **control** | `GET /api/config` 配置值             | `handleWebSocketMessage` 更新 |
| **state**   | `GET /api/config` 配置值（⚠️ 非实时） | `handleWebSocketMessage` 更新 |
| **text**    | `GET /api/config` 配置值             | `handleWebSocketMessage` 更新 |
| **data**    | `GET /api/config` 配置值             | `handleWebSocketMessage` 更新 |

### ⚠️ 关键缺陷：不合并全局 WebSocket 状态

Android 的 `loadDeviceGroupDetails()` 会从 `WebSocketService.deviceGroupsState`（全局 StateFlow）合并实时状态值。**HarmonyOS 不做此合并**——它只从 `GET /api/config` 取配置初始值。

对比：
```kotlin
// Android (DeviceDetailScreen.kt)
val globalGroup = WebSocketService.deviceGroupsState.value.find { ... }
val mergedUnits = found.units.map { configUnit ->
    globalGroup.units.find { it.id == configUnit.id }?.let { live ->
        configUnit.copy(status = live.status)  // ← 用全局实时值覆盖
    } ?: configUnit
}
```

```typescript
// HarmonyOS (DeviceDetail.ets) — 没有此逻辑！
this.deviceUnits = (fg.units || []).map(unit => {
    // 只从 config 取，不合并全局状态
    newUnit.status = unit.status;  // ← 配置初始值
});
```

---

## 四、控制单元页面 → 退回主页面

退回时 `aboutToDisappear()` 被调用：

```typescript
private restoreWebSocketCallback(): void {
    if (this.originalCallback) {
        wsService.setCallback(this.originalCallback);  // 恢复 Index 的回调
    }
}
```

**退回到 Index 后发生了什么**：

| 机制                   | 说明                                                         |
| ---------------------- | ------------------------------------------------------------ |
| **`onShow()`**         | 触发 `loadDeviceGroups()` → `GET /api/config` → 用配置初始值覆盖 ⚠️ |
| **WebSocket callback** | Detail 卸载时恢复了 Index 的回调，WebSocket 连接仍在         |
| **全局状态丢失**       | `indexData.deviceGroups` 被 `loadDeviceGroups()` 覆盖为配置初始值 |

⚠️ **结果**：返回主页面后，设备状态会短暂显示配置初始值，然后等下一个 WebSocket 消息更新。对于长 Interval 的 state 类型设备，这段时间可能很长。

> **对比 Android**：Android 退回触发 `ON_RESUME` → `GET /api/status` → 合并 cachedStates，主页面立即显示真实状态。

---

## 五、控制单元操作流程

### control 类型：开关按钮

[DeviceDetail.ets `controlUnit()` 第1128-1154行](file:///d:\.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\DeviceDetail.ets#L1128-L1154)

```typescript
private controlUnit(unit: DeviceUnit, command: string) {
    // 1. 乐观更新：直接本地修改状态
    targetUnit.status = command;
    this.deviceUnitsDataSource.updateData(this.deviceUnits);
    
    // 2. POST /api/control-slot
    ApiService.getInstance().controlUnit(this.groupName, unit.id, command)
        .then(() => { /* 成功 */ })
        .catch(() => { 
            // 失败 → 回滚状态
            targetUnit.status = unit.status;
        });
    // 3. 没有调用 loadDeviceGroupDetails() ✅ （已经注释掉）
}
```

### state/text/data 类型：查询 + 编辑

| 按钮     | 操作                                                  | 数据来源                           |
| -------- | ----------------------------------------------------- | ---------------------------------- |
| **查询** | `queryUnitStatus()` → `GET /api/config` 查当前值      | ⚠️ 从 config 查，不是 `/api/status` |
| **编辑** | 弹出 `EditDialog` → 输入值 → `POST /api/control-slot` | 用户输入                           |

**`queryUnitStatus()`** ([第1175-1220行](file:///d:\.openclaw\workspace\HarmonyOS-ArkTS\lite-v\entry\src\main\ets\pages\DeviceDetail.ets#L1175-L1220))：

```typescript
private async queryUnitStatus(unit: DeviceUnit) {
    const response = await ApiService.getInstance().getDevices();  // ← GET /api/config
    // 从 config 中查找当前 unit 的 status...
}
```

**不是从 `/api/status` 查询！** 所以点"查询"拿到的也是配置初始值。

---

## 六、state 类型 + 长 Interval —— 快速更新能力

| 机制                                  | 是否存在       | 说明                                       |
| ------------------------------------- | -------------- | ------------------------------------------ |
| `/api/status` cachedStates 合并       | ❌              | HarmonyOS 未实现                           |
| WebSocket `sendInitialDeviceStates`   | ✅              | 但发送的是配置初始值                       |
| 设备主动上报 MQTT → WebSocket 推送    | ✅              | 需要等设备上报周期                         |
| `queryUnitStatus()` → `/api/status`   | ❌              | 调用的是 `/api/config`，不是 `/api/status` |
| 手动控制后 `loadDeviceGroupDetails()` | ❌（已注释掉）✅ | 不做冗余请求，由 WebSocket 自然更新        |

---

## 七、与 Android 当前版本的差异对比

| 特性                               | Android                       | HarmonyOS                     | 差距 |
| ---------------------------------- | ----------------------------- | ----------------------------- | ---- |
| 启动时 `/api/status` 合并          | ✅ `mergeDeviceStatus()`       | ❌ 无                          | 🔴    |
| 后台→前台状态刷新                  | ✅ `ON_RESUME` + `/api/status` | ⚠️ `onShow()` + `/api/config`  | 🔴    |
| 后台时 WebSocket                   | ✅ 保持连接                    | ❌ `aboutToDisappear()` 断开   | 🔴    |
| 前后台不从 config 覆盖             | ✅ 用 cachedStates             | ❌ 用 config 初始值            | 🔴    |
| 30秒配置轮询                       | ✅                             | ❌                             | 🟡    |
| 服务端 `online` 字段               | ✅                             | ⚠️ 部分使用（stateAllOffline） | 🟡    |
| control后无冗余重载                | ✅                             | ✅                             | 🟢    |
| Detail 全局状态合并                | ✅ 从 globalStateFlow          | ❌ 纯 config                   | 🔴    |
| `queryUnitStatus` 用 `/api/status` | N/A（用 WebSocket callback）  | ❌ 用 `/api/config`            | 🔴    |
| WebSocket 自动重连                 | ✅                             | ✅                             | 🟢    |
| 心跳保活                           | ✅ 30s                         | ✅ 30s                         | 🟢    |

---

## 八、核心问题汇总

### 🔴 致命问题

1. **`aboutToDisappear()` 断开 WebSocket**：切后台回来 WebSocket 已断，重连前所有状态都是初始值
2. **`onShow()` 用 `/api/config` 覆盖**：返回前台时 `loadDeviceGroups()` 会把 WebSocket 实时更新的值覆盖回配置初始值
3. **`Detail` 不合并全局状态**：进入 Detail 页面时只用 config 初始值，不取全局 StateFlow 的实时值

### 🟡 次要问题

4. **无 `/api/status` 支持**：整个 HarmonyOS 端没有调用 `/api/status` 获取 cachedStates 的能力
5. **`queryUnitStatus()` 调用 `/api/config`** 而非 `/api/status`，查询结果不是实时值
6. **无 30秒配置轮询**：新增设备组/单元不可见直到手动刷新
7. **无 `StatusApiResponseBody` / `DeviceStatusResult`** 数据结构



# H5 / Android / HarmonyOS 三端设备状态刷新逻辑全面对比

## 核心数据流架构对比

```
H5 (浏览器):
  allDevices{} ← webSocket msg → allDevices{} ← 直接读 → renderDeviceGrid/renderDeviceDetail
                   ↓                                    (纯函数渲染)
              GET /api/status → Object.assign(allDevices, states) ← 启动时一次

Android:
  WebSocketService.deviceGroupsState (StateFlow)
         ↓                                        ↓
  MainScreen 委托读取                      DeviceDetailScreen 合并读取
         ↓                                        ↓
  mergeDeviceStatus()                      stateListener 就地更新
  GET /api/status                          (无额外 HTTP)

HarmonyOS:
  WebSocketService → callback → handleStateUpdate()
         ↓
  indexData.deviceGroups (@ObservedV2)
         ↓                              ↓
  LazyForEach 渲染                     DeviceDetail 纯 config 读取
  ⚠️ 无 /api/status                    ⚠️ 不合并全局状态
```

---

## 一、冷启动流程对比

```
H5:
  DOMContentLoaded
   ├─ GET /api/config            → allDeviceConfigs
   ├─ GET /api/status            → Object.assign(allDevices, states) ← 🔑 注入缓存值
   ├─ renderDeviceGrid()         → 显示已含缓存值 ✅
   └─ connectWebSocket()         → 实时覆盖

Android:
  tryAutoLogin()
   ├─ login()
   ├─ loadDeviceGroups()         → WebSocketService.deviceGroupsState = config值
   ├─ mergeDeviceStatus()        → GET /api/status → 用cachedStates覆盖 ✅
   └─ connectWebSocket()         → sendInitialDeviceStates → state-update覆盖

HarmonyOS:
  aboutToAppear() → tryAutoLogin()
   ├─ performLogin()
   ├─ loadDeviceGroups()         → indexData.deviceGroups = config值
   └─ initWebSocket()            → sendInitialDeviceStates → handleStateUpdate覆盖
   ⚠️ 无 GET /api/status         → state类型显示config初始值直到WebSocket推送 🔴
```

| 启动时状态   | H5             | Android        | HarmonyOS                      |
| ------------ | -------------- | -------------- | ------------------------------ |
| control 类型 | cachedStates ✅ | cachedStates ✅ | config 初始值 → WebSocket 覆盖 |
| state 类型   | cachedStates ✅ | cachedStates ✅ | config 初始值 → 等设备上报 🔴   |
| text 类型    | cachedStates ✅ | cachedStates ✅ | config 初始值                  |
| data 类型    | cachedStates ✅ | cachedStates ✅ | config 初始值                  |

---

## 二、前后台切换对比

```
H5:
  切后台：浏览器可能暂停 JS，但 WebSocket 连接存活（TCP 层保持）
  回到前台：
    - DOMContentLoaded 不重新触发
    - WebSocket 若断线 → ws.onclose → 3秒自动重连
    - 重连后 → sendInitialDeviceStates → allDevices 被覆盖
    - 渲染由 WebSocket 消息触发（renderDeviceGrid 或 renderDeviceDetail 800ms防抖）
  ⚠️ 无 pageshow/visibilitychange 处理

Android:
  切后台：WebSocket 保持连接 ✅
  回到前台 → ON_RESUME
    ├─ GET /api/status → mergeDeviceStatus() ✅
    └─ connectWebSocket() → 若已连则跳过
  ✅ 状态快速恢复

HarmonyOS:
  切后台 → aboutToDisappear() → WebSocketService.disconnect() 🔴
  回到前台 → onShow()
    ├─ loadDeviceGroups() → GET /api/config → config初始值覆盖 🔴
    └─ ⚠️ WebSocket 已断 → 需重新连接流程
  🔴 回到前台时状态回退到config初始值
```

| 前后台切换     | H5                 | Android            | HarmonyOS              |
| -------------- | ------------------ | ------------------ | ---------------------- |
| 后台 WebSocket | TCP 保持           | 保持连接 ✅         | 断开 ❌                 |
| 前台状态恢复   | WebSocket 重连推送 | `/api/status` 缓存 | `/api/config` 初始值 ❌ |
| 恢复速度       | 取决于重连速度     | 即时 ✅             | 等重连+首次推送 ❌      |

---

## 三、主页面 → 控制单元详情页对比

```
H5:
  openDeviceDetail(groupName)
   ├─ currentDeviceGroup = groupName
   ├─ 显示 detail-page
   └─ loadDeviceDetail(groupName)
        ├─ GET /api/schedule/list
        └─ renderDeviceDetail(groupName, schedules)
             └─ 从 allDevices[key] 直接读取状态 ← 🔑 全局缓存
  WebSocket 消息到达:
   └─ 800ms 防抖 → loadDeviceDetail(currentDeviceGroup) 重新渲染

Android:
  DeviceDetailScreen 挂载
   ├─ registerStateListener()
   └─ DisposableEffect(groupName)
        ├─ loadDeviceGroupDetails()
        │    └─ GET /api/config → 合并 WebSocketService.deviceGroupsState ✅
        └─ 获取定时任务
  WebSocket 消息到达:
   └─ stateListener → 就地更新 deviceUnits

HarmonyOS:
  DeviceDetail.ets aboutToAppear()
   ├─ loadDeviceGroupDetails()
   │    └─ GET /api/config → 纯 config 值（不合并全局状态）⚠️
   ├─ registerWebSocketCallback() → 替换全局回调
   └─ 获取定时任务
  WebSocket 消息到达:
   └─ handleWebSocketMessage → 就地更新 deviceUnits
```

| 进入详情页     | H5                | Android                   | HarmonyOS      |
| -------------- | ----------------- | ------------------------- | -------------- |
| 初始数据来源   | 全局 allDevices ✅ | config + StateFlow 合并 ✅ | 纯 config ❌    |
| 渲染时机       | 直接渲染          | StateFlow 驱动重组        | 配置数据后渲染 |
| WebSocket 更新 | 800ms 防抖重渲染  | 就地更新                  | 就地更新       |
| 定时任务加载   | 有                | 有                        | 无             |

---

## 四、详情页 → 返回主页面对比

```
H5:
  showOverviewPage()
   ├─ currentView = 'overview'
   └─ renderDeviceGrid()
        └─ 从 allDevices 直接读取 ← 🔑 全局缓存一直在更新
  ✅ 返回即显示最新状态

Android:
  退回 → ON_RESUME
   ├─ GET /api/status → mergeDeviceStatus()
   └─ connectWebSocket()
  StateFlow 已在后台持续更新
  ✅ 返回即显示最新状态

HarmonyOS:
  退回 → onShow()
   ├─ loadDeviceGroups() → GET /api/config → config初始值覆盖 ⚠️
   └─ indexData.deviceGroups 被覆盖为初始值
  ⚠️ 短暂显示初始值，等WebSocket下一个消息
```

---

## 五、state 类型 + 长 Interval 快速更新对比

```
H5 queryState(unitId, groupName):
   ├─ 先显示 cachedValue（来自 allDevices 缓存）
   ├─ ws.addEventListener('message', handler) — 监听 WebSocket
   ├─ 5秒超时定时器
   ├─ POST /api/control-slot { slot: unitId, cmd: 'QUERY' }
   ├─ WebSocket 收到响应 → alert("查询结果: xxx") ✅
   └─ 5秒超时 → alert("未响应，缓存值: xxx") ⚠️
   ✅ 有超时反馈，有缓存值兜底

Android (无显式 queryState，通过 stateListener):
   ├─ 如点击"查询状态"按钮 → POST /api/control-slot
   └─ stateListener 等待 WebSocket 回推
   ⚠️ 无超时，无明确反馈

HarmonyOS queryUnitStatus():
   ├─ GET /api/config → 从配置中查当前值 ❌
   └─ 不是从 /api/status 查询！查到的不是实时值！
   🔴 完全错误的实现
```

---

## 六、功能矩阵总览

| 特性                                            |             H5              |       Android       |          HarmonyOS          |
| ----------------------------------------------- | :-------------------------: | :-----------------: | :-------------------------: |
| **启动时调用 `/api/status` 缓存合并**           |              ✅              |          ✅          |              ❌              |
| **WebSocket 实时更新**                          |              ✅              |          ✅          |              ✅              |
| **WebSocket 自动重连**                          |           ✅ (3s)            |          ✅          |              ✅              |
| **心跳保活**                                    |           ✅ (30s)           |       ✅ (30s)       |           ✅ (30s)           |
| **`sendInitialDeviceStates` 使用 cachedStates** | ✅ 但合并时机在WebSocket之前 |          ✅          | ❌ (但无/api/status，无意义) |
| **后台不中断 WebSocket**                        |        ⚠️ 浏览器决定         |          ✅          |   ❌ aboutToDisappear断开    |
| **ON_RESUME / 前台恢复**                        |        ❌ 无专用处理         |   ✅ `/api/status`   |  ⚠️ `onShow()→/api/config`   |
| **30秒配置轮询**                                |              ✅              |          ✅          |              ❌              |
| **离线判定: 服务端 `online` 字段**              |              ✅              |          ✅          |              ✅              |
| **Detail 页全局状态合并**                       |    ✅ (直接读 allDevices)    | ✅ (merge StateFlow) |        ❌ (纯config)         |
| **control 后去冗余重载**                        |    ✅ (WebSocket自然更新)    |          ✅          |         ✅ (已注释)          |
| **QUERY 超时反馈**                              |        ✅ (5s alert)         |          ❌          |              ❌              |
| **QUERY 缓存值兜底**                            |              ✅              |          ❌          |              ❌              |

---

## 七、HarmonyOS 相对于 H5/Android 的核心差距

```
🔴 致命级 (三端对比中最突出问题):

1. 无 /api/status 调用
   影响: 冷启动 / 切回前台 / 进入详情页时，state类型显示配置初始值
   对比: H5在DOMContentLoaded中调用; Android在tryAutoLogin中调用

2. aboutToDisappear() 断开 WebSocket
   影响: 切后台后重连前，所有状态丢失
   对比: H5/Android 后台不主动断 WebSocket

3. onShow() 用 /api/config 覆盖
   影响: 切回前台时 loadDeviceGroups() 用配置初始值覆盖WebSocket已更新的实时值
   对比: H5不调用allAdevices=config; Android用/api/status的cachedStates

4. Detail页不合并全局状态
   影响: 进入详情页瞬间显示config初始值
   对比: H5从allDevices直接读; Android从StateFlow合并

5. queryUnitStatus 调用 /api/config 而非 /api/status
   影响: 查询结果不是实时值
   对比: H5监听WebSocket+5s超时; Android由stateListener更新

🟡 次要级:

6. 无30秒配置轮询: 新增设备不可见
7. 无 pageshow/ON_RESUME 等效处理: 完全依赖 aboutToAppear/onShow
```


## QUERY 超时反馈 + 缓存值兜底：有 vs 无的实际差异

---

### 场景设定

假设设备有一个 state 类型控制单元"温度计"，Interval = 30分钟。当前真实温度 28.5℃，你点击"查询状态"按钮来主动查询。

---

### H5（有超时反馈 + 有缓存值兜底）

```
用户点击"查询状态"
 │
 ├─ 1. 立即检查 allDevices 缓存: 28.5℃（因为启动时 /api/status 已注入）
 │
 ├─ 2. 注册 WebSocket 监听器（监听这个 unitId 的 state-update）
 │
 ├─ 3. 设置 5秒超时定时器
 │
 ├─ 4. POST /api/control-slot { slot:"温度计id", cmd:"QUERY" }
 │      └─ 服务端 → MQTT → 设备
 │
 ├─ 情况A: 设备在5秒内响应
 │      └─ WebSocket 收到 state-update { device.unit: "温度计id", state: "28.5" }
 │           ├─ 清除超时定时器
 │           ├─ 移除监听器
 │           └─ alert("设备 温度计id 查询结果：28.5") ✅
 │
 └─ 情况B: 设备5秒内未响应（离线 / 信号差 / Interval太长）
        └─ 超时触发
             ├─ 移除监听器
             └─ alert("设备 温度计id 未响应查询，当前缓存值：28.5") ⚠️
```

**用户体验**：

| 情况             | 用户看到什么                 | 等了多久 |
| ---------------- | ---------------------------- | -------- |
| 设备在线、响应快 | ✅ "查询结果：28.5"           | <1秒     |
| 设备在线但慢     | ✅ "查询结果：28.5"           | 2~5秒    |
| 设备离线         | ⚠️ "未响应查询，缓存值：28.5" | 正好5秒  |
| 首次启动无缓存   | ⚠️ "未响应查询，暂无数据"     | 正好5秒  |

**关键**：用户总是有反馈，最长只等 5 秒。有缓存时即使设备无响应也能看到上一次的值。

---

### Android（无超时反馈 + 无缓存值兜底）

```
用户点击控制单元的某种交互（或通过 stateListener）
 │
 ├─ 1. POST /api/control-slot（如果有点击查询动作）
 │
 ├─ 2. stateListener 注册到 WebSocketService，等待 state-update
 │
 ├─ 3. ⚠️ 无超时机制，无缓存值读取
 │
 ├─ 情况A: 设备响应了
 │      └─ stateListener 收到消息 → updateDeviceGroupState → StateFlow 更新
 │           └─ Compose 重组 → 新的 status 显示在页面上 ✅
 │
 └─ 情况B: 设备未响应
        └─ ⚠️ 无任何反馈：页面不变化，无提示
             └─ 用户不知道是"正在查询中"还是"查询失败"还是"根本没点成功"
```

**用户体验**：

| 情况           | 用户看到什么                 | 等了多久 |
| -------------- | ---------------------------- | -------- |
| 设备响应       | ✅ 页面数值自动刷新           | 不定     |
| 设备不响应     | ⚠️ **没有任何反馈，页面不动** | 无限等待 |
| 离开页面再回来 | 依赖 ON_RESUME 刷新          | 不定     |

---

### HarmonyOS（无超时反馈 + queryUnitStatus 调用 /api/config）

```
用户点击"查询状态"
 │
 ├─ 1. GET /api/config ← ⚠️ 从配置文件查，不是实时值！
 │      └─ 返回值始终是 devices.json 里的初始值（如 25.0℃）
 │
 ├─ 2. 更新显示
 │
 └─ 🔴 结果：
        显示的是配置初始值 25.0℃，不是真实温度 28.5℃
        用户还以为查到了，实际看到的是假数据
```

**用户体验**：

| 情况       | 用户看到什么 | 实际数据       |
| ---------- | ------------ | -------------- |
| 点击"查询" | "25.0℃"      | 真实是 28.5℃   |
| 设备离线   | "25.0℃"      | 设备根本没通电 |
| 设备在线   | "25.0℃"      | 都一样         |

🔴 **这是最差的情况**——给用户的是**完全错误的数据**，而且用户没有任何线索知道这是错的。

---

### 总结：用户视角的差异

```
❌ 无超时 + 无缓存兜底（Android/HarmonyOS当前状态）:
   点击"查询状态"
   │
   └─ ··· 沉默 ··· （用户不知道发生了什么）
        │
        ├─ 可能正在查？  ← 用户猜测
        ├─ 网络断了？    ← 用户猜测
        ├─ 设备离线了？  ← 用户猜测
        ├─ 没点上？      ← 用户猜测，可能再点5次
        └─ 已经出结果了但我没注意到？ ← 用户困惑

✅ 有超时 + 有缓存兜底（H5）:
   点击"查询状态"
   │
   ├─ 5秒内有结果 → alert 显示最新值
   └─ 5秒超时 → alert 显示缓存值或"暂无数据"
   
   用户永远在5秒内获得明确答案，无论设备是否在线。
```

**本质上**：有超时反馈 = 给用户一个**确定性**。没有 = 用户处于**不确定的焦虑**中。而 HarmonyOS 更差——给用户确定性但是**错的数据**。