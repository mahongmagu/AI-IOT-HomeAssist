# IoT 智能控制系统 - 设备定义说明文档

> 本文档定义 IoT 智能控制系统中 `devices.json` 的完整格式规范，包括设备组与设备单元的字段定义、单元类型的业务用途、MQTT 消息格式、retain 策略以及不同类型对应的 API 调用接口。

> **本版 v1.2 变更（离线信号源统一为 heartbeat）：** 将心跳机制由"仅 lowPower 专用"扩展为"**所有设备统一以 heartbeat 为唯一离线信号源**"，彻底根除 MQTT retained 消息在服务端重连时被重放导致的离线误判。引入全量 retained 过滤、离线超时倍率参数化（`LOW_POWER_TIMEOUT_MULTIPLIER`）、向后兼容分流（组含心跳→只认心跳；无心跳→回退 state/control）、以及「唤醒时间」单元自动管理。上一版 v1.1 见 `IoT智能控制系统-设备定义说明文档-旧版v1.1备份.md`。

> **2026-10-23 补充（V12.1 retained 处理拆分，仅涉服务端 `server-status-ws.js`）：** V12 原实现将 retained 消息**整条丢弃**（不刷活跃时间、不进状态缓存、不广播），导致服务端重启后状态缓存停留在 devices.json 初始值，前端/App 需等低功耗设备（如温度计休眠 15 分钟）下次唤醒发布才能拿到当前值。现拆分为：**retained 回放仅跳过活跃时间刷新（防误判离线的 V12 核心语义不变），但仍写状态缓存（`cachedStatusStates`）并广播**——服务端重启后靠 broker 回放 retained 秒级恢复各单元当前值，App 一连接即拿到，无需等设备下次唤醒。心跳 retain 恒为 false，不受影响；固件与 App 均无需改动。详见《IoT 智能控制系统 - 设备离线检测功能文档20261012-V12》§2.3.4。

> **2026-10-30 补充（控制服务端 `server-control-tcp.js` 状态缓存补齐）：** 补齐此前 `server-control-tcp.js` 的 `cachedStates` 从未被 MQTT 真实 state 值更新的缺陷。其 MQTT 回调原以 `if (packet.retain) return;` 将全部 retained 消息整条丢弃、且非 retained 也只刷新活跃时间、从不保存 payload，导致 `cachedStates` 长期停留在 devices.json 的静态 `status`（水位单元为 `unknown`），QUERY 与 `/api/status` 因此拿不到真实水位/温度。现改为：**已注册单元的 `/state` 消息无论是否 retained 都解析 payload 写入 `cachedStates[unitId]`**（`unitIsRegistered` 过滤未知主题）；retained 依旧**不刷新活跃时间**（离线判定语义不变）。本改动仅涉控制服务端状态缓存，`server-status-ws.js` 的 WebSocket 广播、离线检测、固件均无改动。

---

## 一、设备定义格式

### 1.1 顶层结构

```json
{
  "<设备组标识>": { <设备组对象> },
  "lastUpdated": "<最后更新时间 ISO 8601>"
}
```

- 顶层是一个 JSON 对象，key 为**设备组标识**（英文短名，如 `"AC01"`、`"wdj"`），value 为设备组对象
- 固定保留一个 `"lastUpdated"` key，记录配置文件最后修改时间

### 1.2 设备组对象格式

```json
{
  "name": "AC01",
  "displayName": "空调一",
  "id": "keting-AC-23343313",
  "location": "客厅",
  "lowPower": true,
  "units": [ <设备单元对象>, ... ]
}
```

### 1.3 设备单元对象格式

```json
{
  "id": "keting-AC-23343313_kg01-6432",
  "name": "kg01",
  "status": "ON",
  "type": "control",
  "customIcon": "🐟"
}
```

---

## 二、字段描述和说明

### 2.1 设备组字段

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `name` | string | 是 | 设备组标识，与顶层 key 一致，英文短名 |
| `displayName` | string | 是 | 设备组显示名称，支持中文，前端/App 展示用 |
| `id` | string | 是 | 设备组唯一 ID，格式为 `位置拼音-英文短名-8位数字`（如 `keting-AC-23343313`） |
| `location` | string | 否 | 设备物理位置，如"客厅""保姆间" |
| `lowPower` | boolean | 否 | 是否为低功耗设备（DeepSleep 模式）。`true` 时启用「唤醒周期×倍率」离线检测，control 指令以 retained 发布 |
| `units` | array | 是 | 设备单元数组，至少包含一个单元 |

#### lowPower 字段详解

| 影响范围 | lowPower: true | lowPower: false / 缺省 |
| --- | --- | --- |
| **离线信号源** | **心跳单元**（每次唤醒发布一次，retain: false） | **心跳单元**（常在线设备周期性发布，retain: false） |
| **离线检测** | 超时 = 唤醒周期 × 倍数 | 超时 = 固定 5 分钟（`OFFLINE_TIMEOUT`） |
| **control 指令 retain** | `retain: true`（设备睡眠期间指令保留在 broker，唤醒后接收） | `retain: false`（实时下发，不保留） |
| **心跳单元** | 必须包含固定 `心跳` 单元（不可删除） | 服务端会自动补齐 `心跳` 单元 |
| **唤醒时间单元** | 设备组内应有 `name: "唤醒时间"` 的 data 单元，status 为唤醒周期（分钟），缺省值 `5`（自动添加） | 不需要 |

> **V12 统一信号源约定（全设备）**：**所有设备（不论 lowPower 与否）在离线检测上统一以 `heartbeat` 心跳为唯一信号源**。业务 `state`/`control` 消息不再作为离线判定依据；服务端 message 回调对**所有主题的 retained 消息一律忽略**（不刷新活跃时间），从根上杜绝 broker 重连重放导致的离线误判。为兼容服务端先行升级、设备端仍为旧固件的过渡期，采用「组内存在 heartbeat 单元 → 只认心跳；无 heartbeat → 回退 state/control」的向后兼容分流。

