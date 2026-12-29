# ESP12_IoT_AC01 设计与说明文档

> ESP12F 空调控制器 AC01 —— 基于 DeepSleep 低功耗模式、纯手动控制与双模式 OTA 的舵机驱动程序
>
> （v1.6.0 起：已移除温度传感器联动与温度上下限参数，完全改为手动控制）

---

## 一、系统概述

### 1.1 设计目标

ESP12F 作为空调控制器，通过 MQTT 接收前端/鸿蒙 App 下发的手动指令（ON/OFF）驱动舵机执行开关动作。设备本身不再测温、不再依据温度自动动作，**完全由用户手动控制**。设备运行在 DeepSleep 低功耗模式，由 RTC 内存持久化参数与控制状态，定时唤醒执行一次完整的"联网-升级检查-收指令-动作-上报-休眠"周期。

### 1.2 系统架构

```
┌─────────────────────────────────────────────────────────────────────────┐
│                     AC01 手动控制系统架构                                │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│  ┌──────────────┐   datasetting/control   ┌──────────────┐             │
│  │  前端 index  │ ←────────────────────→ │   EMQX MQTT  │             │
│  │  /鸿蒙 App   │  (参数下发 / 手动指令)  │   服务器      │             │
│  └──────────────┘                         │ <your-IP> │             │
│                                           └──────┬───────┘             │
│                                                  │ state / datasetting │
│                                                  │ (发布状态与参数)     │
│                                                  ↓                     │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │                    ESP12F AC01 控制器                            │  │
│  │  ┌──────────┐  ┌──────────┐  ┌──────────┐  ┌──────────────┐    │  │
│  │  │DeepSleep │→ │ WiFi/MQTT│→ │手动指令   │→ │ Servo舵机驱动 │    │  │
│  │  │ 定时唤醒  │  │ 联网通信  │  │ 执行状态机│  │ GPIO5        │    │  │
│  │  └──────────┘  └──────────┘  └──────────┘  └──────────────┘    │  │
│  │        ↑              ↑                           ↓             │  │
│  │        └────RTC持久化├← HTTP OTA ← Node服务 ← ───┘             │  │
│  │                       └← retained指令（手动ON/OFF/QUERY/OTA）  │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│                                                                         │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │                    Node 服务端                                    │  │
│  │  server-control-tcp.js (3002)  server-config.js (3001)          │  │
│  │  ├─ /api/control (按lowPower标记决定retain)                      │  │
│  │  └─ OTA/ota-routes.js (GET /ota/:unitId/version + firmware.bin) │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

### 1.3 核心特性

| 特性 | 说明 |
| --- | --- |
| 低功耗运行 | DeepSleep 模式，休眠电流 20-30μA 级别 |
| RTC 持久化 | 参数、手动控制状态保存在 RTC 用户内存，DeepSleep 重启不丢失，断电丢失 |
| 纯手动控制 | 只响应 ON/OFF 指令，舵机做完整往返动作后回到起始角度；无任何温度/自动逻辑 |
| 参数双向同步 | 通过 MQTT datasetting 主题（retained）实现前端↔设备参数同步（起始/终止角度、唤醒时间） |
| 状态/心跳上报 | kg01 状态 retained 上报（低功耗离线期间前端可读），心跳 retain 恒 false 供服务端离线判定 |
| HTTP OTA 自动升级 | 每次唤醒检查服务器固件版本，发现新版本自动下载升级并重启 |
| MQTT 触发 OTA | retained "OTA" 指令触发 ArduinoOTA 保持唤醒窗口，Arduino IDE 网络端口上传 |

---

## 二、硬件设计

### 2.1 元件清单

| 元件 | 型号/规格 | 用途 |
| --- | --- | --- |
| 主控 | ESP-12F (ESP8266) | 控制核心，WiFi + DeepSleep |
| 执行器 | 舵机（SG90 或同类） | 驱动空调开关拨杆 |
| 杜邦线 | GPIO16 → RST | DeepSleep 定时唤醒硬件接线 |

> 注：v1.6.0 起已移除对外部温度传感器（wdj/DS18B20）的依赖，硬件上 AC01 仅需主控 + 舵机。

### 2.2 引脚分配

| ESP12F 引脚 | 连接对象 | 功能 |
| --- | --- | --- |
| GPIO5 | 舵机信号线（橙/白线） | PWM 驱动舵机 |
| GPIO16 | RST（自连） | DeepSleep 定时唤醒 |
| 3V3 | 舵机信号线供电参考 | 逻辑电平参考 |
| GND | 舵机 GND + ESP12F GND 共地 | 电源回流 |

### 2.3 供电要求

> **重要**：舵机必须独立 5V 供电，GND 与 ESP12F 共地。切勿用 ESP12F 的 3.3V 直接驱动舵机电源，否则会导致复位或不工作。

```
   5V电源 ──┬──→ 舵机 VCC（红线）
            │
            └──→ ESP12F VIN/5V（如适用）

   3V3  ──→ ESP12F 3V3（独立供电）

   GND  ──┬──→ 舵机 GND（棕/黑线）
           └──→ ESP12F GND
