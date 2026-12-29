# ESP8266_IoT_wdj 设计与开发说明文档

> ESP01S 电子温度计 wdj —— 基于 DS18B20 温度传感器与 MQTT 的定时温度上报设备

---

## 一、系统概述

### 1.1 设计目标

使用 ESP01S（ESP8266）芯片驱动 DS18B20 数字温度传感器，按可配置的发送间隔定时采集温度，通过 MQTT 协议上报至 IoT 智能控制系统，供前端页面实时显示及供其他设备（如 AC01 空调控制器）远程查询。

### 1.2 系统架构

```
┌─────────────────────────────────────────────────────────────────────────┐
│                        wdj 温度计系统架构                               │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│  ┌───────────────┐  OneWire总线   ┌──────────────┐                     │
│  │   DS18B20     │ ←───────────→ │   ESP01S     │                     │
│  │  温度传感器   │    GPIO02     │  (ESP8266)   │                     │
│  └───────────────┘               └──────┬───────┘                     │
│                                         │ WiFi                        │
│                                         ↓                             │
│  ┌──────────────────────────────────────────────────────────────┐      │
│  │                     EMQX MQTT 服务器                        │      │
│  │                      <your-IP>:1883                      │      │
│  └──────┬───────────────────────────────────────────┬──────────┘      │
│         │ state主题（温度上报）                      │ datasetting主题 │
│         ↓                                          ↑   （间隔同步）    │
│  ┌──────────────────┐                    ┌─────────┴──────────┐       │
│  │server-status-ws  │  WebSocket推送     │  前端 index.html    │       │
│  │ 订阅+/state       │──────────────────→│  显示温度/修改间隔  │       │
│  └──────────────────┘                    └────────────────────┘       │
│         ↑                                                              │
│         │ control主题（QUERY查询）                                    │
│         │                                                              │
│  ┌──────┴───────────┐                                                 │
│  │server-control-tcp │  转发前端QUERY指令                             │
│  │ /api/control-slot │                                                 │
│  └──────────────────┘                                                 │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

### 1.3 核心特性

| 特性 | 说明 |
| --- | --- |
| 定时温度上报 | 按发送间隔（分钟）自动采集 DS18B20 温度并发布到 MQTT state 主题 |
| 发送间隔可配置 | 前端通过 datasetting 主题修改间隔，设备实时生效并回发确认 |
| 按需查询响应 | 收到 QUERY 指令立即读取并上报当前温度，无需等待定时周期 |
| OTA 远程升级 | 支持 ArduinoOTA 无线固件更新，无需物理连接 |
| 数值类型保留 | 温度以数字字符串发布（如"25.3"），服务端 JSON.parse 保留 number 类型 |

---

## 二、硬件设计

### 2.1 元件清单

| 元件 | 型号/规格 | 用途 |
| --- | --- | --- |
| 主控 | ESP-01S（ESP8266） | WiFi 通信 + 传感器驱动 |
| 温度传感器 | DS18B20 | 数字温度采集，精度 ±0.5°C |
| 上拉电阻 | 4.7kΩ | OneWire 总线数据线上拉至 3.3V |
| 杜邦线 | 若干 | 电路连接 |

### 2.2 引脚分配

| ESP-01S 引脚 | 连接对象 | 功能 |
| --- | --- | --- |
| GPIO02 | DS18B20 数据引脚（DQ） | OneWire 总线数据线 |
| 3V3 | DS18B20 VCC + 4.7kΩ 上拉电阻端 | 传感器供电 |
| GND | DS18B20 GND | 公共地 |

### 2.3 接线图

```
   ESP-01S                DS18B20
   ┌──────┐              ┌──────┐
   │ 3V3  ├──────────────┤ VCC  │
   │      │          ┌───┤ DQ   │
   │ GPIO2├──┬───────┘   │      │
   │      │  │           │      │
   │ GND  ├──┤           │ GND  │
   └──────┘  │           └──────┘
             │
            4.7kΩ
             │
   3V3 ──────┘