**心跳设计要点（全设备，V12）**：
- 心跳主题为 `iot/device/{unitId}/heartbeat`，其中 `unitId` = `{设备ID}-heartbeat`（如 `keting-AC-23343313-heartbeat`），**恒 retain: `false`**，仅表达"设备在线"，不携带业务数据。
- 离线判定**只认心跳消息到达**，忽略该组业务 state（尤其 retain: true 的重连回放）触发的活跃刷新。
- 心跳发布时机：
  - **lowPower 设备**：每次唤醒发布一次（与唤醒周期绑定），不额外高频唤醒，避免破坏 DeepSleep 省电。
  - **常在线设备**：周期性发布，间隔应小于 `OFFLINE_TIMEOUT`（5 分钟），保证持续在线不误判。

### 2.2 设备单元字段

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `id` | string | 是 | 设备单元唯一 ID，格式为 `设备组ID_单元名拼音-4位数字`（如 `keting-AC-23343313_kg01-6432`） |
| `name` | string | 是 | 设备单元名称，支持中文（如"温度上限""开关""心跳"） |
| `status` | string/number/boolean | 是 | 设备单元当前状态值，初始值在 devices.json 中定义，运行时由 MQTT 消息动态更新 |
| `type` | string | 是 | 设备单元类型，取值：`control` / `state` / `data` / `text` / `heartbeat` |
| `customIcon` | string | 否 | 自定义图标（Emoji），前端/App 展示用，如 `"🐟"` |
| `modeCapable` | boolean | 否 | **支持手动/自动切换**的持久标识。仅 control 单元使用；该字段存在于设备配置，设备实时状态上报只更新 `status`，**不会覆盖** `modeCapable`，从而保证前端切换按钮稳定保留 |
| `modeManual` | boolean | 否 | 当前/初始运行模式：`true`=手动，`false`=自动（需 `modeCapable: true`） |
| `autoState` | string | 否 | 自动模式下的开关状态，`ON`/`OFF`（默认 `OFF`） |
| `manualState` | string | 否 | 手动模式下的开关状态，`ON`/`OFF`（默认 `OFF`） |

> **手动/自动切换机制（`modeCapable`，2026-10-29）**：控制单元的"是否支持切换"与"开关状态"彻底解耦。`status` 仅表示实时开关状态（设备上报 `ON/OFF` 可自由覆盖），"是否支持手动/自动切换"完全由 `modeCapable` 承担。前端 `parseUnitModeCfg` 以 `modeCapable` 为唯一识别依据（不再依赖旧的 `AUTO/ON`、`ON/AUTO` 等 status 组合字符串），从而即使设备把状态覆盖为纯 `ON/OFF`，手动/自动（AUTO/MANUAL）切换按钮也不会消失。

#### id 命名规则

```
设备组ID_单元名拼音-4位随机数字
示例：keting-AC-23343313_wendushangxian-6735
      └── 设备组ID ──┘ └─ 单元名拼音 ─┘ └随机数┘
```

- **单元名拼音**：中文名称转拼音，去除空格和特殊字符（由配置服务自动生成）
- **4 位随机数字**：防止同名单元冲突
- 特殊约定：系统通过 `unit.name === '唤醒时间'` 或 `unit.id.includes('huanxingshijian')` 或 `unit.id.includes('fasongjiange')` 识别唤醒时间单元
- 特殊约定：系统通过 `unit.type === 'heartbeat'` 或 `unit.id.endsWith('-heartbeat')` 识别心跳单元；**所有设备组统一包含**心跳单元（服务端自动补齐），用于离线判定唯一信号源，且 lowPower 设备组的心跳单元**不可删除**，只要设备存在，心跳单元就永远存在

---

## 三、设备类型及业务用途

### 3.1 类型总览

| 类型 | 中文名 | 业务用途 | 消息方向 | 离线检测 | 前端交互方式 |
| --- | --- | --- | --- | --- | --- |
| `control` | 控制型 | 开关类设备（继电器、舵机），可远程控制 ON/OFF | 服务端→设备端（control）/ 设备端→服务端（state） | ❌ 由组内 heartbeat 统一判定 | ON/OFF 按钮 |
| `state` | 状态型 | 传感器数据（温度、水位），只读不可控 | 设备端→服务端（state） | ❌ 由组内 heartbeat 统一判定 | 查询按钮（QUERY） |
| `data` | 数据型 | 数值参数（温度上限、唤醒时间），可读写 | 双向（datasetting） | ❌ 不参与 | 数值编辑框 |
| `text` | 文本型 | 文本参数（备注、描述），可读写 | 双向（textsetting） | ❌ 不参与 | 文本编辑框 |
| `heartbeat` | 心跳型 | **所有设备**在线信号，只上报不承载业务 | 设备端→服务端（heartbeat） | ✅ 范围外专用于：唯一信号源 | 只读展示（前端过滤） |

> **V12 统一信号源**：**所有设备**（含 control/state 单元）的离线判定统一由该设备组的 `heartbeat` 单元负责；控制/状态单元的 state 消息**不再作为独立离线信号源**（业务消息不再刷新离线活跃时间，从而彻底避免 retain 重连回放干扰）。向后兼容期间，无 heartbeat 单元的旧设备组回退由 state/control 消息判定。

### 3.2 各类型详细说明

#### control（控制型）

**业务用途**：远程控制开关类设备，如继电器、舵机、灯控开关。

**设备行为**：
- 设备订阅 `iot/device/{unitId}/control` 接收控制指令
- 设备执行后发布 `iot/device/{unitId}/state` 上报当前状态
- 离线检测：由该设备组 heartbeat 心跳单元统一判定（V12）

**特殊指令**：
| 指令 | 说明 | 适用设备 |
| --- | --- | --- |
| `ON` | 开启（手动置 ON） | 所有 control 设备 |
| `OFF` | 关闭（手动置 OFF） | 所有 control 设备 |
| `QUERY` | 查询当前状态（设备收到后上报 state） | 所有 control 设备 |
| `AUTO` | 恢复自动模式（尚处于自动流程的设备） | 支持手动/自动切换的 control 设备（`modeCapable: true`） |
| `MANUAL` | 切入手动模式，挂起自动流程，保持当前开关状态，等待手动 ON/OFF | 支持手动/自动切换的 control 设备（`modeCapable: true`） |
| `OTA` | 触发 OTA 升级窗口 | 仅 lowPower 设备（如 AC01） |