```

### 2.4 DeepSleep 唤醒硬件接线

ESP8266 的 DeepSleep 定时唤醒需要 GPIO16 连接 RST 引脚：

```
   GPIO16 ──── 杜邦线 ──── RST
```

DeepSleep 到时后，GPIO16 输出低电平复位 RST，芯片重启执行 `setup()`。未接此线则无法定时唤醒。

---

## 三、软件设计

### 3.1 模块划分

程序按功能分为以下模块（见 [ESP12_IoT_AC01.ino](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino)）：

| 模块 | 代码位置 | 职责 |
| --- | --- | --- |
| 配置区 | [L43-L70](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L43-L70) | WiFi/MQTT/OTA/设备ID/引脚定义 |
| RTC 内存 | [L72-L177](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L72-L177) | ManualState/ManualCommand枚举、RtcData结构体、读写/恢复/保存 |
| 主题构建 | [L117-L133](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L117-L133) | 运行时拼接各单元主题字符串 |
| WiFi 管理 | [L178-L208](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L178-L208) | 连接/关闭 WiFi，含 forceSleep 低功耗 |
| HTTP OTA | [L211-L266](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L211-L266) | 版本比较 + HTTP 拉取自动升级 |
| MQTT 回调 | [L269-L333](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L269-L333) | 处理参数 datasetting 与 kg01 控制指令（ON/OFF/QUERY/OTA） |
| 参数/状态/心跳发布 | [L334-L383](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L334-L383) | 发布参数（retained）、kg01 状态（retained）、心跳（非 retained，带重试） |
| 舵机驱动 | [L386-L408](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L386-L408) | 支持正向/反向逐步运动 |
| MQTT 连接 | [L412-L451](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L412-L451) | 连接/订阅/消息循环处理 |
| OTA 模式 | [L455-L500](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L455-L500) | MQTT 触发的 ArduinoOTA 保持唤醒窗口 |
| 手动控制 | [L503-L518](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L503-L518) | ON/OFF 指令执行、状态切换 |
| 主流程 setup | [L521-L620](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L521-L620) | DeepSleep 唤醒后的 13 步完整执行周期 |

### 3.2 RTC 内存数据结构

RTC 用户内存用于在 DeepSleep 重启间持久化数据（[L72-L95](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L72-L95)）：

```c
#define RTC_MAGIC    0xAC01AC03  // 结构体布局变更时递增，使旧RTC数据失效

// 手动控制状态（持久化到RTC）
enum ManualState {
  STATE_OFF = 0,  // 设备关闭（舵机停在起始角度）
  STATE_ON  = 1   // 设备开启（舵机停在终止角度）
};

// 本次唤醒收到的手动指令（瞬时，不持久化）
enum ManualCommand {
  CMD_NONE = 0,
  CMD_ON   = 1,
  CMD_OFF  = 2
};

// RTC内存结构（32位对齐）
struct RtcData {
  uint32_t magic;        // 魔数，判断RTC内存是否有效
  uint32_t wakeupTime;   // 唤醒时间（分钟）
  uint32_t startAngle;   // 起始角度
  uint32_t endAngle;     // 终止角度
  uint32_t manualState;  // 手动控制状态（ManualState枚举）
};
```

**设计要点**：
- 所有字段使用 `uint32_t` 保证 32 位对齐，满足 `ESP.rtcUserMemoryRead/Write` 要求
- `magic` 字段用于区分"首次上电"（RTC 为随机值）与"DeepSleep 唤醒"（RTC 有效）
- `manualState` 持久化到 RTC，手动开关状态跨唤醒周期保留（断电丢失，回到默认 OFF）
- `RTC_MAGIC` 从 `0xAC01AC02` 递增为 `0xAC01AC03`（v1.6.0），**删除了温度上限/下限与滞回触发状态字段**，旧 RTC 数据自动失效

### 3.3 手动控制状态机

设备为**纯手动控制**，无温度感应、无自动动作，只有两种状态（[ManualState L76-L80](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L76-L80)）：

```
                 ┌────────── ON 指令 ──────────┐
                 │  舵机往返一次，状态置为 ON     │
                 ▼                             │
            ┌─────────┐                  ┌─────────┐
            │ STATE_ON│                  │STATE_OFF│
            │ (终止角) │                  │ (起始角) │
            └─────────┘                  └─────────┘
                 ▲                             │
                 └────────── OFF 指令 ─────────┘
                     舵机往返一次，状态置为 OFF