```

> **关键**：4.7kΩ 上拉电阻连接在 GPIO02 与 3.3V 之间。GPIO02 为 ESP8266 启动引导引脚，上拉电阻同时满足启动要求和 OneWire 总线要求。

### 2.4 供电要求

| 供电方式 | 电压 | 说明 |
| --- | --- | --- |
| ESP-01S VCC | 3.3V | 稳定 3.3V 供电 |
| DS18B20 VCC | 3.3V | 与 ESP-01S 共供电 |
| 共地 | - | ESP-01S GND 与 DS18B20 GND 必须连接 |

DS18B20 工作电压范围为 3.0V-5.5V，3.3V 直接驱动即可。总电流消耗约 1.5mA（DS18B20 转换时），ESP-01S WiFi 发射约 80mA，无需额外供电。

---

## 三、软件设计

### 3.1 模块划分

程序按功能分为以下模块（见 [ESP8266_IoT_wdj.ino](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino)）：

| 模块 | 代码位置 | 职责 |
| --- | --- | --- |
| 头文件与配置区 | [L1-L39](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L1-L39) | 依赖库引入、WiFi/MQTT/设备ID/引脚/参数定义 |
| WiFi 连接 | [L41-L59](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L41-L59) | 连接 WiFi 并打印 IP 地址 |
| 主题构建 | [L61-L66](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L61-L66) | 运行时拼接 MQTT 主题字符串 |
| 间隔发布 | [L68-L76](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L68-L76) | 发布发送间隔到 datasetting 主题 |
| 温度采集与上报 | [L78-L94](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L78-L94) | 读取 DS18B20 温度并发布到 state 主题 |
| MQTT 重连 | [L96-L124](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L96-L124) | 断线重连、订阅主题、初始化时间隔上报 |
| MQTT 回调 | [L126-L166](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L126-L166) | 处理 datasetting 间隔更新与 control QUERY 指令 |
| setup 初始化 | [L168-L229](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L168-L229) | 串口/传感器/WiFi/MQTT/OTA 初始化 |
| loop 主循环 | [L231-L248](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L231-L248) | OTA 处理、MQTT 保活、定时温度上报 |

### 3.2 DS18B20 温度采集流程

温度采集通过 OneWire 总线与 DallasTemperature 库实现（[L78-L94](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L78-L94)）：

```
publishTemperature() 调用
    │
    ├─ sensors.requestTemperatures()  触发总线温度转换（阻塞约750ms）
    │
    ├─ sensors.getTempCByIndex(0)     读取第一个DS18B20的温度值
    │
    ├─ 有效性校验
    │   ├─ DEVICE_DISCONNECTED_C (-127) → 传感器断开，跳过上报
    │   ├─ tempC < -50                     → 异常低温，跳过上报
    │   └─ tempC > 125                     → 异常高温，跳过上报
    │
    └─ 格式化发布
        └─ String(tempC, 1)  保留1位小数（如25.3）
        └─ client.publish(topicState, "25.3")
```

**设计要点**：
- 使用 `getTempCByIndex(0)` 读取总线上第一个传感器，无需知道设备 ROM 地址
- `requestTemperatures()` 默认 12 位精度，转换时间约 750ms，阻塞等待
- 温度值保留 1 位小数（精度 0.1°C），以纯数字字符串发布，服务端 `JSON.parse` 解析为 `number` 类型

### 3.3 发送间隔同步机制

发送间隔（data 类型单元）通过 datasetting 主题实现前端与设备双向同步（[L68-L76](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L68-L76)、[L138-L156](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L138-L156)）：

```
┌─────────────────────────────────────────────────────────────┐
│                  发送间隔同步流程                            │
├─────────────────────────────────────────────────────────────┤
│                                                             │
│  场景1: 设备初始化                                           │
│  ─────────────────                                         │
│  setup() → reconnect() → publishInterval()                 │
│  设备主动发布当前间隔值 → 服务端更新 → 前端显示              │
│                                                             │
│  场景2: 前端修改间隔                                         │
│  ─────────────────                                         │
│  前端修改 → server-control-tcp → MQTT datasetting           │
│  → 设备callback收到 → 校验(1~1440) → 更新sendInterval       │
│  → publishInterval()回发确认 → 服务端更新 → 前端显示同步     │
│                                                             │
└─────────────────────────────────────────────────────────────┘
```

**回发确认的作用**：设备收到新间隔并生效后，主动发布当前值回 MQTT。`server-status-ws.js` 订阅 `iot/device/+/datasetting` 后更新 devices.json 并推送前端，确保三方（前端/devices.json/设备内存）数据一致。

**防重复回发**：`changed` 标志判断新旧值是否不同，相同则不回发，避免循环。

### 3.4 QUERY 查询响应

温度传感器作为 state 类型只读设备，支持 QUERY 指令按需查询（[L158-L165](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L158-L165)）：

```
其他设备（如AC01）或前端
    │
    ↓