**手动/自动切换（`modeCapable`）**：
- 仅当控制单元配置 `modeCapable: true` 时，前端显示"手动/自动切换（AUTO/MANUAL toggle）"按钮
- 前端按钮标签反映当前模式：自动模式显示 `MANUAL`（点击下发 `MANUAL`）、手动模式显示 `AUTO`（点击下发 `AUTO`）
- 设备端收到 `ON/OFF` → 切入手动模式并执行开关；收到 `MANUAL` → 挂起自动流程保持当前状态；收到 `AUTO` → 恢复自动流程
- 稳定性保证：`modeCapable` 为持久配置字段，设备实时状态上报仅覆盖 `status`，不会使该切换按钮消失
- **注意**：已不再使用 `AUTO/ON`、`AUTO/OFF`、`ON/AUTO`、`OFF/AUTO` 这类 status 组合字符串来标识切换单元，统一改用 `modeCapable` 持久标识；`status` 仅保留纯 `ON`/`OFF` 开关状态

**离线检测（V12）**：
- 统一由该设备组 heartbeat 心跳单元判定：常在线设备超时为 `OFFLINE_TIMEOUT`（5分钟），lowPower 设备为「唤醒周期 × 倍数」
- 业务 state 消息不再作为离线信号源；向后兼容期未含 heartbeat 的旧组回退由 state 消息判定（5 分钟）

**实际示例**：
```json
{
  "id": "baomujian-sdj-40858013_kaiguan-2966",
  "name": "开关",
  "status": "OFF",
  "type": "control"
}
```

**支持手动/自动切换的 control 单元示例**（如水泵/风扇）：
```json
{
  "id": "keting-xiaochou-yg-68869937_FAN_PIN-9790",
  "name": "风扇",
  "status": "OFF",
  "type": "control",
  "customIcon": "❄️",
  "modeCapable": true,
  "modeManual": false,
  "autoState": "OFF",
  "manualState": "OFF"
}
```

#### state（状态型）

**业务用途**：只读传感器数据，如温度、水位、湿度。设备端主动上报，前端不可控制。

**设备行为**：
- 设备定时发布 `iot/device/{unitId}/state` 上报传感器数据
- 前端可通过 QUERY 指令主动查询（需对应设备支持）
- 离线检测（V12）：统一由该设备组 heartbeat 心跳单元判定；后端广播 OFFLINE，前端详情页显示"离线"

> **state 值在控制服务端的状态缓存**：`server-control-tcp.js` 的 MQTT 回调订阅 `iot/device/+/state`，对已注册单元的 `/state` 消息**无论是否 retained 都解析 payload 写入 `cachedStates[unitId]`**（新增逻辑，配合 `unitIsRegistered` 过滤未知主题）。这意味着水位（`HIGH/LOW`）、温度数值、控制单元 `ON/OFF` 等真实上报值都会进入服务端状态缓存，`/api/status` 与 QUERY 返回的不再是 devices.json 的静态占位（如 `unknown`）。retained 回放**不刷新活跃时间**，离线判定语义不变。

**离线检测（V12）**：
- 统一由该设备组 heartbeat 心跳单元判定：常在线设备超时为 `OFFLINE_TIMEOUT`（5分钟），lowPower 设备为「唤醒周期 × 倍数」
- 该设备组自身的 state 消息不再作为独立离线信号源；向后兼容期未含 heartbeat 的旧组回退由 state 消息判定（5 分钟）
- 存续需求：若需实现「休眠期间前端仍能看到最后温度」，可将 `state` 发布设为 retain true（如 wdj 温度，固件 ESP12_IoT_wdj.ino 已如此实现）；retained 回放不刷新活跃时间、不影响离线判定，但会更新状态展示值并广播（V12.1），服务端重启后也能靠 broker 回放立即恢复最后温度

**值类型**：支持任意类型

**实际示例**：
```json
{
  "id": "keting-wdj-46716033_wdcgq-8684",
  "name": "温度传感器",
  "status": "25",
  "type": "state"
}
```

#### heartbeat（心跳型，全设备在线信号）

**业务用途**：设备在线健康信号，与业务数据解耦，作为离线判定的**唯一**信号源。

**设备行为**：
- lowPower 设备：**每次唤醒**发布一次 `iot/device/{unitId}/heartbeat`（retain: false）
- 常在线设备：**周期性**发布 `iot/device/{unitId}/heartbeat`（retain: false），间隔应小于 `OFFLINE_TIMEOUT`
- 服务端以心跳活跃时间作为该设备组的离线判定信号源
- lowPower 设备组的心跳单元**不可删除**：只要设备 exists，就永远存在（服务端自动补齐）

**离线检测**：
- 常在线设备：超过 `OFFLINE_TIMEOUT`（5分钟）无心跳 → 标记离线
- lowPower 设备：超过「唤醒周期 × 倍数」无心跳 → 标记离线
- 心跳消息**不得**携带 retain，否则会在服务端重连订阅时被重放，刷新活跃时间戳，导致离线误判

**实际示例**：
```json
{
  "id": "keting-AC-23343313-heartbeat",
  "name": "心跳",
  "status": "1",
  "type": "heartbeat"
}
```

#### data（数据型）

**业务用途**：数值参数配置，如温度上限/下限、起始角度、唤醒时间。前端可编辑，设备端可读取。

**设备行为**：
- 服务端通过 `iot/device/{unitId}/datasetting` 下发参数（retain: true）
- 设备唤醒/连接时订阅该主题，获取最新参数
- 设备可反向发布该主题同步本地参数到服务端

**特殊约定**：
- lowPower 设备组中 `name: "唤醒时间"`（或 `id` 含 `huanxingshijian` / 该组唯一 data 单元）被视为唤醒周期，用于计算离线检测超时
- AC01 的 `name: "控制模式"` 的 data 单元用于联动前端"恢复自动"按钮状态