```

| 当前状态 | 收到的指令 | 舵机动作 | 动作后状态 | 发布 kg01 state |
| --- | --- | --- | --- | --- |
| OFF | ON | 起始→终止→起始（完整往返） | ON | ON（执行前发布） |
| ON | OFF | 起始→终止→起始（完整往返） | OFF | OFF（执行前发布） |
| 任意 | QUERY | 不动作 | 不变 | 当前状态（ON/OFF） |
| 任意 | OTA | 不动作 | 不变 | OTA（进入 OTA 模式时发布） |

**设计要点**：
- 手动 ON/OFF 舵机均执行**完整往返周期**（起始→终止→起始），动作完成后舵机回到起始角度——避免舵机长时间停在终止角度堵转发热；实际开关状态由 kg01 状态（RTC 持久化）表示
- 指令为瞬时执行，无"自动/手动"模式之分，无"恢复自动"逻辑

### 3.4 retained 指令机制

低功耗设备离线时间长，控制指令由服务端以 retained 发布，设备唤醒订阅时立即收到（[callback kg01 分支 L312-L332](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L312-L332)）：

```
前端点击开关 → /api/control → 查到AC01 lowPower=true
  → retained发布 ON/OFF/QUERY/OTA 到 kg01/control（消息留在broker）
  → 设备下个唤醒周期订阅瞬间收到
  → ON/OFF：callback立即清除retained（发布空payload防重复执行）→ 记录到 g_manualCmd
  → QUERY：立即上报当前状态，不清除retained（查询类无重复执行风险）
  → OTA：清除retained并置 g_otaMode=true
  → 步骤9执行 handleManualCommand()
```

**设计要点**：
- ON/OFF 处理前先发布空 payload 清除 retained，防止下次唤醒重复执行
- 指令执行有固有延迟：最迟一个唤醒周期（默认5分钟）

### 3.5 参数校验规则

MQTT 回调中对每个参数进行范围校验（[callback L281-L309](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L281-L309)）：

| 参数 | 有效范围 | 越界处理 |
| --- | --- | --- |
| 起始角度 | 0 ≤ v ≤ 180 | 忽略，保持原值 |
| 终止角度 | 0 ≤ v ≤ 180 | 忽略，保持原值 |
| 唤醒时间 | 0 < v ≤ 1440（分钟） | 忽略，保持原值 |

> 温度上限/下限参数已随 v1.6.0 从 devices.json 与固件中移除，前端不再下发。

---

## 四、OTA 固件升级

### 4.1 两种 OTA 机制概述

DeepSleep 睡眠期间 CPU 和射频完全断电，无法 OTA。两种机制均利用唤醒后的在线窗口完成升级。

| 机制 | 触发方式 | 固件来源 | 在线时长 | 适用场景 |
| --- | --- | --- | --- | --- |
| 方式一：HTTP 自动拉取 | 每次唤醒自动检查 | 服务端 bin 文件 | ~1秒（无更新） | 日常迭代、批量升级 |
| 方式二：MQTT 触发 ArduinoOTA | 手动发布 retained "OTA" | Arduino IDE 网络端口 | 3分钟保持唤醒 | 现场调试、临时升级 |

### 4.2 方式一：HTTP 自动拉取

**配置参数**（[L55-L58](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L55-L58)）：

```cpp
const char* FW_VERSION    = "1.6.0";
const char* otaVersionUrl = "http://<your-IP>:3002/ota/keting-AC-23343313/version";
const char* otaBinUrl     = "http://<your-IP>:3002/ota/keting-AC-23343313/firmware.bin";
```

**流程**（[checkHttpOta() L223-L266](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L223-L266)）：

```
HTTP GET 版本号接口
  ├─ 服务器不可达 → 静默跳过，继续正常流程
  └─ 返回版本号
       ├─ compareVersion(remote, local) <= 0 → 已是最新，跳过
       └─ remote > local → ESPhttpUpdate.update() 下载+写入Flash+自动重启
            ├─ 成功 → 直接重启（不执行后续代码）
            └─ 失败 → 打印错误，继续正常流程
```

**调用位置**：setup 步骤 4（[L539-L540](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L539-L540)），WiFi 连接后、MQTT 连接前。

**版本比较函数**（[compareVersion() L211-L219](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L211-L219)）：支持 `x.y.z` 语义化版本，逐段解析三段整数比较。

### 4.3 方式二：MQTT 触发 ArduinoOTA

**触发**：MQTTX 或 API 发布 retained "OTA" 到 `iot/device/keting-AC-23343313_kg01-6432/control`

**流程**（[enterOtaMode() L455-L500](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L455-L500)）：

```
MQTT callback 收到 "OTA"
  ├─ 立即清除 retained（发布空 payload）
  └─ g_otaMode = true

