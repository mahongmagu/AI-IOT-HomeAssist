# AI-IOT-HomeAssist

AI-IOT-HomeAssist 是基于 AI 控制的智能控制系统，可广泛应用于 IoT、智能家居控制等场景。依托后端 AI 智能体（Ollama LLM + 规则引擎兜底），实现自然语言 / 语音指令控制设备、定时任务、场景自动化，支持 H5、鸿蒙、Android 多端客户端与 ESP8266/ESP32 固件设备接入。

- 服务端：Node.js（Express + MQTT + WebSocket），EMQX 作为 MQTT Broker
- AI 推理：Ollama（默认模型 `qwen2.5:1.5b`，`AI_MODEL` 可配），所有 LLM 输出经服务端规则校验兜底
- 客户端：H5 前端、鸿蒙 App（ArkTS，全功能版 / lite 版）、Android App（Kotlin + Compose）
- 语音入口：小爱音箱（经 Home Assistant + 自定义 API 集成）
- 设备端：ESP8266/ESP32 Arduino 固件（含低功耗 DeepSleep、常驻在线、自动控制等类型）

---

## 一、目录结构

```
AI-IOT-HomeAssist/
├── iot-web-ai/                    # 服务端及 H5 前端
│   └── v/                         # 当前版本（历史版本 v8~v11 为快照备份）
│       ├── server-control-tcp.js  # 控制服务（AI 解析、定时任务、OTA、场景引擎）
│       ├── server-status-ws.js    # 状态服务（WebSocket 实时推送、离线检测）
│       ├── server-config.js       # 配置服务（设备 CRUD、静态资源、场景 CRUD）
│       ├── server-auto.js         # 场景自动化引擎
│       ├── data-manager.js        # devices.json 数据管理
│       ├── auth.js                # 统一认证模块（MQTT 凭据、Token、中间件）
│       ├── index.html             # H5 控制前端
│       ├── config.html            # H5 设备管理前端
│       ├── devices.json           # 设备定义数据
│       ├── OTA/                   # 各设备固件存放目录（HTTP OTA 自动升级）
│       └── docs/                  # 部署、架构、API、场景、离线检测等文档
├── HarmonyOS-ArkTS/               # 华为鸿蒙手机端 App
│   ├── v/                         # 全版本 App「AI智家」（含设备/单元管理、场景自动化、拖动排序）
│   └── lite-v/                    # lite 版 App「智家」（不含设备管理功能）
├── Android/
│   └── lite-v-android/            # Android App（Kotlin + Jetpack Compose，对齐 lite 版功能）
├── ESP/                           # ESP8266/ESP32 设备控制固件（Arduino）
├── xiaoai/                        # 小爱音箱集成文档（Home Assistant + 自定义 API）
└── Mobile App.mp4                 # 移动端 App 演示视频
```

> 每个模块目录下的 `docs/` 目录有相关文档（ESP 固件文档在对应固件代码目录下）。

---

## 二、系统架构

```
 H5 前端 / 鸿蒙 App / Android App        ESP 设备（AC01/wdj/ktd/sdj/yugang...）
        │ HTTP / WebSocket                       │ MQTT
        ↓                                       ↓
 ┌─────────────────────────────────────────────────────┐
 │                 服务端 (Node.js)                     │
 │   配置服务 server-config.js      端口 3001            │
 │   控制服务 server-control-tcp.js 端口 3002（含 OTA）   │
 │   状态服务 server-status-ws.js   端口 8090（WebSocket）│
 │   统一认证 auth.js + 场景引擎 server-auto.js          │
 └──────────────────────┬──────────────────────────────┘
                        │ MQTT (TCP 1883 / WS 8083)
                        ↓
              EMQX MQTT Broker
   主题: iot/device/{unitId}/control | state | datasetting
        | textsetting | mode | heartbeat
```

详细架构与功能说明见：[IoT智能控制系统架构及功能.md](./iot-web-ai/v/docs/IoT智能控制系统架构及功能.md)

### 核心能力