> 注：wdj 设备实际以 `fasongjiange-6920`（name="唤醒时间"，status=15）作为唤醒时间单元。

**实际示例**：
```json
{
  "id": "keting-AC-23343313_wendushangxian-6735",
  "name": "温度上限",
  "status": "28",
  "type": "data"
}
```

#### text（文本型）

**业务用途**：文本类参数，如设备备注、描述信息。前端可编辑，设备端可读取。

**设备行为**：
- 服务端通过 `iot/device/{unitId}/textsetting` 下发文本（retain: true）
- 设备订阅该主题获取最新文本

**实际示例**：
```json
{
  "id": "keting-ktd-60614408_beizhu-1234",
  "name": "备注",
  "status": "客厅主灯",
  "type": "text"
}
```

---

## 四、消息格式定义

### 4.1 MQTT 主题设计

所有主题统一前缀为 `iot/device`，格式为 `iot/device/{unitId}/{主题类型}`。

| 主题格式 | 用途 | 消息方向 | retain 策略 |
| --- | --- | --- | --- |
| `iot/device/{unitId}/control` | 控制指令 | 服务端 → 设备端 | lowPower: `retain: true`；常在线: `retain: false` |
| `iot/device/{unitId}/state` | 状态上报 | 设备端 → 服务端 | 开关/模式状态: `retain: true`；瞬态传感数据: `retain: false` |
| `iot/device/{unitId}/heartbeat` | 在线心跳 | 设备端 → 服务端 | **`retain: false`（恒不保留）** |
| `iot/device/{unitId}/datasetting` | 数值参数设置 | 双向（服务端↔设备端） | `retain: true`（一律保留） |
| `iot/device/{unitId}/textsetting` | 文本参数设置 | 双向（服务端↔设备端） | `retain: true`（一律保留） |

### 4.2 消息 Payload 格式

#### control 消息

```
主题：iot/device/keting-AC-23343313_kg01-6432/control
Payload：ON          ← 纯文本，无引号
```

| 指令 | Payload | 说明 |
| --- | --- | --- |
| 开启 | `ON` | 大写纯文本 |
| 关闭 | `OFF` | 大写纯文本 |
| 查询 | `QUERY` | 大写纯文本 |
| 自动 | `AUTO` | 仅 lowPower 设备 |
| 升级 | `OTA` | 仅 lowPower 设备 |

#### state 消息

```
主题：iot/device/keting-wdj-46716033_wdcgq-8684/state
Payload：25.5         ← 数字（JSON.parse → number）

主题：iot/device/baomujian-sdj-40858013_kaiguan-2966/state
Payload：ON           ← 字符串（JSON.parse 失败 → 保留 string）
```

| 值类型 | Payload 示例 | 解析结果类型 | 说明 |
| --- | --- | --- | --- |
| 数字 | `25.5` | `number` | 温度、湿度等 |
| 整数 | `80` | `number` | 湿度、计数等 |
| 字符串 | `ON` | `string` | 开关状态 |
| 布尔值 | `true` | `boolean` | 传感器触发状态 |
| JSON | `{"temp":25,"hum":60}` | `object` | 复合数据 |

**服务端解析逻辑**：
```javascript
let stateValue;
try {
  stateValue = JSON.parse(message.toString());  // 尝试解析为原始类型
} catch {
  stateValue = message.toString();              // 解析失败则保留字符串
}
```

#### heartbeat 消息

```
主题：iot/device/keting-AC-23343313-heartbeat/heartbeat
Payload：1            ← 简易在线标记（数字或字面量）
```

| 值类型 | Payload 示例 | 说明 |
| --- | --- | --- |
| 数字 | `1` | 简易在线标记 |
| 时间戳 | `1725...` | 可用设备本地时间作为心跳载荷 |

**注意事项**：
- heartbeat 永远以 `retain: false` 发布
- 服务端订阅 `iot/device/+/heartbeat`，据此刷新该设备组活跃时间
- 服务端在处理心跳时应通过 `packet.retain` 判断并**跳过 retained 消息**（兜底，防重放刷新时间戳）
- **retained 过滤拆分（V12.1，2026-10-23）**：服务端 message 回调对**所有主题**的 retained 消息一律不刷新活跃时间（仅跳过 `updateDeviceActive()`），但**状态值照常写缓存并广播**。心跳恒为 non-retained，真实实时消息不受影响；retained 消息本质是 broker 历史快照，不代表设备此刻在线——故只用于恢复状态展示值，不参与离线判定

#### datasetting 消息

```
主题：iot/device/keting-AC-23343313_wendushangxian-6735/datasetting
Payload：28            ← 纯数字文本
```

#### textsetting 消息

```
主题：iot/device/keting-ktd-60614408_beizhu-1234/textsetting
Payload：客厅主灯      ← 纯文本
```

### 4.3 WebSocket 推送消息格式

#### state-update（状态更新推送）

```json
{
  "type": "state-update",
  "device": {
    "type": "AC01",
    "id": "keting-AC-23343313",
    "category": "relay",
    "unit": "keting-AC-23343313_kg01-6432",
    "unitType": "control",
    "online": true
  },
  "state": "ON",
  "topic": "iot/device/keting-AC-23343313_kg01-6432/state",
  "timestamp": "2026-09-02T10:30:00.000Z"
}
```

#### heartbeat-update（心跳推送）

```json
{
  "type": "state-update",
  "device": {
    "type": "AC01",
    "id": "keting-AC-23343313",
    "category": "control",
    "unit": "keting-AC-23343313-heartbeat",
    "unitType": "heartbeat",
    "online": true
  },
  "state": "1",
  "topic": "iot/device/keting-AC-23343313-heartbeat/heartbeat",
  "timestamp": "2026-09-02T10:30:00.000Z"
}
```

#### offline-update（离线状态推送）