发布 QUERY 到 iot/device/{wdcgq}/control
    │
    ↓
wdj callback 收到 QUERY
    │
    ↓
立即调用 publishTemperature()
    │
    ↓
发布温度到 iot/device/{wdcgq}/state
    │
    ↓
查询方订阅 state 主题 → 获取温度
```

### 3.5 参数校验规则

| 参数 | 有效范围 | 越界处理 | 代码位置 |
| --- | --- | --- | --- |
| 发送间隔 | 1 ≤ v ≤ 1440（分钟） | 忽略，保持原值 | [L141](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L141) |
| 温度值 | -50 < v < 125（°C） | 跳过上报 | [L83](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L83) |

---

## 四、MQTT 主题设计

### 4.1 主题清单

| 主题 | 方向 | 类型 | 用途 |
| --- | --- | --- | --- |
| `iot/device/keting-wdj-46716033_wdcgq-8684/control` | 服务端→设备 | control | 接收 QUERY 查询指令 |
| `iot/device/keting-wdj-46716033_wdcgq-8684/state` | 设备→服务端 | state | 发布温度值（如"25.3"） |
| `iot/device/keting-wdj-46716033_fasongjiange-6920/datasetting` | 双向 | datasetting | 发送间隔同步 |

### 4.2 消息格式

| 主题 | 消息内容 | 数据类型 | 示例 |
| --- | --- | --- | --- |
| control | QUERY | string | `QUERY` |
| state | 温度值（1位小数） | number（JSON解析后） | `25.3` |
| datasetting | 间隔值（分钟整数） | number（JSON解析后） | `30` |

**重要**：state 主题发布纯数字字符串（如 `25.3`），不加引号。`server-status-ws.js` 使用 `JSON.parse` 解析后会得到 `number` 类型，前端正确显示数值。

### 4.3 订阅与发布关系

```
wdj 设备
├─ 订阅 iot/device/{wdcgq}/control       ← 接收 QUERY
├─ 订阅 iot/device/{fasongjiange}/datasetting  ← 接收间隔修改
├─ 发布 iot/device/{wdcgq}/state         → 上报温度
└─ 发布 iot/device/{fasongjiange}/datasetting  → 回发间隔确认
```

---

## 五、工作流程

### 5.1 启动初始化流程

`setup()` 函数负责设备上电后的完整初始化（[L168-L229](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L168-L229)）：

```
上电
  │
  ├─ Serial.begin(115200)         初始化串口
  │
  ├─ sensors.begin()              初始化DS18B20
  │
  ├─ setupWiFi()                  连接WiFi（阻塞直到成功）
  │
  ├─ buildTopics()                构建MQTT主题字符串
  │
  ├─ client.setServer()           配置MQTT服务器
  ├─ client.setCallback()         设置消息回调
  │
  ├─ reconnect()                  首次MQTT连接
  │   ├─ subscribe(control)       订阅控制主题
  │   ├─ subscribe(datasetting)   订阅间隔主题
  │   └─ publishInterval()        发布当前间隔值
  │
  ├─ ArduinoOTA配置                设置OTA主机名"wdj"
  ├─ MDNS.begin("esp8266")        初始化mDNS
  ├─ ArduinoOTA.begin()           启动OTA服务
  │
  └─ publishTemperature()         上电立即上报一次温度
```

### 5.2 主循环流程

`loop()` 函数持续运行（[L231-L248](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L231-L248)）：

```
loop() 循环执行
    │
    ├─ ArduinoOTA.handle()        处理OTA请求
    │
    ├─ 检查MQTT连接
    │   └─ 断线 → reconnect()    自动重连
    │
    ├─ client.loop()              处理MQTT消息（回调）
    │
    └─ 定时温度上报检查
        ├─ 计算 intervalMs = sendInterval × 60000
        ├─ millis() - lastPublish >= intervalMs ?
        │   ├─ 是 → publishTemperature() → 更新 lastPublish
        │   └─ 否 → 跳过
        └─ 循环