| 能力 | 说明 |
| --- | --- |
| 设备管理 | 设备组 / 设备单元 CRUD，四种单元类型（control 控制 / state 状态 / data 数据 / text 文本），自动 ID 生成（支持中文转拼音），自定义图标 |
| 设备控制 | ON/OFF/QUERY/AUTO/MANUAL/OTA 指令，手动/自动模式切换（modeCapable + mode 真值以设备端上报为准） |
| 实时状态 | WebSocket 实时推送，状态值类型保留（JSON.parse），设备状态即时同步 |
| 离线检测 | V12 起全设备统一以 heartbeat 心跳为唯一离线信号源，低功耗设备按唤醒周期倍率（默认 3 倍）判定 |
| 低功耗设备 | lowPower 标记 + DeepSleep 定时唤醒，控制指令 retained 发布，唤醒后接收并清除 |
| 定时任务 | 一次性 / 每天 / 每周 / 间隔任务，支持启用禁用，服务端持久化（schedules.json） |
| 场景自动化 | "条件（AND/OR 链式组合，6 种操作符）满足时执行动作"的自动化规则，支持手动触发 + 自动评估 |
| AI 自然语言控制 | "打开电视"、"每周 135 早 9 点珊瑚缸供氧" 等自然语言即时控制与定时任务创建，LLM + 规则双通道解析 |
| OTA 自动升级 | 每设备独立固件目录（OTA/{设备组ID}/firmware.bin + version），HTTP 版本检查自动下载升级 |
| 统一认证 | auth.js 集中管理 MQTT 凭据、Token 签发与认证中间件，三服务共享 |

---

## 三、安装部署

### 1. 服务端（iot-web-ai/v）

详细步骤见：[IoT智能控制系统服务启动文档.md](./iot-web-ai/v/docs/IoT智能控制系统服务启动文档.md)

```bash
cd iot-web-ai/v
npm install

# 配置环境变量
cp .env.example .env
# 编辑 .env：MQTT_INTERNAL_SERVER / MQTT_USERNAME / MQTT_PASSWORD /
#          CONFIG_SERVICE_PORT(3001) / CONTROL_SERVICE_PORT(3002) / WS_PORT(8090)

# 开发模式（concurrently 同时启动三服务）
npm run home-assistant-AI

# 生产模式（PM2）
pm2 start ecosystem.config.js    # AI-CTL-server / AI-STA-server / AI-CFG-server
```

依赖服务：MQTT Broker（EMQX，TCP 1883 / WS 8083）、Ollama AI 推理服务（可选，默认 `qwen2.5:1.5b`）。

### 2. 鸿蒙 App

- 全功能版「AI智家」：DevEco Studio 打开 `HarmonyOS-ArkTS/v` 编译安装（含设备管理、单元管理、场景自动化）
- lite 版「智家」：DevEco Studio 打开 `HarmonyOS-ArkTS/lite-v` 编译安装（不含设备管理功能）
- App 内配置服务器地址 + 控制服务端口（3002）即可连接，其余端口连接后自动发现

### 3. Android App

Android Studio 打开 `Android/lite-v-android`，`gradlew assembleDebug` 构建 APK 安装。技术栈：Kotlin + Jetpack Compose（Material 3），最低 Android 8.0（API 26）。

### 4. ESP 固件

Arduino IDE / arduino-cli 编译烧录（需安装 ESP8266WiFi、PubSubClient、WiFiManager 库），各固件目录内含设计文档与接线说明。固件 OTA：将 `firmware.bin` + `version` 文件放入服务端 `iot-web-ai/v/OTA/{设备组ID}/` 目录，设备自动检查并升级。

### 5. 小爱音箱语音集成

参照 [小爱音箱 + Home Assistant (HA) + 自定义API 完整集成文档.md](./xiaoai/小爱音箱%20+%20Home%20Assistant%20(HA)%20+%20自定义API%20完整集成文档.md)，通过 HA（Xiaomi MIoT 集成）同步小爱语音文字，经 shell_command 转发到本系统 AI 接口实现语音控制。

---

## 四、简明操作步骤

### 设备管理

1. 浏览器访问设备管理端：`http://<服务器IP>:3001`（端口在 `.env` 的 `CONFIG_SERVICE_PORT` 配置）
2. 输入设备名称（英文）、显示名称（中文）、位置，点击"添加设备组"
3. 点击设备组进入单元定义，输入名称、类型，点击"添加设备单元"

设备单元类型：

