# ESP12F IoT 温度传感器

基于 ESP12F (ESP8266) 的低功耗 IoT 温度采集设备，通过 DS18B20 采集温度，WiFi + MQTT 上报数据，支持 GPIO16→RST 定时 DeepSleep 唤醒和远程 OTA 固件升级。

---

## 功能特性

| 功能 | 说明 |
|------|------|
| 温度采集 | DS18B20 数字温度传感器，精度 ±0.5°C |
| 数据传输 | WiFi 连接 + MQTT 协议上报 |
| 低功耗 | GPIO16→RST 定时 DeepSleep，按设定间隔自动唤醒 |
| 远程配置 | MQTT 下发指令修改上报间隔（1~1440 分钟） |
| 远程查询 | MQTT QUERY 指令实时获取温度 |
| OTA 升级 | HTTP 版本检查 + 远程固件下载；Arduino OTA 网络端口升级 |
| 状态上报 | WiFi/传感器/MQTT/IP/温度 综合状态信息 |
| 配置持久化 | EEPROM 存储上报间隔，断电不丢失 |
| 时间记录 | DS3231 RTC（可选）记录唤醒时间日志 |

---

## 硬件接线

### 必需连接

| ESP12F 引脚 | 连接对象 | 说明 |
|-------------|----------|------|
| **GPIO4** | DS18B20 DATA | 温度传感器数据线（需 4.7kΩ 上拉至 3.3V） |
| **GPIO16** | **RST** | DeepSleep 定时唤醒（直连，无需电阻） |
| 3.3V / GND | DS18B20 VCC / GND | 传感器供电 |

### 可选连接

| ESP12F 引脚 | 连接对象 | 说明 |
|-------------|----------|------|
| GPIO2 (SDA) | DS3231 SDA | RTC 时钟模块 I2C 数据（需 4.7kΩ 上拉） |
| GPIO3 (SCL) | DS3231 SCL | RTC 时钟模块 I2C 时钟（需 4.7kΩ 上拉） |

> **注意**：GPIO2 和 GPIO3 同时是 ESP12F 的 Serial1（UART）引脚。DS3231 为可选模块，不连接不影响核心功能，仅无法打印时间日志。

### 接线示意图

```
                    ESP12F
                 ┌──────────┐
    DS18B20      │          │
    ┌──────┐    GPIO4 ───── DATA (4.7kΩ→3.3V)
    │ VCC  ──── 3.3V       │
    │ GND  ──── GND        │
    └──────┘    GPIO16 ──── RST (直连)
                 │          │
    DS3231       │          │
    ┌──────┐    GPIO2(SDA)── SDA
    │ VCC  ──── 3.3V       │
    │ GND  ──── GND     GPIO3(SCL)── SCL
    └──────┘               │
                 └──────────┘
```

---

## 工作流程

```
上电/唤醒 → 读取 EEPROM 配置
    ↓
读取 DS18B20 温度
    ↓
连接 WiFi（超时 15s）
    ↓
检查 HTTP OTA 版本更新
    ↓
连接 MQTT（超时 15s）
    ↓
上报设备状态 → 上报温度数据
    ↓
监听 MQTT 指令 2s（QUERY / OTA / 间隔修改）
    ↓
断开 WiFi → 进入 DeepSleep
    ↓
GPIO16 定时唤醒（间隔 = sendInterval 分钟）
    ↓
回到顶部重新开始
```

---

## MQTT 主题定义

| 主题 | 方向 | 说明 |
|------|------|------|
| `iot/device/{unitId}/state` | 上报 | 周期上报温度值（如 `25.3`） |
| `iot/device/{unitId}/control` | 订阅 | 接收控制指令（QUERY / OTA） |
| `iot/device/{statusUnitId}/state` | 上报 | 设备综合状态（WiFi/传感器/MQTT/IP/温度） |
| `iot/device/{intervalUnitId}/datasetting` | 订阅+上报 | 上报间隔配置（分钟） |

### MQTT 控制指令

| 指令 | 主题 | 效果 |
|------|------|------|
| `QUERY` | control | 立即上报当前温度 |
| `OTA` | control | 进入 OTA 模式，保持唤醒 3 分钟等待固件上传 |
| `数字` | datasetting | 修改上报间隔（1~1440 分钟），自动保存到 EEPROM |

---

## 配置参数

在 `ESP12_IoT_wdj.ino` 中修改以下配置：

### WiFi

```cpp
const char* ssid     = "<your-WIFI>";           // WiFi SSID
const char* password = "<your-Password>";    // WiFi 密码
```

### MQTT