setup 步骤 11 检查 g_otaMode
  └─ enterOtaMode()
       ├─ 发布 kg01 状态 "OTA"
       ├─ ArduinoOTA 配置（hostname + 4个回调）
       ├─ 循环3分钟: ArduinoOTA.handle() + client.loop()
       ├─ Arduino IDE 上传完成 → 自动重启
       └─ 超时 → 发布 kg01 状态 "OFF" → 继续进入 DeepSleep
```

### 4.4 OTA 服务端

| 组件 | 位置 | 说明 |
| --- | --- | --- |
| [ota-routes.js](file:///d:/.openclaw/workspace/iot-web-ai/v/OTA/ota-routes.js) | OTA/ | 共享 Express 路由模块 |
| 固件目录 | OTA/firmware/keting-AC-23343313/ | 按"设备ID.bin"命名存放固件 + version 文件 |
| 服务挂载 | server-config.js + server-control-tcp.js | `app.use(require('./OTA/ota-routes'))` |
| 接口 | `GET /ota/:unitId/version` + `GET /ota/:unitId/firmware.bin` | 路径穿越防护 + 流式传输 |

> 详见 [OTA架构与代码实现文档.md](file:///d:/.openclaw/workspace/iot-web-ai/v/OTA/OTA架构与代码实现文档.md)

### 4.5 升级失败后的自动重试机制

两种 OTA 机制的失败处理均遵循"**静默降级 + 下次唤醒重试**"策略，不需要额外的重试代码，重试由 DeepSleep 周期性唤醒天然驱动。

#### 4.5.1 方式一（HTTP 自动拉取）失败场景与重试

| 失败场景 | 当前周期行为 | 下次唤醒行为 | 代码位置 |
| --- | --- | --- | --- |
| Node 服务未启动 | `服务器不可达(-1)，跳过OTA检查`，继续正常流程 | 再次尝试 GET version，服务恢复则正常升级 | [L232-L237](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L232-L237) |
| 网络/WiFi 不稳定导致 GET 超时 | 同上 | 下个周期重试 | 同上 |
| version 文件不存在（404） | `服务器不可达(404)，跳过OTA检查`，继续正常流程 | 重新尝试 | 同上 |
| firmware.bin 不存在 | `ESPhttpUpdate` 返回 `HTTP_UPDATE_FAILED`，打印错误，继续正常流程 | 下个周期重新尝试下载 | [L256-L258](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L256-L258) |
| 下载中断（网络断开） | `ESPhttpUpdate` 返回 `HTTP_UPDATE_FAILED`，旧固件完好 | 下个周期重新下载 | 同上 |
| Flash 写入失败 | `ESPhttpUpdate` 返回 `HTTP_UPDATE_FAILED` | 下个周期重试（罕见，通常是硬件问题） | 同上 |

**重试时序示例**（Node 服务在第 2 次唤醒时恢复）：

```
T=0min    唤醒 → 检查固件版本...服务器不可达(-1)，跳过OTA检查 → 正常流程 → 休眠
T=5min    唤醒 → 检查固件版本...服务器不可达(-1)，跳过OTA检查 → 正常流程 → 休眠
T=10min   唤醒 → 检查固件版本...服务器版本1.6.0，本地版本1.5.x → 发现新版本 → 下载升级 → 自动重启
T=10min   唤醒 → 检查固件版本...服务器版本1.6.0，本地版本1.6.0 → 已是最新 → 正常流程 → 休眠
```

**关键设计**：`checkHttpOta()` 的所有失败路径都是 `return` 而非 `goto enterSleep`，确保升级失败不影响本周期的指令收发与状态上报功能——设备会继续执行后续的 MQTT 连接、指令接收和舵机动作，只是固件版本保持不变。

#### 4.5.2 方式二（MQTT 触发 ArduinoOTA）失败场景与重试

| 失败场景 | 当前周期行为 | 下次唤醒行为 | 代码位置 |
| --- | --- | --- | --- |
| OTA 指令到达时设备在睡眠 | retained 消息留在 broker | 唤醒订阅瞬间收到，进入 OTA 模式 | MQTT 协议特性 |
| 3 分钟内未上传（超时） | `OTA窗口超时`，发布 kg01 状态 OFF，继续 DeepSleep | retained 已在 callback 中清除，不会重复进入 | [L497-L499](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L497-L499) |
| 上传中断（IDE 断开/网络问题） | ArduinoOTA onError 回调打印错误，继续等待至超时 | retained 已清除，不会重复进入 | [L481-L489](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L481-L489) |
| 上传完成但校验失败 | onError 回调 `OTA_END_ERROR: 结束失败`，旧固件完好 | retained 已清除，需手动再次发布 OTA 指令重试 | [L488](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L488) |

**重试方式**：方式二失败后**不会自动重试**（retained 指令已在 callback 中清除），需要操作者重新发布 retained "OTA" 指令触发下次升级窗口。这是有意设计——方式二用于现场调试，自动重试会反复占用 3 分钟唤醒窗口，影响设备正常休眠节律。

#### 4.5.3 双分区保护机制

ESP8266 的 Flash 采用双分区设计（OTA 分区 + 运行分区），提供硬件级失败保护：

```
┌───────────────────────────────────┐
│            Flash 布局              │
├───────────────┬───────────────────┤
│  运行分区      │   OTA 分区        │
│ (当前固件)     │ (新固件写入区)    │
│ 1.5.x 运行中   │ ← 下载写入1.6.0   │
├───────────────┴───────────────────┤
│  写入完成且校验通过 → 切换启动分区  │
│  写入失败/校验失败 → 保持运行旧固件 │
└───────────────────────────────────┘
```

| 场景 | 结果 |
| --- | --- |
| 下载到 50% 时断网 | OTA 分区数据不完整，校验失败，继续运行旧固件，下次唤醒重试 |
| 下载完成但 Flash 写入异常 | 双分区未切换，旧固件完好，下次唤醒重试 |
| 新固件启动崩溃（无限重启） | 旧分区仍存在，可通过删除服务端 bin 文件跳过升级；或 USB 烧录旧固件 |

#### 4.5.4 重试总结

| 维度 | 方式一（HTTP 自动拉取） | 方式二（MQTT 触发 ArduinoOTA） |
| --- | --- | --- |
| 重试触发 | 自动（每次唤醒都检查） | 手动（需重新发布 OTA 指令） |
| 重试间隔 | 每个唤醒周期（默认 5 分钟） | 手动控制 |
| 最大重试次数 | 无限（直到升级成功或撤回新版本） | 取决于操作者 |
| 失败对控制的影响 | 无影响（静默跳过，继续正常流程） | 占用 3 分钟唤醒窗口 |
| 旧固件安全性 | 双分区保护，旧固件始终完好 | 双分区保护，旧固件始终完好 |
| 撤回升级的方法 | 删除/降级服务端 version 文件 | 不再发布 OTA 指令 |

---

## 五、MQTT 主题设计

### 5.1 主题清单

所有主题遵循项目规范 `iot/device/{unitId}/{type}`：

| 主题 | 方向 | 类型 | 用途 |
| --- | --- | --- | --- |
| `iot/device/keting-AC-23343313_kg01-6432/control` | 服务端→设备 | control | 接收 ON/OFF/QUERY/OTA（ON/OFF/OTA 为 retained） |
| `iot/device/keting-AC-23343313_kg01-6432/state` | 设备→服务端 | state | 发布 kg01 ON/OFF/OTA 状态（retained） |
| `iot/device/keting-AC-23343313_qishijiaodu-9064/datasetting` | 双向 | datasetting | 起始角度同步（retained） |
| `iot/device/keting-AC-23343313_zhongzhijiaodu-1986/datasetting` | 双向 | datasetting | 终止角度同步（retained） |
| `iot/device/keting-AC-23343313_huanxingshijian-7645/datasetting` | 双向 | datasetting | 唤醒时间同步（retained） |
| `iot/device/keting-AC-23343313-heartbeat/heartbeat` | 设备→服务端 | heartbeat | 心跳上报（retain 恒 false，低功耗设备唯一离线判定信号源） |

> v1.6.0 起已移除：温度上限/下限 datasetting、外部温度传感器（wdcgq）state/control、控制模式（kongzhimoshi）state。

### 5.2 参数同步机制

参数同步采用 retained 消息实现"最后写入者获胜"：

```
前端修改参数
    │
    ↓
