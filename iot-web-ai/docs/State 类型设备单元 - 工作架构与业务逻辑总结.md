## State 类型设备单元 - 工作架构与业务逻辑总结

---

### 一、工作架构

#### 系统架构图

```
┌─────────────────────────────────────────────────────────────────────────┐
│                        IoT 智能控制系统                                  │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│  ┌──────────┐      ┌──────────┐      ┌──────────────────────────────┐   │
│  │ 传感器设备 │ ──→ │  EMQX    │ ──→ │      server-status-ws.js     │   │
│  │ (模拟)    │      │ MQTT服务 │      │  • 订阅状态主题               │   │
│  │          │      │ 1883/8083│      │  • 解析MQTT消息              │   │
│  └──────────┘      └──────────┘      │  • 保留值类型                 │   │
│                                       │  • WebSocket广播             │   │
│                                       └────────────┬───────────────┘   │
│                                                    │                   │
│                                       ┌────────────▼───────────────┐   │
│                                       │     H5 前端 (index.html)   │   │
│                                       │  • allDevices 状态缓存      │   │
│                                       │  • WebSocket 实时更新       │   │
│                                       │  • 手动查询状态             │   │
│                                       └────────────┬───────────────┘   │
│                                                    │                   │
│                                       ┌────────────▼───────────────┐   │
│                                       │   server-control-tcp.js    │   │
│                                       │  • /api/control-slot       │   │
│                                       │  • 转发QUERY指令到MQTT     │   │
│                                       └───────────────────────────┘   │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

#### 核心组件职责

| 组件            | 文件                                                         | 职责                                                      |
| --------------- | ------------------------------------------------------------ | --------------------------------------------------------- |
| **状态服务**    | [server-status-ws.js](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js) | 订阅 MQTT 状态主题、解析消息、通过 WebSocket 推送实时状态 |
| **控制服务**    | [server-control-tcp.js](file:///d:/openclaw/workspace/iot-web-ai/v/server-control-tcp.js) | 提供 HTTP API、转发 QUERY 指令到设备；**同时订阅 `iot/device/+/state` 并把已注册单元的真实 state 值（含 retained 回放）写入 `cachedStates`** |
| **前端**        | [index.html](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html) | 显示设备状态、处理用户交互、缓存实时数据                  |
| **MQTT Broker** | EMQX                                                         | 消息中转、主题路由                                        |

---

### 二、实现业务逻辑和流程

#### 1. 实时状态获取流程（自动）

```
传感器上报 → MQTT主题发布 → server-status-ws.js订阅 → WebSocket推送 → 前端更新
```

**详细步骤**：

1. **设备端**：传感器通过 MQTT 发布消息到主题 `iot/device/{unitId}/state`
2. **server-status-ws.js**（[第293行](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js#L293)）：订阅 `iot/device/+/state` 主题
3. **消息解析**（[第361-367行](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js#L361-L367)）：
   ```javascript
   let stateValue;
   try {
     stateValue = JSON.parse(message.toString());  // 尝试解析为原始类型
   } catch {
     stateValue = message.toString();              // 解析失败则保留字符串
   }
   ```
4. **广播推送**（[第369-386行](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js#L369-L386)）：构造 `state-update` 消息，通过 WebSocket 发送给所有客户端
5. **前端接收**（[第969-1002行](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html#L969-L1002)）：更新 `allDevices` 对象，触发页面渲染

#### 2. 手动查询状态流程

```
用户点击 → 前端发起请求 → 后端转发指令 → 设备响应 → 前端显示
```

**详细步骤**：

1. **用户点击**（[第1973行](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html#L1973)）：点击"查询状态"按钮，调用 `queryState(unitId, groupName)`
2. **前端监听**（[第1993-2009行](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html#L1993-L2009)）：注册一次性 WebSocket 消息监听器，等待设备响应（5秒超时）
3. **发送请求**（[第2027-2031行](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html#L2027-L2031)）：调用 `/api/control-slot` 接口，发送 `{ slot: unitId, cmd: 'QUERY' }`
4. **后端处理**（[第715-737行](file:///d:/openclaw/workspace/iot-web-ai/v11/server-control-tcp.js#L715-L737)）：
   - 验证 QUERY 命令（[第350-353行](file:///d:/openclaw/workspace/iot-web-ai/v11/server-control-tcp.js#L350-L353)）：`['ON', 'OFF', 'QUERY'].includes(upperCmd)`
   - 通过 MQTT 发送 QUERY 指令到 `iot/device/{unitId}/control`
5. **设备响应**：设备收到 QUERY 后，发布状态到 `iot/device/{unitId}/state`
6. **前端显示**（[第1996-2004行](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html#L1996-L2004)）：收到 WebSocket 消息后显示实时值；超时则显示缓存值

> **服务端状态缓存同步（本次补强）**：`server-control-tcp.js` 的 MQTT 回调同步订阅 `iot/device/+/state`，对**已注册单元**的 state 消息无论是否 retained 都会写入 `cachedStates[unitId]`（`unitIsRegistered` 过滤未知主题，见 [L516-L539](file:///d:/openclaw/workspace/iot-web-ai/v/server-control-tcp.js#L516-L539)）。因此当设备上报/应答后，`/api/control-slot` 返回的缓存值和 `/api/status` 的 `states` 即为设备真实状态（水位 `HIGH/LOW`、温度数值、`ON/OFF`），而非 devices.json 初始占位。retained 回放不刷新活跃时间，离线判定语义不变。

#### 3. 值类型处理

| 值类型 | MQTT 消息格式          | 解析结果  | 前端显示          |
| ------ | ---------------------- | --------- | ----------------- |
| 数字   | `25.5`                 | `number`  | `25.5`            |
| 整数   | `80`                   | `number`  | `80`              |
| 字符串 | `"ON"`                 | `string`  | `ON`              |
| 布尔值 | `true`                 | `boolean` | `true`            |
| JSON   | `{"temp":25,"hum":60}` | `object`  | `[object Object]` |

---

### 三、测试方法和步骤

#### 1. 环境准备

| 项目         | 值                  |
| ------------ | ------------------- |
| EMQX 服务器  | `<your-IP>:1883` |
| 状态服务端口 | `8090` (WebSocket)  |
| 控制服务端口 | `3002` (HTTP)       |
| MQTT 用户名  | `<your-user-ID>`                |
| MQTT 密码    | `<your-Password>`        |

#### 2. 测试步骤

**步骤1：确认设备配置**

确保 `devices.json` 中包含 state 类型设备：

```json
{
  "kewo-ys01": {
    "id": "kewo-ys01",
    "displayName": "演示设备01",
    "location": "客卧",
    "units": [
      {
        "id": "kewo-ys01-98876314_cgq01-4586",
        "name": "传感器01",
        "type": "state",
        "status": "OFF"
      }
    ]
  }
}
```

**步骤2：启动服务**

```bash
cd ~/home-assistant/iot-web-ai
npm run status    # 启动状态服务
npm run start     # 启动控制服务
```

**步骤3：模拟传感器数据**

使用 MQTTX 或命令行发布测试消息：

```bash
# 测试数字类型（温度）
mosquitto_pub -h <your-IP> -p 1883 -u <your-user-ID> -P <your-Password> \
  -t "iot/device/kewo-ys01-98876314_cgq01-4586/state" -m "25.5"