```json
{
  "type": "state-update",
  "device": {
    "type": "AC01",
    "id": "keting-AC-23343313",
    "category": "relay",
    "unit": "keting-AC-23343313_kg01-6432",
    "unitType": "control",
    "online": false
  },
  "state": "OFFLINE",
  "topic": "iot/device/keting-AC-23343313_kg01-6432/state",
  "timestamp": "2026-09-02T10:30:00.000Z"
}
```

---

## 五、不同类型的设备 API 调用接口

### 5.1 服务端口总览

| 服务 | 文件 | 端口 | 功能 |
| --- | --- | --- | --- |
| 配置服务 | `server-config.js` | 3001 | 设备配置管理 CRUD |
| 控制服务 | `server-control-tcp.js` | 3002 | 控制指令下发、参数设置、状态查询 |
| 状态服务 | `server-status-ws.js` | 8090 | WebSocket 实时状态推送 |

### 5.2 control 类型 API

#### 发送控制指令

```http
POST /api/control
Content-Type: application/json

{
  "cmd": "ON",
  "deviceType": "AC01",
  "deviceId": "keting-AC-23343313",
  "category": "relay",
  "unitId": "keting-AC-23343313_kg01-6432",
  "unitType": "control"
}
```

| 参数 | 说明 |
| --- | --- |
| `cmd` | 指令：`ON` / `OFF` / `QUERY` / `AUTO` / `OTA` |
| `deviceType` | 设备组标识（如 `AC01`） |
| `deviceId` | 设备组 ID |
| `category` | 设备类别（如 `relay`） |
| `unitId` | 设备单元 ID |
| `unitType` | 固定 `control` |

**响应**：
```json
{
  "code": 200,
  "msg": "指令 ON 已通过内网TCP下发到 keting-AC-23343313_kg01-6432 (type: control, retained)"
}
```

**retain 策略**：服务端自动查询设备组是否 `lowPower: true`，是则 retained 发布。

#### 简化控制接口

```http
POST /api/control-slot
Content-Type: application/json

{
  "slot": "keting-AC-23343313_kg01-6432",
  "cmd": "ON"
}
```

### 5.3 state 类型 API

#### 查询状态

state 类型设备通过 WebSocket 实时接收状态推送，也可通过 control 接口发送 QUERY 指令主动查询：

```http
POST /api/control-slot
Content-Type: application/json

{
  "slot": "keting-wdj-46716033_wdcgq-8684",
  "cmd": "QUERY"
}
```

**响应流程**：
1. 服务端通过 MQTT 发送 `QUERY` 到 `iot/device/{unitId}/control`
2. 设备收到后发布 `state` 到 `iot/device/{unitId}/state`
3. 状态服务订阅后通过 WebSocket 推送 `state-update` 消息
4. 前端监听 WebSocket 消息获取实时值（5 秒超时回退缓存值）

#### 获取所有设备状态

```http
GET /api/status
```

**响应**：
```json
{
  "code": 200,
  "mqttConnected": true,
  "states": {
    "keting-AC-23343313_kg01-6432": "ON",
    "baomujian-sdj-40858013_kaiguan-2966": "OFFLINE"
  },
  "online": {
    "keting-AC-23343313_kg01-6432": true,
    "baomujian-sdj-40858013_kaiguan-2966": false
  },
  "configs": { ... }
}
```

### 5.4 data 类型 API

#### 设置数值参数

```http
POST /api/set-data
Content-Type: application/json

{
  "slot": "keting-AC-23343313_wendushangxian-6735",
  "value": 28
}
```

**响应**：
```json
{
  "code": 200,
  "msg": "数据设置成功，目标：插槽 keting-AC-23343313_wendushangxian-6735，值：28"
}
```

**MQTT 消息**：服务端发布到 `iot/device/{unitId}/datasetting`，`retain: true`。

### 5.5 text 类型 API

#### 设置文本参数

```http
POST /api/set-text
Content-Type: application/json

{
  "slot": "keting-ktd-60614408_beizhu-1234",
  "value": "客厅主灯"
}
```

**响应**：
```json
{
  "code": 200,
  "msg": "文本设置成功，目标：插槽 keting-ktd-60614408_beizhu-1234，值：客厅主灯"
}
```

**MQTT 消息**：服务端发布到 `iot/device/{unitId}/textsetting`，`retain: true`。

### 5.6 设备配置管理 API（配置服务 3001 端口）

#### 设备组管理

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/devices` | GET | 获取所有设备组 |
| `/api/devices` | POST | 创建设备组 |
| `/api/devices/{groupName}` | GET | 获取单个设备组详情 |
| `/api/devices/{groupName}` | PUT | 修改设备组 |
| `/api/devices/{groupName}` | DELETE | 删除设备组 |
| `/api/devices/reorder` | PUT | 设备组排序（body `{order: [组名]}`，须恰好覆盖全部组名；重写 devices.json key 顺序） |
| `/api/all-units` | GET | 获取所有设备单元列表 |

#### 设备单元管理

| 接口 | 方法 | 说明 |
| --- | --- | --- |
| `/api/devices/{groupName}/units` | GET | 获取设备组所有单元 |
| `/api/devices/{groupName}/units` | POST | 添加设备单元 |
| `/api/devices/{groupName}/units/reorder` | PUT | 设备单元排序（body `{order: [单元ID]}`，须恰好覆盖该组全部单元含心跳；重排 units 数组顺序） |
| `/api/devices/{groupName}/units/{unitId}` | GET | 获取单个单元 |
| `/api/devices/{groupName}/units/{unitId}` | PUT | 修改单元 |
| `/api/devices/{groupName}/units/{unitId}` | DELETE | 删除单元 |

**创建设备单元示例**：
```http
POST /api/devices/AC01/units
Content-Type: application/json