发布到 datasetting 主题（retained=true）
    │
    ↓
AC01 唤醒 → 订阅主题 → 立即收到 retained 消息（2秒等待窗口）
    │
    ↓
AC01 校验参数 → 更新本地值
    │
    ↓
AC01 发布当前值到 datasetting（retained=true）→ 覆盖为设备确认值
    │
    ↓
前端收到 state-update → 显示同步后的值
```

### 5.3 手动指令下发机制

低功耗设备离线时间长，控制指令由服务端以 retained 发布：

```
前端/鸿蒙App 点击开关
    │
    ↓
POST /api/control { cmd: "ON", unitId: "keting-AC-23343313_kg01-6432" }
    │
    ↓
server-control-tcp.js 查找单元所属设备组
    │
    ├─ group.lowPower == true → retained发布（消息保留在broker）
    └─ group.lowPower != true → 普通发布（常在线设备即时接收）
    │
    ↓
AC01 下个唤醒周期订阅 → 立即收到 retained 指令
    │
    ↓
callback 清除 retained + 记录到 g_manualCmd（ON/OFF）
    │
    ↓
步骤9 handleManualCommand() 执行舵机动作
    │
    ↓
发布 kg01 state（retained）→ 服务端更新 devices.json → 前端显示开关状态
```

---

## 六、工作流程

### 6.1 唤醒周期主流程

`setup()` 函数是每次 DeepSleep 唤醒后的完整执行周期（[L521-L620](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L521-L620)）：

```
唤醒执行 setup()
    │
    ├─ 1. restoreFromRtc()  从RTC恢复参数与控制状态
    ├─ 2. buildTopics()     构建MQTT主题字符串
    │
    ├─ 3. connectWifi()     连接WiFi（50次×200ms=10秒超时）
    │      └─ 失败 → goto enterSleep
    │
    ├─ 4. checkHttpOta()    ★ HTTP OTA自动升级检查
    │      └─ 发现新版本 → 下载升级 → 自动重启（流程终止）
    │      └─ 无更新/不可达 → 继续
    │
    ├─ 5. connectMqtt()     连接MQTT并订阅所有主题
    │      └─ 失败 → closeWifi() → goto enterSleep
    │
    ├─ 6. processMqttMessages(2000)  等待2秒接收retained参数+手动指令
    ├─ 7. publishAllParams()  发布当前参数（retained）同步前端
    ├─ 7.5 发布心跳（3次重试）  服务端离线判定信号源（retain=false）
    ├─ 8. 发布 kg01 当前状态（3次重试，retained）  前端显示开关状态
    │
    ├─ 9. 手动指令执行
    │      └─ g_manualCmd == ON/OFF → handleManualCommand()
    │      └─ 无指令 → 仅打印当前状态，不动作
    │
    ├─ 10. saveToRtc(manualState)  保存参数与控制状态到RTC
    │
    ├─ 11. if(g_otaMode) → enterOtaMode()  ★ MQTT触发的OTA窗口
    │       └─ 上传完成 → 自动重启 / 超时 → 继续
    │
    ├─ 12. closeWifi()     关闭WiFi进入低功耗
    │
    └─ 13. ESP.deepSleep() 根据唤醒时间进入DeepSleep