```

### 5.3 MQTT 重连机制

`reconnect()` 在 MQTT 断线时自动重连（[L96-L124](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino#L96-L124)）：

```
reconnect()
    │
    └─ while (!client.connected())
        ├─ 生成随机 clientId
        ├─ client.connect(clientId, user, password)
        │   ├─ 成功
        │   │   ├─ subscribe(control)       重新订阅控制主题
        │   │   ├─ subscribe(datasetting)   重新订阅间隔主题
        │   │   └─ publishInterval()        重新发布间隔值
        │   └─ 失败
        │       └─ delay(5000)              5秒后重试
        └─ 循环
```

**设计要点**：MQTT 断线重连后会丢失之前的订阅关系，因此在 `reconnect()` 中必须重新订阅所有主题，并重新发布间隔值确保同步。

### 5.4 完整运行时序示例

以发送间隔 30 分钟为例：

```
T=0s      上电 → WiFi连接 → MQTT连接 → 订阅主题 → 发布间隔30 → 上报温度25.3°C
T=0s+     loop循环运行 → OTA监听 → MQTT保活
T=30min   定时触发 → 上报温度25.5°C
T=35min   前端修改间隔为15 → callback收到 → 更新sendInterval=15 → 回发确认15
T=50min   定时触发（距上次15分钟） → 上报温度25.8°C
T=52min   AC01发送QUERY → callback收到 → 立即上报温度25.7°C
T=65min   定时触发 → 上报温度26.0°C
```

---

## 六、参数说明

### 6.1 设备标识

| 参数 | 值 | 说明 |
| --- | --- | --- |
| 设备组名称 | wdj | devices.json 中的 key |
| 显示名称 | 温度计 | 前端显示 |
| 设备组 ID | keting-wdj-46716033 | 位置+名称+随机数 |
| 位置 | 客厅 | 物理位置 |
| 温度传感器单元 ID | keting-wdj-46716033_wdcgq-8684 | state 类型 |
| 发送间隔单元 ID | keting-wdj-46716033_fasongjiange-6920 | data 类型 |

### 6.2 默认参数

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| 发送间隔 | 30 分钟 | 与 devices.json 中 status 字段一致 |
| 温度精度 | 1 位小数 | String(tempC, 1) 格式化 |
| 波特率 | 115200 | 串口调试波特率 |
| OTA 主机名 | wdj | mDNS/OTA 识别名 |

### 6.3 网络配置

| 配置项 | 值 |
| --- | --- |
| WiFi SSID | <your-WIFI> |
| WiFi 密码 | <your-Password> |
| MQTT 服务器 | <your-IP> |
| MQTT 端口 | 1883 |
| MQTT 用户名 | <your-user-ID> |
| MQTT 密码 | <your-Password> |

---

## 七、依赖与部署

### 7.1 公共依赖库

| 库名 | 用途 | 安装方式 |
| --- | --- | --- |
| ESP8266WiFi | WiFi 通信 | ESP8266 Arduino Core 自带 |
| PubSubClient | MQTT 客户端 | Arduino 库管理器搜索 "PubSubClient" |
| ESP8266mDNS | mDNS 服务 | ESP8266 Arduino Core 自带 |
| WiFiUdp | OTA UDP 通信 | ESP8266 Arduino Core 自带 |
| ArduinoOTA | OTA 固件升级 | ESP8266 Arduino Core 自带 |
| OneWire | OneWire 总线协议 | Arduino 库管理器搜索 "OneWire" |
| DallasTemperature | DS18B20 驱动 | Arduino 库管理器搜索 "DallasTemperature" |

> OneWire 和 DallasTemperature 为本项目公共依赖库，需手动安装。

### 7.2 烧录配置

| 项目 | 值 |
| --- | --- |
| 开发板 | Generic ESP8266 Module |
| Flash Size | 512K (no SPIFFS) 或 1M |
| CPU Frequency | 80 MHz |
| Upload Speed | 115200 |
| 烧录方式 | USB-TTL 串口模块（如 CH340/CP2102） |

### 7.3 ESP-01S 烧录接线

ESP-01S 无 USB 接口，需通过 USB-TTL 模块烧录：

```
   USB-TTL          ESP-01S
   ┌──────┐        ┌──────┐
   │ 3V3  ├───────→│ VCC  │
   │ GND  ├───────→│ GND  │
   │ TX   ├───────→│ RX   │
   │ RX   ├───────→│ TX   │
   └──────┘   ┌───→│ GPIO0│  （烧录模式：GPIO0接地）
              │    │      │
   GND ───────┘    └──────┘