{
  "name": "湿度上限",
  "type": "data",
  "status": "60"
}
```

> **设备单元创建/更新的 modeCapable 支持（2026-10-29）**：添加（POST）与修改（PUT）单元的接口均已持久化手动/自动切换字段。创建或编辑控制单元时可在 JSON body 中携带 `modeCapable`（布尔）及可选的 `modeManual`/`autoState`/`manualState`：
> ```json
> {
>   "name": "风扇",
>   "type": "control",
>   "status": "OFF",
>   "modeCapable": true,
>   "modeManual": false,
>   "autoState": "OFF",
>   "manualState": "OFF"
> }
> ```
> - `modeCapable: true` → 落库 `modeCapable/modeManual/autoState/manualState`
> - `modeCapable: false` 或未携带 → 不启用切换，并清除既有 `modeCapable/modeManual/autoState/manualState` 字段（避免残留）
> - 低功耗设备的「唤醒时间」单元仍仅允许修改 `status`，不受 modeCapable 影响

**心跳单元管理约束（V12，所有设备）**：
- 创建**任何**设备组时，服务端自动生成一个 `type: "heartbeat"`、`name: "心跳"`、id 为 `{设备ID}-heartbeat` 的固定单元
- lowPower 设备组的该心跳单元**不允许删除**（接口对 heartbeat 类型单元的 DELETE 返回 4xx 拒绝）；常在线设备组的心跳单元供服务端离线判定，亦建议保留
- 只要设备 exists，心跳单元就永远存在，保证离线检测信号源恒定（服务端自动修复缺失）

**排序语义（reorder 端点，2026-10-26）**：
- 顺序的**唯一权威载体**就是 devices.json 的组 key 顺序与 units 数组顺序，无独立 order 字段
- 两个 reorder 端点须注册在 `:groupName` / `:unitId` 参数路由之前（Express 按注册顺序匹配，`reorder` 会被参数路由吞掉）；3002 网关（server-control-tcp.js）同样有显式代理路由先行
- order 数组校验为"恰好全覆盖"（无重复、无缺失，单元排序含心跳单元），否则 400
- 已知交互：`PUT /api/devices/{groupName}` 修改组名（改名）时该组会被移到 key 顺序末尾（既有行为），排序后改名的组将掉到最后
- 客户端使用方：鸿蒙 v App 设备管理（组长按拖动）、设备详情页（单元长按拖动）；lite-v / lite-v-android 轮询已改为有序比较，30s 内跟随新顺序

---

## 六、其它描述和说明

### 6.1 retain 策略总结

| 主题类型 | 发布方 | retain | 说明 |
| --- | --- | --- | --- |
| `datasetting` / `textsetting` | 服务端 → broker | ✅ 一律 `true` | 参数是持久配置，最后写入者获胜；设备重启/唤醒能从 broker 恢复最新值 |
| `control` | 服务端 → broker | 按 lowPower 区分 | lowPower: `true`（离线缓冲）；常在线: `false`（防重复触发） |
| `state`（开关/模式） | 设备 → broker | ✅ `true` | 持久运行状态，前端打开应看到最后状态；服务端重启后靠 broker 回放恢复（V12.1） |
| `state`（传感器数据，瞬态） | 设备 → broker | ❌ `false` | 瞬态值，retained 会让过期数据误导前端 |
| `state`（休眠期需保留最后值，如 wdj 温度） | 设备 → broker | ✅ `true` | 休眠期间前端仍能看到最后温度；retained 回放仅恢复状态值、不刷新活跃时间（V12.1），不影响离线判定 |
| `heartbeat` | 设备 → broker | ❌ **恒 `false`** | 在线信号，绝不 retain；否则服务端重连订阅会被重放并刷新离线活跃时间戳 |

### 6.2 离线检测机制

| 设备类型 | 检测对象 | 超时规则 | 说明 |
| --- | --- | --- | --- |
| 常在线（含 heartbeat） | **heartbeat 心跳消息** | 固定 `OFFLINE_TIMEOUT`（默认为 5 分钟） | 周期性心跳贯穿在线判定 |
| **lowPower（含 heartbeat）** | **heartbeat 心跳消息** | **唤醒周期 × 倍数**（默认 × 3） | 每次唤醒发布一次心跳 |
| 旧设备（无 heartbeat，兼容） | 回退 state/control 消息 | 固定 5 分钟 | 向后兼容：服务端先行升级时旧设备不误判 |
| data / text | 不检测 | — | 不参与离线检测 |

> **变更说明（V12）**：旧版以 control/state 的 state 消息作为离线信号源、仅 lowPower 用心跳；本版升级为**所有设备统一以 heartbeat 心跳消息**为唯一离线信号源，业务 state/control 消息不再参与离线判定，配合**全量 retained 过滤**，彻底规避 retain 业务消息在服务端重连订阅时被重放、刷新活跃时间戳导致离线误判的问题。
>
> **V12.1 补充（2026-10-23）**：retained 过滤由「整条丢弃」拆分为「仅不刷新活跃时间」——状态值照常写缓存并广播。服务端重启后靠 broker 回放 retained 秒级恢复各单元当前值（`cachedStatusStates`），App 一连接即拿到当前值，无需等低功耗设备下次唤醒。离线判定语义与 V12 完全一致。

**服务端处理要点（V12/V12.1）**：
- 订阅 `iot/device/+/heartbeat`（或在现有回调中识别 `heartbeat` 段）
- 收到心跳即执行 `updateDeviceActive(unitId)` 刷新活跃时间
- 在 message 回调中通过 `packet.retain` 判断，**retained 消息仅跳过活跃时间刷新**（V12.1 拆分：状态值照常缓存/广播，防止服务端重启后状态停留在 devices.json 初始值）
- 设备组的业务 state 主题消息到达后，不再刷新离线活跃时间（仅更新业务状态展示值）
- 向后兼容分流：`groupHasHeartbeatUnit()` 判断组是否含 heartbeat，含则只认心跳，无则回退 state/control 判定

**离线超时计算（V12，参数化）**：

```
getOfflineTimeout(unitId):
  ├─ 组含 heartbeat 且 lowPower: true
  │   ├─ 有「唤醒时间」单元 → parseInt(status) × LOW_POWER_TIMEOUT_MULTIPLIER × 60 × 1000
  │   └─ 无「唤醒时间」单元 → OFFLINE_TIMEOUT × LOW_POWER_TIMEOUT_MULTIPLIER（兜底）
  ├─ 组含 heartbeat 且常在线 → OFFLINE_TIMEOUT
  └─ 无 heartbeat（兼容） → OFFLINE_TIMEOUT（回退判定）