```cpp
const char* mqttServer   = "<your-IP>";   // MQTT 服务器地址
const int   mqttPort     = 1883;               // MQTT 端口
const char* mqttUser     = "<your-user-ID>";               // MQTT 用户名
const char* mqttPassword = "<your-Password>";       // MQTT 密码
const char* deviceId     = "keting-wdj-46716033";
const char* unitId       = "keting-wdj-46716033_wdcgq-8684";
```

### HTTP OTA

```cpp
const char* FW_VERSION    = "1.0.0";
const char* otaVersionUrl = "http://<your-IP>:3002/ota/keting-wdj-46716033/version";
const char* otaBinUrl     = "http://<your-IP>:3002/ota/keting-wdj-46716033/firmware.bin";
```

### 超时与间隔

```cpp
#define WIFI_TIMEOUT_MS      15000    // WiFi 连接超时 (ms)
#define MQTT_TIMEOUT_MS      15000    // MQTT 连接超时 (ms)
#define OTA_HOLD_TIMEOUT_MS  180000   // OTA 等待窗口 (ms, 3分钟)
#define CMD_WINDOW_MS        2000     // MQTT 指令监听窗口 (ms)
int sendInterval = 10;               // 默认上报间隔 (分钟)
```

---

## 依赖库

| 库名 | 用途 |
|------|------|
| `ESP8266WiFi` | WiFi 连接 |
| `PubSubClient` | MQTT 客户端 |
| `OneWire` | DS18B20 单总线协议 |
| `DallasTemperature` | DS18B20 温度读取 |
| `ArduinoOTA` | Arduino IDE 网络 OTA |
| `ESP8266HTTPClient` | HTTP 请求 |
| `ESP8266httpUpdate` | HTTP 固件下载升级 |
| `Wire` | I2C 通信（DS3231） |
| `RTClib` | DS3231 RTC 驱动 |
| `EEPROM` | 配置持久化存储 |

安装方式：Arduino IDE → 工具 → 管理库，搜索安装以上库。

---

## 编译与烧录

### 开发板配置

| 参数 | 值 |
|------|-----|
| 开发板 | Generic ESP8266 Module 或 NodeMCU 1.0 |
| Flash Size | 4MB (FS:none) |
| CPU Frequency | 80 MHz |
| Upload Speed | 115200 |
| Erase Flash | Only Sketch（首次可选 All Flash Contents） |

### 烧录步骤

1. 使用 USB-TTL 模块连接 ESP12F（TX-RX, RX-TX, 3.3V, GND）
2. GPIO0 接 GND 进入下载模式
3. Arduino IDE 点击"上传"
4. 上传完成后断开 GPIO0-GND，复位即可运行

---

## OTA 升级

### 方式一：HTTP OTA（自动）

设备每次唤醒会自动检查 HTTP 服务器上的版本号（`otaVersionUrl`），发现新版本自动下载升级。

版本号格式：`x.y.z`（如 `1.0.1`），服务端需提供纯文本版本号。

### 方式二：Arduino OTA（手动）

1. 通过 MQTT 发送 `OTA` 指令到 control 主题
2. 设备保持在线 3 分钟
3. Arduino IDE → 工具 → 端口 → 选择网络端口 `esp01s-wdj`
4. 点击上传

---

## DeepSleep 功耗说明

| 状态 | 功耗（典型值） |
|------|---------------|
| 唤醒工作（WiFi 连接） | ~70 mA |
| DeepSleep（GPIO16→RST） | ~20 μA |
| 平均（10 分钟间隔，每次唤醒约 5s） | ~0.6 mA |

> 电池供电场景建议使用 18650 锂电池 + LDO 稳压至 3.3V。

---

## 串口日志

波特率 115200，启动时典型输出：

```
==== ESP8266 温度计启动 (GPIO16→RST DeepSleep模式) ====
固件版本: 1.0.0
复位原因: 6 (0=PWRON,1=WDT,2=异常,4=SWWDT,6=DEEPSLEEP)
发送间隔(EEPROM): 10 分钟
DS3231时间: 2026-09-30 14:25:10
温度: 26.5 °C
WiFi已连接, IP: 192.168.x.x
MQTT连接成功
上报设备状态: wifi=ok,sensor=ok,mqtt=ok,ip=192.168.x.x,temp=26.5
周期上报温度 26.5
进入DeepSleep，10分钟后GPIO16→RST自动唤醒
```

复位原因说明：
- `0` = 上电复位（首次启动）
- `4` = 软件看门狗复位
- `6` = DeepSleep 唤醒（GPIO16→RST 正常唤醒）

---

## 文件结构

```
ESP12_IoT_wdj/
├── ESP12_IoT_wdj.ino          # 主程序
├── README.md                   # 本文件
├── 电子温度计Arduino程序功能需求.md  # 功能需求文档
└── ESP8266_IoT_wdj_设计开发说明文档.md  # 设计开发说明
```