```

烧录完成后断开 GPIO0 接地，重新上电即可正常运行。

### 7.4 部署步骤

1. 按 2.3 接线图连接 DS18B20 与 4.7kΩ 上拉电阻
2. 确认 devices.json 已包含 wdj 设备定义
3. 启动 EMQX、server-status-ws.js、server-control-tcp.js 服务
4. Arduino IDE 安装依赖库，选择开发板，编译烧录
5. 上电后通过串口监视器（115200 波特率）观察运行日志
6. 打开前端页面确认温度实时显示

---

## 八、故障排查

| 问题现象 | 排查步骤 |
| --- | --- |
| WiFi 连接失败 | 确认 SSID/密码正确；检查 ESP-01S 天线信号强度；靠近路由器测试 |
| 温度读取为 -127 | DS18B20 接线错误或断开；检查 4.7kΩ 上拉电阻；确认数据线接 GPIO02 |
| 温度读取为 85 | DS18B20 供电不足或转换未完成；检查 VCC 供电；确认 sensors.begin() 已执行 |
| MQTT 连接失败 | 确认 EMQX 服务运行；检查用户名密码；确认 1883 端口可达；检查网络隔离 |
| 前端不显示温度 | 检查 server-status-ws.js 是否订阅 `iot/device/+/state`；确认 devices.json 中单元 type 为 state |
| 前端修改间隔无效 | 检查 datasetting 主题是否正确；确认 server-control-tcp.js 转发了 datasetting 消息 |
| 定时上报不触发 | 检查 sendInterval 值是否被意外修改为 0 或负值；确认 millis() 溢出处理（约 50 天周期） |
| OTA 升级失败 | 确认电脑与设备同一 WiFi；检查 mDNS 是否正常；尝试用 IP 地址直连 |
| 串口乱码 | 波特率不匹配；确认 Serial.begin(115200) 与监视器设置一致 |

---

## 九、与项目其他组件的关系

### 9.1 设备定义

wdj 设备定义位于 [devices.json](file:///d:/.openclaw/workspace/iot-web-ai/v11/devices.json)，包含 2 个设备单元：1 个 state（温度传感器）+ 1 个 data（发送间隔）。

### 9.2 被其他设备依赖

wdj 是 AC01 空调控制器（[ESP12_IoT_AC01.ino](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino)）的温度数据来源：

- AC01 订阅 wdj 的 `state` 主题获取温度
- AC01 向 wdj 的 `control` 主题发送 `QUERY` 指令触发温度上报
- wdj 必须在线且正确响应 QUERY，AC01 才能执行温控逻辑

### 9.3 服务端配合

| 服务 | 配合点 |
| --- | --- |
| EMQX | 消息中转，state 主题存储最后消息 |
| server-status-ws.js | 订阅 `iot/device/+/state`，解析温度值为 number 类型，WebSocket 推送前端 |
| server-control-tcp.js | 转发前端 QUERY 指令到 `iot/device/{unitId}/control` |
| 前端 index.html | 显示温度值、修改发送间隔、点击查询状态 |

### 9.4 数据流转全链路

```
DS18B20传感器
    │
    ↓ OneWire总线
ESP-01S (wdj)
    │
    ↓ MQTT publish (state主题)
EMQX (<your-IP>:1883)
    │
    ├─→ server-status-ws.js (订阅+/state)
    │       │
    │       ↓ WebSocket推送
    │   前端 index.html (显示温度)
    │
    └─→ AC01 (订阅wdj/state)
            │
            ↓ 滞回判断
        舵机驱动 (GPIO5)
```

---

**文档版本**: v1.0
**生成日期**: 2026-08-27
**适用程序**: [ESP8266_IoT_wdj.ino](file:///d:/.openclaw/workspace/ESP/ESP8266_IoT_wdj/ESP8266_IoT_wdj.ino)