# 测试字符串类型（开关状态）
mosquitto_pub -h <your-IP> -p 1883 -u <your-user-ID> -P <your-Password> \
  -t "iot/device/kewo-ys01-98876314_cgq01-4586/state" -m "\"ON\""

# 测试整数类型（湿度）
mosquitto_pub -h <your-IP> -p 1883 -u <your-user-ID> -P <your-Password> \
  -t "iot/device/kewo-ys01-98876314_cgq01-4586/state" -m "60"
```

**步骤4：验证服务端日志**

检查 `server-status-ws.js` 日志：
```
[2026/7/14 10:00:00] 收到MQTT状态消息（外网）- 主题: iot/device/kewo-ys01-98876314_cgq01-4586/state, 内容: 25.5
```

**步骤5：验证前端显示**

1. 打开浏览器访问 `http://<your-IP>:8080`
2. 登录系统，进入设备管理页面
3. 观察设备单元状态是否实时更新
4. 点击"查询状态"按钮，验证手动查询功能

#### 3. 测试用例

| 测试场景           | 操作               | 预期结果                            |
| ------------------ | ------------------ | ----------------------------------- |
| 数字值上报         | 发布 `25.5`        | 前端显示 `25.5`，类型为 `number`    |
| 字符串值上报       | 发布 `"ON"`        | 前端显示 `ON`，类型为 `string`      |
| 手动查询（有数据） | 点击"查询状态"     | 显示实时值，5秒内响应               |
| 手动查询（无数据） | 点击"查询状态"     | 5秒超时后显示"未响应查询，暂无数据" |
| 设备离线后查询     | 设备离线后点击查询 | 显示"（离线）"标记，使用缓存值      |

#### 4. 故障排查