| 类型 | 用途 | 示例 |
| --- | --- | --- |
| control 控制型 | 开关设备，状态 ON/OFF | 电视开关、灯 |
| data 数据型 | 接收数值数据 | 温度值、烟雾浓度 |
| state 状态型 | 作为条件参与控制 | 温度超过 30 度打开空调 |
| text 文本型 | 文本编辑 | 天气为晴天时执行动作 |

### 设备控制（H5）

浏览器访问控制端：`http://<服务器IP>:3002`（端口在 `.env` 的 `CONTROL_SERVICE_PORT` 配置）。

- 颜色语义：黑色=全关（OFF）、灰色=离线、绿色=全开（ON）、橘色=部分开启
- 点击设备组左上角开关：整组开关；点击设备组：进入单元级控制
- 长按设备组图标：设置定时任务（以天、周、重复周期或一次性方式自动控制），任务支持启用/禁用、修改、删除

### AI 自然语言控制

在 AI 控制输入框输入自然语言，例如：

- 即时控制："打开电视"、"关闭扫地机"、"打开客厅灯"、"打开电视和灯"
- 定时任务："每天早八点打开鲤鱼喂食"、"每周 135 早 9 点珊瑚缸供氧"、"每周 2、6 上午 10 点打开扫地机"

系统自动识别定时关键词并路由到定时任务解析（LLM 解析失败时规则引擎兜底），支持设备组优先级匹配与多目标定时任务。

### 移动端控制

演示视频：[Mobile App.mp4](./Mobile%20App.mp4)

---

## 五、ESP 固件清单

| 固件目录 | 设备 | 说明 |
| --- | --- | --- |
| `ESP12_IoT_wdj` | 低功耗温度计 | **低功耗设备**。WiFi+DS18B20 + DeepSleep 定时唤醒 + HTTP OTA，远程配置上报间隔（[文档](./ESP/ESP12_IoT_wdj/README.md)） |
| `ESP12-IoT-yugang-s` | 多种传感器和控制单元样例 | **自动控制设备**。温度采集、风扇温控、水泵补水、供氧、喂食、水位检测，手动/自动双模式（FW 1.0.21，[文档](./ESP/ESP12-IoT-yugang-s/自动设备功能实现文档.md)） |
| `ESP12_IoT_AC01` | 手指机器人 AC01 | 低功耗 DeepSleep + 舵机滞回温控，MQTT retained 手动指令，RTC 持久化（[文档](./ESP/ESP12_IoT_AC01/ESP12_IoT_AC01_设计说明文档.md)） |
| ESP8266_IoT_duoji           | 舵机控制                 | 喂食舵机 + 速度参数 |
| `ESP8266_IoT_ktd` | 电器开关 | 继电器开关 + HTTP OTA |
| `ESP8266_IoT_switch_USB-01` | USB 开关 | USB 供电设备开关，三重 OTA 机制 |
| `ESP8266_IoT` | 通用开关示例 | 基础开关固件样例 |
| `ESP32_IoT` | ESP32 通用示例 | ESP32 版基础接入样例 |

---

## 六、相关资源

- 服务端文档：[iot-web-ai/v/docs](./iot-web-ai/v/docs)（架构、部署、AI 解析、定时任务、场景、离线检测、OTA 等）
- 离线检测（V12）：[IoT 智能控制系统 - 设备离线检测功能文档20261012-V12.md](./iot-web-ai/v/docs/IoT%20智能控制系统%20-%20设备离线检测功能文档20261012-V12.md)
- AI 解析与定时任务（V12）：[IoT 智能控制系统 - AI解析及定时任务V12.md](./iot-web-ai/v/docs/IoT%20智能控制系统%20-%20AI解析及定时任务V12.md)
- 场景自动化：[场景自动化模块 — 设计和使用文档.md](./iot-web-ai/v/docs/场景自动化模块%20—%20设计和使用文档.md)
- OTA 架构：[OTA架构与代码实现文档.md](./iot-web-ai/v/OTA/OTA架构与代码实现文档.md)
- 版本变更：[RELEASE_NOTES.md](./RELEASE_NOTES.md)
- ESP 硬件示例视频：https://www.bilibili.com/video/BV1Yk4y197bu/