```

`LOW_POWER_TIMEOUT_MULTIPLIER`（`.env`，默认 3）对**所有 lowPower 设备全局生效**；单台设备需调「唤醒时间」单元 status 值调整其超时。

**超时计算示例（V12：信号源统一为心跳单元）**：

| 设备 | lowPower | 唤醒时间 | 倍数 | 离线超时 | 信号源 |
| --- | --- | --- | --- | --- | --- |
| AC01 | true | 5 分钟 | 3 | 15 分钟 | 心跳单元 |
| AC01（倍率调5） | true | 5 分钟 | 5 | 25 分钟 | 心跳单元 |
| wdj 温度计 | true | 15 分钟 | 3 | 45 分钟 | 心跳单元 |
| ys02（无唤醒时间） | true | — | 3 | 15 分钟（兜底） | 心跳单元 |
| kqyws 喂食器 | 否 | — | — | 5 分钟 | 心跳单元 |
| ktd 客厅灯 | 否 | — | — | 5 分钟 | 心跳单元 |

### 6.3 设备组前端显示规则

#### 设备组卡片颜色判定

getGroupStatusColor(): 过滤 control 单元 ├─ 任一 control 离线 → 'offline'（灰色） ├─ 全部 ON → 'green' ├─ 部分 ON → 'orange' └─ 全部 OFF → 'black'

> **V12 补充**：所有设备组的在线状态统一由 heartbeat 心跳单元判定；心跳超时即视为该设备离线。前端初始化时以 `/api/status` 的 `online` 填充 `deviceOnlineStatus`；设备组含 heartbeat 单元时，以其在线状态作为整组离线判定依据。

#### 设备组离线合并判定
groupAllOffline = heartbeat 在线状态为离线（优先） || control_任一离线 || state_全部离线

| 规则 | 说明 |
| --- | --- |
| **heartbeat 决定整组（V12）** | 设备组含 heartbeat 时，以其在线状态作为整组离线判定的首要依据（离线信号源统一） |
| **control 一票否决** | 任意 1 个 control 单元离线 → 整个设备组灰色（兼容/无 heartbeat 组） |
| **state 全军覆没** | 仅当**所有** state 单元都离线时 → 整个设备组灰色（兼容/无 heartbeat 组） |
| **data/text 不参与** | data 和 text 类型不参与离线判定 |

#### 显示效果

| 状态 | 图标颜色 | 透明度 | 详情页显示 | 提示信息 |
| --- | --- | --- | --- | --- |
| 全部 control ON | 绿色 | 100% | 正常 | 无 |
| 部分 control ON | 橙色 | 100% | 正常 | 无 |
| 全部 control OFF | 黑色 | 100% | 正常 | 无 |
| 离线（含 state 离线 / heartbeat 超时） | 灰色 | 60% | control/state 显示 OFFLINE | ⚠️ 离线 |

### 6.4 devices.json 完整示例（按真实配置校准）

> 说明：以下为与当前 `devices.json` 一致的示例（示意），并已为设备（AC01、wdj 等）补充 `{设备ID}-heartbeat` 心跳单元。真实配置中所有设备组均含心跳单元，服务端启动/文件变化时自动补齐缺失项。

```json
{
  "AC01": {
    "name": "AC01",
    "displayName": "空调一",
    "id": "keting-AC-23343313",
    "location": "客厅",
    "lowPower": true,
    "units": [
      {
        "id": "keting-AC-23343313-heartbeat",
        "name": "心跳",
        "status": "1",
        "type": "heartbeat"
      },
      {
        "id": "keting-AC-23343313_kg01-6432",
        "name": "kg01",
        "status": "AUTO",
        "type": "control"
      },
      {
        "id": "keting-AC-23343313_kongzhimoshi-5321",
        "name": "控制模式",
        "status": "手动",
        "type": "data"
      },
      {
        "id": "keting-AC-23343313_wendushangxian-6735",
        "name": "温度上限",
        "status": "28",
        "type": "data"
      },
      {
        "id": "keting-AC-23343313_wenduxiaxian-5249",
        "name": "温度下限",
        "status": "20",
        "type": "data"
      },
      {
        "id": "keting-AC-23343313_qishijiaodu-9064",
        "name": "起始角度",
        "status": "0",
        "type": "data"
      },
      {
        "id": "keting-AC-23343313_zhongzhijiaodu-1986",
        "name": "终止角度",
        "status": "60",
        "type": "data"
      },
      {
        "id": "keting-AC-23343313_huanxingshijian-7645",
        "name": "唤醒时间",
        "status": "5",
        "type": "data"
      }
    ]
  },
  "wdj": {
    "name": "wdj",
    "displayName": "温度计",
    "id": "keting-wdj-46716033",
    "location": "客厅",
    "lowPower": true,
    "units": [
      {
        "id": "keting-wdj-46716033-heartbeat",
        "name": "心跳",
        "status": "1",
        "type": "heartbeat"
      },
      {
        "id": "keting-wdj-46716033_wdcgq-8684",
        "name": "温度传感器",
        "status": "25",
        "type": "state"
      },
      {
        "id": "keting-wdj-46716033_fasongjiange-6920",
        "name": "唤醒时间",
        "status": "15",
        "type": "data"
      },
      {
        "id": "keting-wdj-46716033_wdjstatus-2275",
        "name": "wdjstatus",
        "status": "init",
        "type": "text"
      }
    ]
  },
  "sdj": {
    "name": "sdj",
    "displayName": "扫地机",
    "id": "baomujian-sdj-40858013",
    "location": "保姆间",
    "units": [
      {
        "id": "baomujian-sdj-40858013_kaiguan-2966",
        "name": "开关",
        "status": "ON",
        "type": "control"
      }
    ]
  },
  "shg": {
    "name": "shg",
    "displayName": "珊瑚缸",
    "id": "keting-shg-64771774",
    "location": "客厅",
    "units": [
      {
        "id": "keting-shg-64771774_fengshan-0838",
        "name": "风扇",
        "status": "OFF",
        "type": "control"
      },
      {
        "id": "keting-shg-64771774_yangqi-0041",
        "name": "氧气",
        "status": "ON",
        "type": "control"
      },
      {
        "id": "keting-shg-64771774_weishi-3278",
        "name": "喂食",
        "status": "ON",
        "type": "control"
      },
      {
        "id": "keting-shg-64771774_gongshui-5747",
        "name": "供水",
        "status": "ON",
        "type": "control"
      },
      {
        "id": "keting-shg-64771774_gaoshuiweichuanganqi-5209",
        "name": "高水位传感器",
        "status": "ON",
        "type": "state"
      },
      {
        "id": "keting-shg-64771774_dishuiweichuanganqi-9611",
        "name": "低水位传感器",
        "status": "ON",
        "type": "state"
      },
      {
        "id": "keting-shg-64771774_wenduchuanganqi-5906",
        "name": "温度传感器",
        "status": "35",
        "type": "state"
      },
      {
        "id": "keting-shg-64771774_wendushangxianzhi-3641",
        "name": "温度上限值",
        "status": "31",
        "type": "data"
      },
      {
        "id": "keting-shg-64771774_wenduxiaxianzhi-1602",
        "name": "温度下线值",
        "status": "26",
        "type": "data"
      }
    ]
  },
  "kqyws": {
    "name": "kqyws",
    "displayName": "孔雀鱼喂食",
    "id": "keting-kqyws-30616007",
    "location": "客厅",
    "units": [
      {
        "id": "keting-kqyws-30616007_weishiqi-0344",
        "name": "喂食器",
        "status": "ON",
        "type": "control",
        "customIcon": "🐟"
      },
      {
        "id": "keting-kqyws-30616007_weishisudu-8389",
        "name": "喂食速度",
        "status": "20",
        "type": "data"
      }
    ]
  },
  "lastUpdated": "2026-10-09T12:12:31.499Z"
}
```

### 6.5 新增设备组流程

1. **通过配置 API 创建**：
   ```http
   POST /api/devices
   {
     "name": "wsj",
     "displayName": "卫生间灯",
     "location": "卫生间",
     "units": [
       {
         "name": "开关",
         "type": "control",
         "status": "OFF"
       }
     ]
   }
   ```
2. 系统自动生成设备组 ID 和单元 ID（拼音转换 + 随机数字后缀）
3. 写入 `devices.json` 并更新 `lastUpdated`
4. 状态服务和控制服务检测到文件变化后自动刷新缓存
5. **（所有设备）** 系统自动附加一个 `heartbeat` 心跳单元（id 为 `{设备ID}-heartbeat`）
6. **（lowPower 设备）** 系统自动附加「唤醒时间」data 单元（缺省值 `"5"`）；lowPower 转换回普通设备时该单元自动删除

### 6.6 lowPower 设备组配置要点

新增 lowPower 设备组时需注意：

1. **设备组级别**添加 `"lowPower": true`
2. **必须有「唤醒时间」data 单元（自动添加，缺省值 `"5"`）**：
   ```json
   {
     "name": "唤醒时间",
     "status": "5",
     "type": "data"
   }
   ```
   - `name` 为"唤醒时间"或 `id` 含 `huanxingshijian`/`fasongjiange`
   - `status` 为唤醒周期（分钟），整数字符串
   - **自动管理**：创建/转成 lowPower 时自动添加（缺省 5）；lowPower 转回普通设备时自动删除；该单元在 lowPower 组内**不可单独删除**（否则服务端 400 拒绝），服务端启动/文件变化自动修复缺失
3. **自动包含心跳单元（所有设备统一，V12）**：
   ```json
   {
     "name": "心跳",
     "status": "1",
     "type": "heartbeat"
   }
   ```
   - 设备每次唤醒发布一次 `heartbeat`（retain: false）
4. **control 单元的指令**会自动以 retained 模式发布
5. **离线超时**自动按「唤醒时间 × LOW_POWER_TIMEOUT_MULTIPLIER」（默认 ×3）计算，信号源统一为**心跳单元**

### 6.7 已知限制

| 限制 | 说明 |
| --- | --- |
| 非 lowPower：control/state 参与离线检测 | 常在线设备以业务 state 消息为信号源，data/text 不参与（V12 起所有设备统一以 heartbeat 为信号源；此行为仅存于向后兼容无 heartbeat 旧组） |
| lowPower：心跳单元为唯一离线信号源 | 心跳 publish 必须 retain: false；业务 state retain 不再影响该设备离线判定 |
| 全设备统一 heartbeat 信号源（V12） | 所有设备（不论 lowPower）以 heartbeat 为唯一离线信号源；无 heartbeat 的旧组才回退 state/control 判定 |
| 心跳单元不可删除 | 只要设备 exists，心跳单元就永远存在，防止离线信号源缺失 |
| 唤醒时间需手动维护 | 修改唤醒时间后需同步更新 devices.json 和固件中的值 |
| 配置文件存储 | 使用 JSON 文件存储，非数据库，高并发场景需考虑文件锁 |
| state 消息 retain 需设备端配合 | 服务端不发布 state，retain 策略由设备端 publish 代码决定 |
| 服务端需过滤 retained heartbeat | message 回调中通过 packet.retain 跳过 retained 心跳，防止重放刷新时间戳 |
| retained 仅过滤活跃时间，不过滤状态值（V12.1） | retained 回放照常写状态缓存并广播，防止服务端重启后各单元停留在 devices.json 初始值（温度计等休眠设备无需等下次唤醒） |

---

**文档版本**: v1.2（全设备 heartbeat 统一信号源；2026-10-23 补充 V12.1 retained 处理拆分）  
**生成日期**: 2026-10-12（V12.1 补充：2026-10-23）  
**适用版本**: IoT Web AI v11  
**上一版本**：`IoT智能控制系统-设备定义说明文档-旧版v1.1备份.md`（v1.1，已保留）