| 问题现象   | 排查步骤                                                     |
| ---------- | ------------------------------------------------------------ |
| 前端未更新 | 检查 EMQX 日志 → 检查 server-status-ws.js 日志 → 检查浏览器控制台 WebSocket 消息 |
| 查询无响应 | 检查 server-control-tcp.js 是否收到请求 → 检查 MQTT 连接状态 → 检查设备是否在线 |
| 值类型错误 | 检查 MQTT 消息格式（数字不加引号，字符串需加引号）→ 检查 server-status-ws.js 解析逻辑 |

---

### 四、关键修改点汇总

| 修改文件                                                     | 修改内容                           | 影响                           |
| ------------------------------------------------------------ | ---------------------------------- | ------------------------------ |
| [server-status-ws.js](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js#L361-L367) | 添加 JSON.parse 解析，保留原始类型 | 支持数字、字符串等任意类型     |
| [server-status-ws.js](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js#L277) | 修改初始化状态判断条件             | 避免数值 0 被误判              |
| [server-control-tcp.js](file:///d:/openclaw/workspace/iot-web-ai/v11/server-control-tcp.js#L350-L353) | 扩展命令验证支持 QUERY             | 允许发送查询指令               |
| [server-control-tcp.js](file:///d:/openclaw/workspace/iot-web-ai/v11/server-control-tcp.js#L715-L737) | state 类型设备发送 QUERY 指令      | 触发设备上报状态               |
| [index.html](file:///d:/openclaw/workspace/iot-web-ai/v11/index.html#L1973-L2055) | 实现异步查询流程                   | 发送指令 + 监听响应 + 超时处理 |

---





## 测试方案

### 一、EMQX 主题定义

**主题格式**：`iot/device/{设备单元ID}/state`

对于测试设备：
```
iot/device/kewo-ys01-98876314_cgq01-4586/state
```

**主题通配符**：`server-status-ws.js` 订阅模式为 `iot/device/+/state`（[第293行](file:///d:/openclaw/workspace/iot-web-ai/v11/server-status-ws.js#L293)）

---

### 二、EMQX 服务器配置

| 配置项        | 值             |
| ------------- | -------------- |
| 服务器地址    | `<your-IP>` |
| TCP端口       | `1883`         |
| WebSocket端口 | `8083`         |
| 用户名        | `<your-user-ID>`           |
| 密码          | `<your-Password>`   |
| 主题前缀      | `iot/device`   |

---

### 三、测试步骤

#### 步骤1：确认设备配置存在

确保 `devices.json` 中已包含该设备单元：

```json
{
  "kewo-ys01": {
    "id": "kewo-ys01",
    "displayName": "演示设备01",
    "location": "客卧",
    "units": [
      {
        "id": "kewo-ys01-98876314_cgq01-4586",
        "name": "传感器01",
        "type": "state",
        "status": "OFF"
      }
    ]
  }
}
```

#### 步骤2：使用 MQTTX 或命令行发送测试消息

**方式一：使用 MQTTX 客户端**
1. 新建连接：
   - 名称：`Test-Sensor`
   - 主机：`tcp://<your-IP>:1883`
   - 用户名：`<your-user-ID>`
   - 密码：`<your-Password>`

2. 发布消息：
   - 主题：`iot/device/kewo-ys01-98876314_cgq01-4586/state`
   - 消息内容（数字类型）：`25.5`
   - 消息内容（字符串类型）：`"ON"`

**方式二：使用 mosquitto_pub 命令行**
```bash
# 发送数字值
mosquitto_pub -h <your-IP> -p 1883 -u <your-user-ID> -P <your-Password> \
  -t "iot/device/kewo-ys01-98876314_cgq01-4586/state" -m "25.5"

# 发送字符串值
mosquitto_pub -h <your-IP> -p 1883 -u <your-user-ID> -P <your-Password> \
  -t "iot/device/kewo-ys01-98876314_cgq01-4586/state" -m "\"ON\""

# 发送整数
mosquitto_pub -h <your-IP> -p 1883 -u <your-user-ID> -P <your-Password> \
  -t "iot/device/kewo-ys01-98876314_cgq01-4586/state" -m "80"
```

#### 步骤3：验证服务端日志

检查 `server-status-ws.js` 日志：
```
[2026/7/14 10:00:00] 收到MQTT状态消息（外网）- 主题: iot/device/kewo-ys01-98876314_cgq01-4586/state, 内容: 25.5
```

#### 步骤4：在 H5 前端验证

1. 打开浏览器访问 `http://<your-IP>:8080`
2. 登录系统
3. 进入设备管理页面，找到设备单元 `kewo-ys01-98876314_cgq01-4586`
4. 观察状态值是否实时更新为 `25.5`（数字）或 `ON`（字符串）
5. 点击"查询状态"按钮，验证手动查询功能

---

### 四、数据流转流程

```
传感器/模拟设备 → EMQX (<your-IP>:1883) 
    → server-status-ws.js (订阅 iot/device/+/state) 
    → WebSocket推送 (ws://<your-IP>:8090)
    → H5前端 allDevices 对象
    → 页面显示
```

---

### 五、值类型测试用例

| 测试用例       | 消息内容     | 期望类型  | 期望显示   |
| -------------- | ------------ | --------- | ---------- |
| 数字（温度）   | `25.5`       | `number`  | `25.5`     |
| 整数（湿度）   | `80`         | `number`  | `80`       |
| 字符串（开关） | `"ON"`       | `string`  | `ON`       |
| 布尔值         | `true`       | `boolean` | `true`     |
| 字符串（描述） | `"正常运行"` | `string`  | `正常运行` |

---

### 六、故障排查

如果前端未显示更新，请依次检查：

1. **EMQX 日志**：确认消息已到达 EMQX
2. **server-status-ws.js 日志**：确认服务已订阅主题并收到消息
3. **浏览器控制台**：检查 WebSocket 连接状态和收到的消息
4. **设备配置**：确认设备单元类型为 `state`，且 ID 匹配




---

## 鸿蒙app中state类型设备单元的代码修改汇总

### 1. 数据模型层

**[DeviceModel.ets](file:///d:/openclaw/workspace/HarmonyOS-ArkTS/v/entry/src/main/ets/model/DeviceModel.ets#L24)**：
```typescript
// 修改前
@Trace status: string = '';

// 修改后
@Trace status: string | number | boolean | object = '';
```

### 2. WebSocket服务层

**[WebSocketService.ets](file:///d:/openclaw/workspace/HarmonyOS-ArkTS/v/entry/src/main/ets/services/WebSocketService.ets)**：

- `StateUpdateMessage.state` 类型改为 `string | number | boolean | object`
- `isValidStateUpdateMessage()` 方法允许 state 为任意类型（不再强制要求 string）
- `updateDeviceGroupState()` 方法日志输出支持非字符串类型
- 离线状态判断逻辑支持非字符串状态值

### 3. API服务层

**[ApiService.ets](file:///d:/openclaw/workspace/HarmonyOS-ArkTS/v/entry/src/main/ets/services/ApiService.ets)**：

- `addDeviceUnit()` 的 status 参数类型改为 `string | number | boolean`
- `updateDeviceUnit()` 的 status 参数类型改为 `string | number | boolean`

### 4. UI页面层

**[DeviceDetail.ets](file:///d:/openclaw/workspace/HarmonyOS-ArkTS/v/entry/src/main/ets/pages/DeviceDetail.ets)**：

- `getStatusDisplayText()` 方法支持非字符串状态值
- `getStatusColor()` 方法支持非字符串状态值
- `isUnitOn()` 方法支持非字符串状态值
- `getOnlineCount()` 方法支持非字符串状态值

**[Index.ets](file:///d:/openclaw/workspace/HarmonyOS-ArkTS/v/entry/src/main/ets/pages/Index.ets)**：

- `createDeviceUnit()` 的 status 参数类型改为 `string | number | boolean`
- `getGroupStatusColor()` 中的状态比较支持非字符串类型
- `toggleAllUnits()` 中的状态比较支持非字符串类型

**[model/Index.ets](file:///d:/openclaw/workspace/HarmonyOS-ArkTS/v/entry/src/main/ets/model/Index.ets)**：

- `createDeviceUnit()` 的 status 参数类型改为 `string | number | boolean`
- `getGroupStatusColor()` 中的状态比较支持非字符串类型
- `toggleAllUnits()` 中的状态比较支持非字符串类型

---

### 与服务端的兼容性

| 服务端特性                    | 鸿蒙app适配                         | 状态   |
| ----------------------------- | ----------------------------------- | ------ |
| MQTT实时状态值（数字/字符串） | ✅ `status` 支持任意类型             | 已适配 |
| QUERY命令查询                 | ✅ 通过 WebSocket 接收响应           | 已适配 |
| 离线状态推送                  | ✅ 通过 `message.device.online` 判断 | 已适配 |
| 值类型保留                    | ✅ 不强制转为字符串                  | 已适配 |

现在鸿蒙app的 state 类型设备单元可以正确接收和显示服务端推送的数字、字符串、布尔值等任意类型的状态值，与服务端新的业务逻辑完全一致。