```

### 6.2 舵机动作函数

`servoAction()` 支持正向和反向运动（[L386-L408](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L386-L408)）：

```
attach(GPIO5)
    │
    ├─ write(起始角度) → delay(500ms)  到达起点
    │
    ├─ for 循环逐步 ±1° → delay(15ms)  平滑运动
    │
    ├─ delay(500ms)  到达终点
    │
    └─ detach()  释放PWM降低功耗
```

手动 ON/OFF 均调用 `servoAction(startAngle, endAngle)` 后再调用 `servoAction(endAngle, startAngle)` 回到起始角度（完整往返）。

### 6.3 完整运行时序示例

以唤醒时间 5 分钟、起始角 30°、终止角 90° 为例：

**手动控制时序**：

```
T=0min    唤醒 → 收到retained "ON" → 清除retained → 舵机往返(30°→90°→30°) → 状态=ON → 发布kg01=ON → 休眠
T=5min    唤醒 → 无新指令 → 心跳+状态ON上报 → 打印"当前状态: ON" → 休眠
T=10min   唤醒 → 收到retained "OFF" → 清除retained → 舵机往返(30°→90°→30°) → 状态=OFF → 发布kg01=OFF → 休眠
T=15min   唤醒 → 前端发送QUERY → 立即上报kg01=OFF → 休眠
T=20min   唤醒 → 收到retained "ON" → 舵机往返 → 状态=ON → 发布kg01=ON → 休眠
```

**HTTP OTA 升级**：

```
T=0min    唤醒 → 检查固件版本...服务器版本1.6.0，本地版本1.5.x → 下载升级 → 自动重启
T=0min    唤醒 → 检查固件版本...服务器版本1.6.0，本地版本1.6.0 → 已是最新 → 正常收发指令 → 休眠
```

---

## 七、参数说明

### 7.1 默认参数

| 参数 | 默认值 | 来源 | 说明 |
| --- | --- | --- | --- |
| 起始角度 | 30° | devices.json | 舵机运动起点 |
| 终止角度 | 90° | devices.json | 舵机运动终点 |
| 唤醒时间 | 5 分钟 | devices.json | DeepSleep 周期 |
| 控制状态 | OFF | RTC 默认 | 首次上电默认关闭，之后 RTC 持久化 |
| 固件版本 | 1.6.0 | 代码常量 | FW_VERSION，与服务端 version 文件同步 |

> 温度上限/下限（30.0/23.0）已随 v1.6.0 移除。

### 7.2 网络配置

| 配置项 | 值 | 说明 |
| --- | --- | --- |
| WiFi SSID | <WIFI-SID> | 家庭 WiFi |
| MQTT Broker | <your-IP>:1883 | EMQX 服务器 |
| MQTT 用户名 | <your-user-ID> | 认证用户 |
| MQTT 密码 | <your-Password> | 认证密码 |
| OTA 服务 | <your-IP>:3002 | .env 的 SERVER_IP + CONTROL_SERVICE_PORT |

### 7.3 超时参数

| 超时项 | 值 | 代码位置 | 说明 |
| --- | --- | --- | --- |
| WiFi 连接 | 10 秒（50×200ms） | [L184-L199](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L184-L199) | 冷启动连接WiFi+DHCP |
| MQTT 连接 | 4.5 秒（15×300ms） | [L420-L441](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L420-L441) | 超时跳过本周期 |
| 参数接收 | 2 秒 | [L548-L550](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L548-L550) | 等待 retained 参数/指令 |
| OTA 窗口 | 3 分钟 | [L455-L500](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L455-L500) | 方式二保持唤醒超时 |

> v1.6.0 起已移除温度响应超时（5 秒 QUERY 等待），设备不再测温。

---

## 八、依赖与部署

### 8.1 公共依赖库

| 库名 | 用途 | 安装方式 |
| --- | --- | --- |
| ESP8266WiFi | WiFi 通信 | ESP8266 Arduino Core 自带 |
| PubSubClient | MQTT 客户端 | Arduino 库管理器搜索 "PubSubClient" |
| Servo | 舵机 PWM 控制 | ESP8266 Arduino Core 自带 |
| ArduinoOTA | 方式二 OTA（IDE网络端口上传） | ESP8266 Arduino Core 自带 |
| ESP8266HTTPClient | HTTP GET 版本检查 | ESP8266 Arduino Core 自带 |
| ESP8266httpUpdate | HTTP 下载固件+写入Flash | ESP8266 Arduino Core 自带 |

### 8.2 烧录配置

| 项目 | 值 |
| --- | --- |
| 开发板 | NodeMCU 1.0 (ESP-12E Module) 或 Generic ESP8266 Module |
| Flash Size | 4M (1M SPIFFS) |
| CPU Frequency | 80 MHz |
| Upload Speed | 115200 |

### 8.3 部署步骤

**首次部署（USB 烧录）**：

1. 用杜邦线连接 GPIO16 ↔ RST
2. 舵机信号线接 GPIO5，独立 5V 供电，共地
3. Arduino IDE 安装依赖库
4. 选择开发板，编译烧录（USB）
5. 确认 devices.json 已包含 AC01（含 `lowPower: true`）与相应单元定义
6. 启动 EMQX、server-status-ws.js、server-control-tcp.js 服务
7. 上电后通过串口监视器（115200 波特率）观察运行日志

**后续升级（HTTP OTA，无需 USB）**：

1. Arduino IDE → 项目 → 导出已编译的二进制文件
2. bin 复制为 `OTA/firmware/keting-AC-23343313/firmware.bin`
3. 递增同目录 `version` 文件内容
4. 同步修改 .ino 代码中的 `FW_VERSION`
5. 重启 Node 服务
6. 设备最迟下个唤醒周期自动升级

---

## 九、故障排查

| 问题现象 | 排查步骤 |
| --- | --- |
| 设备不唤醒 | 检查 GPIO16 是否已杜邦线连接 RST |
| WiFi 连接失败 | 确认 SSID/密码正确；检查信号强度；冷启动需 5-10 秒 |
| MQTT 连接失败 | 确认 EMQX 服务运行；检查用户名密码；确认 1883 端口可达 |
| 舵机不动作 | 确认独立 5V 供电；检查信号线接 GPIO5；确认 GND 共地 |
| 舵机抖动/复位 | 舵机电流过大导致电压跌落，必须独立供电 |
| 前端参数不同步 | 检查 datasetting 主题是否 retained；确认 server-status-ws.js 订阅了 datasetting |
| DeepSleep 后参数丢失 | 正常现象（断电）；DeepSleep 重启不会丢失，检查 magic 值是否匹配 |
| 点击开关设备无反应 | AC01 是 DeepSleep 设备，最迟一个唤醒周期（默认5分钟）后才执行指令并更新状态 |
| 手动指令重复执行 | ON/OFF 处理前应立即清除 retained；检查 callback 中 `publish("", true)` 是否执行 |
| 前端开关状态不更新 | 检查 `.../kg01-6432/state` 的 retained 消息是否为 ON/OFF；确认设备心跳已上报（在线）
| HTTP OTA 不触发 | 确认 version 文件内容 > 代码中的 FW_VERSION；确认 Node 服务运行且端口可达 |
| OTA 升级后参数丢失 | 断电重启 RTC 丢失为正常；DeepSleep 重启 RTC 保留，检查 RTC_MAGIC 是否匹配 |
| 升级后无限重启 | 新固件有致命bug；删除服务端 bin 文件让设备跳过升级；或 USB 烧录旧固件 |

---

## 十、与项目其他组件的关系

### 10.1 设备定义

AC01 设备定义位于 [devices.json](file:///d:/.openclaw/workspace/iot-web-ai/v/devices.json#L386-L428)，包含 `lowPower: true` 标记和 5 个设备单元：1 个 control（kg01）+ 3 个 data（参数）+ 1 个 heartbeat。

```json
{
  "AC01": {
    "name": "AC01",
    "displayName": "空调一",
    "id": "keting-AC-23343313",
    "location": "客厅",
    "lowPower": true,
    "// v1.6.0 已删除单元": "wenduxiaxian/wendushangxian/wdcgq(温度传感器)/kongzhimoshi(控制模式)",
    "units": [
      { "id": "keting-AC-23343313_kg01-6432", "name": "kg01", "status": "OFF", "type": "control" },
      { "id": "keting-AC-23343313_qishijiaodu-9064", "name": "起始角度", "status": "0", "type": "data" },
      { "id": "keting-AC-23343313_zhongzhijiaodu-1986", "name": "终止角度", "status": "180", "type": "data" },
      { "id": "keting-AC-23343313_huanxingshijian-7645", "name": "唤醒时间", "status": "5", "type": "data" },
      { "id": "keting-AC-23343313-heartbeat", "name": "心跳", "status": "1", "type": "heartbeat" }
    ]
  }
}
```

### 10.2 跨设备依赖

v1.6.0 起 AC01 **不再依赖任何外部设备**：

- ❌ 不再订阅 wdj 温度传感器（`...wdcgq-8684/state`）获取温度
- ❌ 不再向 wdj 发送 QUERY 温度查询指令
- ✅ 温度传感器单元已从 devices.json 中删除，固件中也已移除全部相关定义

### 10.3 服务端配合

| 服务 | 配合点 |
| --- | --- |
| EMQX | 消息中转，retained 消息存储（参数 + 手动指令） |
| server-status-ws.js | 订阅 `iot/device/+/state` 和 `iot/device/+/datasetting`，推送前端 |
| server-control-tcp.js | 转发前端控制指令到 `iot/device/{unitId}/control`；按 `lowPower` 标记决定 retain；挂载 OTA 路由 |
| OTA/ota-routes.js | 提供 `GET /ota/:unitId/version` 和 `GET /ota/:unitId/firmware.bin` 接口 |
| 前端 index.html | 显示参数、修改 datasetting、点击空调一开关发送 ON/OFF |

### 10.4 服务端关键改动

| 文件 | 改动 | 说明 |
| --- | --- | --- |
| [server-control-tcp.js](file:///d:/.openclaw/workspace/iot-web-ai/v/server-control-tcp.js) | `sendMqttControl` 带 `retain` 参数 | 低功耗设备 retained 发布 |
| [devices.json L386](file:///d:/.openclaw/workspace/iot-web-ai/v/devices.json#L386-L428) | AC01 设 `"lowPower": true` + 5 个单元 | 控制指令 retained；删除了控制模式、温度单元 |
| [index.html](file:///d:/.openclaw/workspace/iot-web-ai/v/index.html) | 空调一卡片开关 | 发送 ON/OFF 指令，显示 kg01 状态 |

---

**文档版本**: v1.3
**生成日期**: 2026-12-03
**适用程序**: [ESP12_IoT_AC01.ino](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino) (FW_VERSION 1.6.0)
**变更记录**:
- v1.0 (2026-08-27): 初始版本，自动温控 + DeepSleep
- v1.1 (2026-08-31): 新增手动控制(ON/OFF/AUTO)、双模式OTA、retained指令机制、lowPower标记
- v1.2 (2026-09-02): 新增"控制模式"数据单元与手动/自动模式上报；手动ON/OFF改为完整往返动作；前端/鸿蒙App"恢复自动"按钮联动；心跳阶段同步上报模式
- v1.3 (2026-12-03): **固件 1.6.0 删除温度相关全部功能**——移除温度传感器联动、温度上限/下限参数、滞回自动温控、控制模式单元与"恢复自动"逻辑；完全改为手动控制；RTC 结构删除温度/触发字段并递增 magic 至 0xAC01AC03；同步更新模块划分、主题清单、主流程与故障排查