/*
 * ESP12S 小丑鱼缸控制器（常驻在线，非低功耗）
 * 设备组ID: keting-xiaochou-yg-68869937
 *
 * 系统架构：
 *   本设备直接驱动鱼缸的温度采集、温度控制（风扇）、供水（水泵）、供氧、喂食。
 *
 * 控制单元（均通过MQTT进行控制/状态上报）：
 *   温度传感器(GPIO14) DS18B20：按 TEMP_INTERVAL 间隔读取温度并retain上报，
 *     同时用于自动温度控制判据
 *   风扇(GPIO3)   控制GPIO3 HIGH/LOW
 *   水泵(GPIO5)   控制GPIO5 HIGH/LOW
 *   氧气(GPIO4)   控制GPIO4 HIGH/LOW
 *   喂食(GPIO15)  舵机从0°旋转到180°再回到0°，自动设OFF；步进间隔=喂食速度
 *   高水位传感器(GPIO13) 读取并retain上报 HIGH/LOW
 *   低水位传感器(GPIO12) 读取并retain上报 HIGH/LOW
 *
 * 温度控制（滞回）：
 *   温度 > 温度上限              → 风扇ON(GPIO3 HIGH)
 *   风扇ON且温度 < 温度下限       → 风扇OFF(GPIO3 LOW)
 *   温度位于上下限之间           → 保持当前状态（滞回，避免抖动）
 *   风扇可手动ON/OFF，手动模式挂起自动控制，收到"AUTO"指令恢复自动
 *
 * 供水控制：
 *   自动模式：高水位与低水位均为LOW → 水泵ON(GPIO5 HIGH)，并以800ms快速轮询；
 *     直到高水位变HIGH → 水泵OFF(GPIO5 LOW)，恢复按 水位监测间隔(分钟) 轮询
 *   高=LOW且低=HIGH → 保持前值不变
 *   水泵可手动ON/OFF，手动模式挂起自动控制，收到"AUTO"指令恢复自动
 *   自动轮询：补水期间(泵开)每800ms轮询一次高/低水位；停泵后按 水位监测间隔(分钟) 轮询
 *
 * 公共依赖库：
 *   PubSubClient      MQTT客户端
 *   OneWire/DallasTemperature   DS18B20温度读取
 *   Servo             ESP8266内核自带（喂食舵机，非阻断执行）
 *   ArduinoOTA        ESP8266内核自带（手动OTA升级）
 *   ESP8266HTTPClient / ESP8266httpUpdate   HTTP拉取OTA升级
 *
 * OTA升级（正常设备常驻在线，周期性检测）：
 *   方式一（自动，默认开启）：独立计时(OTA_CHECK_HEARTBEATS 分钟)周期HTTP拉取检查版本号，
 *     发现新版本自动下载升级并重启
 *   方式二（手动备用）：Arduino IDE 工具->端口 选择网络端口 上传固件
 */

#include <ESP8266WiFi.h>
#include <PubSubClient.h>
#include <ESP8266mDNS.h>
#include <WiFiUdp.h>
#include <ArduinoOTA.h>
#include <OneWire.h>
#include <DallasTemperature.h>
#include <Servo.h>
#include <ESP8266HTTPClient.h>
#include <ESP8266httpUpdate.h>
#include <EEPROM.h>

// ==================== 设备配置 ====================
// WiFi配置
const char* ssid = "<your-WIFI>";
const char* password = "<your-Password>";

// MQTT配置
const char* mqttServer = "<your-IP>";
const int   mqttPort = 1883;
const char* mqttUser = "<your-user-ID>";
const char* mqttPassword = "<your-Password>";

// 设备组ID
const char* deviceGroupId = "keting-xiaochou-yg-68869937";
// 心跳单元ID（固定：{设备组ID}-heartbeat，服务端统一离线判定信号源）
const char* heartbeatId = "keting-xiaochou-yg-68869937-heartbeat";

// ==================== OTA配置（方式一：HTTP自动拉取升级） ====================
const char* FW_VERSION    = "1.1.0";  // 当前固件版本号，发布新固件时需同步递增
const char* otaVersionUrl = "http://<your-IP>:3002/OTA/keting-xiaochou-yg-68869937/version";      // 版本检查接口（使用设备组ID）
const char* otaBinUrl     = "http://<your-IP>:3002/OTA/keting-xiaochou-yg-68869937/firmware.bin"; // 固件下载地址（使用设备组ID）
const int OTA_CHECK_HEARTBEATS = 120; // OTA 检测间隔（分钟）：独立毫秒计时，每该分钟数检测一次OTA。
// 注：间隔与 MQTT 收发完全解耦，不再做"发后1.5s"错峰判断，避免被周期上报持续刷新基准导致 OTA 永远被跳过。

// ==================== 控制单元ID ====================
// 温度传感器（DS18B20，数据源，retain上报）
const char* tempSensorId   = "keting-xiaochou-yg-68869937_TEMP-Sensor-9572";
// 温度检测时间间隔（分钟）
const char* tempIntervalId = "keting-xiaochou-yg-68869937_TEMP_INTERVAL-6973";
// 温度上限/下限
const char* tempHighId     = "keting-xiaochou-yg-68869937_TEMP-HIGH-8904";
const char* tempLowId      = "keting-xiaochou-yg-68869937_TEMP-LOW-5570";
// 风扇
const char* fanId          = "keting-xiaochou-yg-68869937_FAN_PIN-9790";
// 水泵
const char* pumpId         = "keting-xiaochou-yg-68869937_PUMP_PIN-3073";
// 氧气
const char* oxygenId       = "keting-xiaochou-yg-68869937_Oxygen-PIN-3289";
// 喂食
const char* foodId         = "keting-xiaochou-yg-68869937_FOOD_PIN_-9043";
// 喂食速度（舵机步进间隔，毫秒）
const char* feedspeedId    = "keting-xiaochou-yg-68869937_feedspeed-9507";
// 高水位传感器
const char* waterHighId    = "keting-xiaochou-yg-68869937_WATER_HIGH_PIN-9118";
// 低水位传感器（需求文档中ID误写为WATER_HIGH_PIN，实际注册ID见devices.json）
const char* waterLowId     = "keting-xiaochou-yg-68869937_WATER_LOW_PIN_-2640";
// 水位监测间隔（毫秒）
const char* waterIntervalId= "keting-xiaochou-yg-68869937_WATER_INTERVAL_S-1272";

// ==================== 引脚定义 ====================
const int TEMP_PIN = 14;     // DS18B20 数据脚 → GPIO14
const int FAN_PIN  = 3;      // 风扇控制 → GPIO3
const int PUMP_PIN = 5;      // 水泵控制 → GPIO5
const int OXY_PIN  = 4;      // 氧气控制 → GPIO4
const int FOOD_PIN = 15;     // 喂食舵机信号 → GPIO15
const int HIGH_WATER_PIN = 13;  // 高水位传感器 → GPIO13
const int LOW_WATER_PIN  = 12;  // 低水位传感器 → GPIO12

// ==================== 客户端对象/传感器 ====================
WiFiClient espClient;
PubSubClient client(espClient);

OneWire oneWire(TEMP_PIN);
DallasTemperature tempSensors(&oneWire);

Servo feedServo;   // 喂食舵机

// ==================== 主题字符串 ====================
String topicTempSensorState;      // 温度状态（retain发布）
String topicTempInterval;         // 温度检测间隔 datasetting（订阅）
String topicTempHigh;             // 温度上限 datasetting（订阅）
String topicTempLow;              // 温度下限 datasetting（订阅）
String topicFanControl;           // 风扇控制（订阅）
String topicFanState;             // 风扇状态（retain发布）
String topicFanMode;              // 风扇模式上报（retain发布，AUTO/MANUAL，服务端订阅同步 devices.json）
String topicPumpControl;          // 水泵控制（订阅）
String topicPumpState;            // 水泵状态（retain发布）
String topicPumpMode;             // 水泵模式上报（retain发布，AUTO/MANUAL，服务端订阅同步 devices.json）
String topicOxygenControl;        // 氧气控制（订阅）
String topicOxygenState;          // 氧气状态（retain发布）
String topicFoodControl;          // 喂食控制（订阅）
String topicFoodState;            // 喂食状态（retain发布）
String topicFeedspeed;            // 喂食速度 datasetting（订阅）
String topicWaterHighState;       // 高水位状态（retain发布）
String topicWaterLowState;        // 低水位状态（retain发布）
String topicWaterInterval;        // 水位监测间隔 datasetting（订阅）
String topicHeartbeat;            // 心跳（订阅无，仅发布，retain恒为false）

// 订阅主题数组（用于批量订阅）
#define TOPIC_SUB_COUNT 9
String subscribeTopics[TOPIC_SUB_COUNT];

// ==================== 设备参数与状态 ====================
// 温度
float tempValue = -127.0;        // 最近读取的温度
float tempHigh  = 28.0;           // 温度上限（默认）
float tempLow   = 26.0;           // 温度下限（默认）
int   tempIntervalMin = 5;        // 温度检测间隔（分钟，默认）
unsigned long tempIntervalMs = 300000;

// 风扇（温度控制）
bool fanOn = false;               // 当前风扇开关
enum Mode { MODE_AUTO = 0, MODE_MANUAL = 1 };
int fanMode = MODE_MANUAL;        // 风扇控制模式（默认手动，避免开机即自动动作）
int pumpMode = MODE_MANUAL;       // 水泵控制模式（默认手动，避免开机即自动动作）
bool modesDirty = false;          // 模式被修改需写EEPROM（延迟到loop写入，避免回调内阻塞写flash）
static const int EEPROM_SIZE = 8;   // 预留模式持久化空间
static const int EE_FAN_MODE = 1;   // 风扇模式 存储地址
static const int EE_PUMP_MODE = 2;  // 水泵模式 存储地址
bool bootMsgReceived = false;     // 开机后是否已收到 retained 配置/控制消息（用于对账时序）
unsigned long lastFanControl = 0;   // 风扇控制消抖时间戳
unsigned long lastPumpControl = 0;  // 水泵控制消抖时间戳
unsigned long lastOxygenControl = 0;// 氧气控制消抖时间戳
unsigned long lastFoodControl = 0;  // 喂食控制消抖时间戳

// 待清retained主题延迟发布（不在MQTT回调内二次publish，避免与收包共享buffer重入越界崩溃）
String pendingClearTopic = "";

// ==================== MQTT 回调防重入延迟发布队列 ====================
// 在 PubSubClient 接收回调内，如果再次调用 client.publish（如 setFan/setPump/checkWaterLevel
// 内部的状态发布），会与回调正在使用的 _buffer 并发读写，高并发高频(补水/切模式)时会把
// 回调栈区/堆上的 String 写坏，触发 Exception(0)/Exception(29) 崩溃。
// 解决方案：回调入口置 inMqttCallback=true，publishUnitState 检测到该标志时只用定长数组
// 暂存诉求，不真正发布；回调返回后由 loop 的 flushDeferredPublish() 统一真正的 client.publish。
bool inMqttCallback = false;
#define MAX_DEFER_PUBLISH 8
String deferTopic[MAX_DEFER_PUBLISH];
String deferPayload[MAX_DEFER_PUBLISH];
int   deferCount = 0;

// OTA 并发保护：仅允许一次在检，防止与 WiFi 收发包/扫描并发重入导致固件层崩溃
bool  otaChecking  = false;

// 水泵
bool pumpOn = false;

// 氧气
bool oxygenOn = false;

// 喂食（非阻断舵机执行）
bool feedingActive = false;       // 是否正在喂食
bool feedingForward = true;       // 正向(0→180)
int  feedPos = 0;                 // 当前舵机角度
unsigned long lastFeedStep = 0;
int  feedDt = 15;                 // 舵机步进间隔（毫秒，默认）

// 水位
unsigned long waterIntervalMin = 30;    // 水位监测间隔（分钟，默认）
const unsigned long WATER_FAST_MS = 800;  // 补水期间(双LOW、泵开)快速轮询间隔（毫秒）

// ==================== 函数声明 ====================
void setupWiFi();
void buildTopics();
void callback(char* topic, byte* payload, unsigned int length);
void reconnect();
void publishHeartbeat();
void publishUnitState(const String& topic, const String& state);
void setFan(bool on);
void setPump(bool on);
void setOxygen(bool on);
void startFeeding();
void updateFeeding();
void applyAutoFanControl();
bool readTempAndControl();
void loadModesFromEeprom();
void saveModesToEeprom();
void checkWaterLevel();
void queueClearRetained(const String& topic);
void flushPendingClear();
int compareVersion(const String& a, const String& b);
void checkHttpOta();

// ==================== WiFi连接 ====================
void setupWiFi() {
  delay(10);
  Serial.println();
  Serial.print("连接WiFi: ");
  Serial.println(ssid);

  // ===== WiFi 连接 =====
  // 参照稳定固件 ESP12_IoT_wdj 的写法：不附加任何 persistent/mode/disconnect/
  // setSleepMode/setPhyMode 等额外初始化。
  // 实测反复证明：在 begin() 前调用 WiFi.disconnect() 会去操作 probereq/scan 链表，
  // 恰在 lwIP 注册窗口内触发 scan_remove_probe_ssid 野指针（Exception 崩溃）；
  // 而默认 SDK 的 WiFi 行为 (简单 WiFi.begin) 从未崩溃。故完全回归默认行为。
  WiFi.begin(ssid, password);

  int count = 0;
  while (WiFi.status() != WL_CONNECTED && count < 50) {
    ESP.wdtFeed();   // 长时间等待连接期间喂狗，防止累计超过程序软 WDT 阈值
    delay(500);
    Serial.print(".");
    count++;
  }

  if (WiFi.status() == WL_CONNECTED) {
    Serial.println("");
    Serial.println("WiFi连接成功");
    Serial.print("IP地址: ");
    Serial.println(WiFi.localIP());
  } else {
    Serial.println("");
    Serial.println("WiFi连接失败！");
  }
}

// ==================== 构建主题 ====================
void buildTopics() {
  topicTempSensorState = String("iot/device/") + String(tempSensorId) + "/state";
  topicTempInterval    = String("iot/device/") + String(tempIntervalId) + "/datasetting";
  topicTempHigh        = String("iot/device/") + String(tempHighId) + "/datasetting";
  topicTempLow         = String("iot/device/") + String(tempLowId) + "/datasetting";
  topicFanControl      = String("iot/device/") + String(fanId) + "/control";
  topicFanState        = String("iot/device/") + String(fanId) + "/state";
  topicFanMode         = String("iot/device/") + String(fanId) + "/mode";
  topicPumpControl     = String("iot/device/") + String(pumpId) + "/control";
  topicPumpState       = String("iot/device/") + String(pumpId) + "/state";
  topicPumpMode        = String("iot/device/") + String(pumpId) + "/mode";
  topicOxygenControl   = String("iot/device/") + String(oxygenId) + "/control";
  topicOxygenState     = String("iot/device/") + String(oxygenId) + "/state";
  topicFoodControl     = String("iot/device/") + String(foodId) + "/control";
  topicFoodState       = String("iot/device/") + String(foodId) + "/state";
  topicFeedspeed       = String("iot/device/") + String(feedspeedId) + "/datasetting";
  topicWaterHighState  = String("iot/device/") + String(waterHighId) + "/state";
  topicWaterLowState   = String("iot/device/") + String(waterLowId) + "/state";
  topicWaterInterval   = String("iot/device/") + String(waterIntervalId) + "/datasetting";
  topicHeartbeat       = String("iot/device/") + String(heartbeatId) + "/heartbeat";

  subscribeTopics[0] = topicTempInterval;
  subscribeTopics[1] = topicTempHigh;
  subscribeTopics[2] = topicTempLow;
  subscribeTopics[3] = topicFanControl;
  subscribeTopics[4] = topicPumpControl;
  subscribeTopics[5] = topicOxygenControl;
  subscribeTopics[6] = topicFoodControl;
  subscribeTopics[7] = topicFeedspeed;
  subscribeTopics[8] = topicWaterInterval;
}

// ==================== 发布心跳 ====================
void publishHeartbeat() {
  if (client.connected()) {
    client.publish(topicHeartbeat.c_str(), "1", false);
    Serial.printf("[MQTT] 心跳: %s\n", topicHeartbeat.c_str());
  }
}

// ==================== 通用状态发布 ====================
void publishUnitState(const String& topic, const String& state) {
  if (inMqttCallback) {
    // 正在 MQTT 回调内：不得立即 client.publish（重入越界），暂存到延迟队列，回 loop 后统一发出。
    if (deferCount < MAX_DEFER_PUBLISH) {
      deferTopic[deferCount] = topic;
      deferPayload[deferCount] = state;
      deferCount++;
    }
    Serial.printf("[MQTT] 回调内暂存(待发): %s -> %s\n", topic.c_str(), state.c_str());
    return;
  }
  if (client.connected()) {
    client.publish(topic.c_str(), state.c_str(), true);
    Serial.printf("[MQTT] 发布状态: %s -> %s\n", topic.c_str(), state.c_str());
  }
}

// loop 回调返回后调用：真正发布回调内暂存的全部状态（统一真正 client.publish，杜绝回调重入）
void flushDeferredPublish() {
  for (int i = 0; i < deferCount; i++) {
    if (client.connected()) {
      client.publish(deferTopic[i].c_str(), deferPayload[i].c_str(), true);
      Serial.printf("[MQTT] 发布状态(延迟): %s -> %s\n", deferTopic[i].c_str(), deferPayload[i].c_str());
    }
  }
  deferCount = 0;
}

// 说明：不提供 publishUnitState(String, bool) 重载。
// 该"纯转发"函数在 -Os 优化下会被编译器整体内联，其保留的 out-of-line 备份体会被
// 误生成成 `跳转到自身` 的自旋陷阱（Soft WDT reset / Exception 4）。若被按地址调用即死循环。
// 因此在调用处直接拼 "ON"/"OFF" 字符串，调用 String 重载。

// ==================== 控制函数：风扇 ====================
void setFan(bool on) {
  if (fanOn == on) return;
  fanOn = on;
  digitalWrite(FAN_PIN, on ? HIGH : LOW);   // ON→HIGH，OFF→LOW
  Serial.printf("[FAN] 风扇 -> %s\n", on ? "ON(HIGH)" : "OFF(LOW)");
  publishUnitState(topicFanState, on ? "ON" : "OFF");
}

// ==================== 控制函数：水泵 ====================
void setPump(bool on) {
  if (pumpOn == on) return;
  pumpOn = on;
  digitalWrite(PUMP_PIN, on ? HIGH : LOW);  // ON→HIGH，OFF→LOW
  Serial.printf("[PUMP] 水泵 -> %s\n", on ? "ON(HIGH)" : "OFF(LOW)");
  publishUnitState(topicPumpState, on ? "ON" : "OFF");
}

// ==================== 控制函数：氧气 ====================
void setOxygen(bool on) {
  if (oxygenOn == on) return;
  oxygenOn = on;
  digitalWrite(OXY_PIN, on ? HIGH : LOW);   // ON→HIGH，OFF→LOW
  Serial.printf("[OXYGEN] 氧气 -> %s\n", on ? "ON(HIGH)" : "OFF(LOW)");
  publishUnitState(topicOxygenState, on ? "ON" : "OFF");
}

// ==================== 温度自动控制（滞回） ====================
void applyAutoFanControl() {
  if (fanMode != MODE_AUTO) return;   // 手动模式挂起自动控制
  if (tempValue < -50.0) return;      // 无效温度，暂不控制

  if (!fanOn && tempValue > tempHigh) {
    setFan(true);                     // 温度 > 上限 → 风扇开
  } else if (fanOn && tempValue < tempLow) {
    setFan(false);                    // 风扇开且温度 < 下限 → 风扇关
  }
  // 温度在上下限之间：保持前值（滞回）
}

// ==================== 读取温度并应用自动控制 ====================
// 非阻塞两阶段异步读取：
//   阶段1 requestTemp()：发出转换命令后立即返回（约几ms），不阻塞 loop。
//   阶段2 readTempAndControl()：本周期去读上一周期转换好的结果；读到后立即发起下次转换，衔接下一周期。
// 这样 750ms 的 DS18B20 转换等待被分摊到两个温度周期之间，绝不能阻塞补水高频轮询，避免 Soft WDT。
bool  temperatureRequested = false;   // 是否已发出转换命令等待结果
bool  tempErrPublished = false;       // 当前故障周期是否已上报过故障描述（上升沿立即上报一次）
unsigned long lastTempErrPublish = 0; // 上次故障描述上报时刻（持续故障下60s节流基准）
void requestTemp() {
  tempSensors.requestTemperatures();  // setWaitForConversion(false) 下仅发命令，立即返回
}

bool readTempAndControl() {
  if (!temperatureRequested) {
    requestTemp();                     // 首轮：先发命令，本周期无结果，下轮再读
    temperatureRequested = true;
    return false;                      // 本周期未真正读取到数值
  }
  // 上一周期已发起转换，此刻读取结果
  float t = tempSensors.getTempCByIndex(0);
  temperatureRequested = false;

  // 失败重试一次：本次结果无效则立即重新发起，供下个读取周期使用
  if (t < -55.0 || t > 125.0) {
    // 区分 DISCONNECTED(-127，探测不到设备/接线不良) 与其他异常读数
    const char* errDesc = (t == DEVICE_DISCONNECTED_C) ? "disconnect" : "error";
    Serial.printf("[TEMP] 读取温度异常拿到=%.1f°C（%s），重新发起转换，下周期重试\n", t, errDesc);
    // 异常也 retain 上报预定义描述，前端/服务端可见传感器故障而非空白。
    // 节流（1.0.21+）：fastFirstRead 期间每 1.5s 重试读数，若每次都发布故障描述会形成
    // ~40条/分钟的 retained 风暴；改为首个故障立即上报一次，持续故障下最多每 60s 重发一条。
    if (!tempErrPublished || millis() - lastTempErrPublish >= 60000) {
      tempErrPublished = true;
      lastTempErrPublish = millis();
      publishUnitState(topicTempSensorState, errDesc);
    }
    requestTemp();
    temperatureRequested = true;
    return false;                      // 失败读数不计入“首报完成”，保持 fastFirstRead 继续重试
  }
  tempValue = t;
  tempErrPublished = false;           // 故障恢复，下个故障上升沿可立即上报
  Serial.printf("[TEMP] 温度: %.1f°C\n", tempValue);

  // 首次读取后打印一次当前生效的控制阈值（来自设备控制单元 retained 配置）
  static bool thresholdPrinted = false;
  if (!thresholdPrinted) {
    thresholdPrinted = true;
    Serial.printf("[TEMP] 当前控制阈值: 上限=%.1f°C 下限=%.1f°C\n", tempHigh, tempLow);
  }

  // 温度传感器retain上报
  publishUnitState(topicTempSensorState, String(tempValue, 1));

  applyAutoFanControl();

  // 读取成功后立即发起下次转换，保证稳态下每个温度周期都真正读取，
  // 而非"发命令-纯发命令-读取"交错成两倍周期（否则每 60 分钟才上报一次温度）。
  requestTemp();
  temperatureRequested = true;
  return true;                         // 本周期已真正读取到数值并上报
}

// ==================== 喂食：非阻断执行 ====================
void startFeeding() {
  if (feedingActive) return;
  feedingActive = true;
  feedingForward = true;
  feedPos = 0;
  lastFeedStep = millis();
  feedServo.attach(FOOD_PIN);
  feedServo.writeMicroseconds(2500);
  feedServo.write(0);
  publishUnitState(topicFoodState, "ON");
  Serial.println("[FOOD] 开始喂食 0°→180°→0°");
}

void updateFeeding() {
  if (!feedingActive) return;

  unsigned long now = millis();
  if (now - lastFeedStep < (unsigned long)feedDt) return;
  lastFeedStep = now;

  if (feedingForward) {
    feedPos += 1;
    if (feedPos >= 180) {
      feedPos = 180;
      feedingForward = false;   // 到达180，开始返回
    }
  } else {
    feedPos -= 1;
    if (feedPos <= 0) {
      feedPos = 0;
      // 回到0°，喂食完成，自动OFF并保持静止
      feedingActive = false;
      feedServo.write(0);
      feedServo.detach();
      publishUnitState(topicFoodState, "OFF");
      Serial.println("[FOOD] 喂食完成，自动OFF");
      return;
    }
  }
  feedServo.write(feedPos);
}

// ==================== 水位检测与供水自动控制 ====================
// ==================== MQTT 连接成功后主动上报一次当前水位（retain） ====================
// 水位状态仅在跳变时发布（见下方 checkWaterLevel）。若水位长期不变化则不会产生 MQTT 消息，
// broker 上也就不会有该主题的 retained 快照，服务端/App 在启动或 broker 重启后会一直拿不到值而显示 unknown。
// 因此在每次 MQTT 连接成功时主动发布一次当前水位快照（保留值），确保 broker 始终保有一份最新的水位 retained。
// 说明：此处直接读 GPIO 判断水位，不依赖、也不改动 checkWaterLevel 内的跳变去重逻辑。
void reportWaterLevel() {
  bool high = digitalRead(HIGH_WATER_PIN) == HIGH;
  bool low  = digitalRead(LOW_WATER_PIN)  == HIGH;
  publishUnitState(topicWaterHighState, high ? "HIGH" : "LOW");
  publishUnitState(topicWaterLowState,  low  ? "HIGH" : "LOW");
}

// ==================== 模式上报（retain） ====================
// 风扇/水泵的 AUTO/MANUAL 模式是设备内部状态（EEPROM持久化），服务端无法直接感知。
// 模式一变化（或开机首轮恢复EEPROM后）即发布 retained 快照到 iot/device/<unitId>/mode，
// 服务端订阅该主题同步 devices.json 的 modeManual——设备是模式真值来源，
// 无论失步如何产生（指令丢失、设备重启、历史遗留），上报后服务端自动纠正。
void reportModes() {
  publishUnitState(topicFanMode,  fanMode  == MODE_AUTO ? "AUTO" : "MANUAL");
  publishUnitState(topicPumpMode, pumpMode == MODE_AUTO ? "AUTO" : "MANUAL");
}

void checkWaterLevel() {
  int  highRaw = digitalRead(HIGH_WATER_PIN);
  int  lowRaw  = digitalRead(LOW_WATER_PIN);
  bool high = highRaw == HIGH;
  bool low  = lowRaw  == HIGH;

  String highStr = high ? "HIGH" : "LOW";
  String lowStr  = low  ? "HIGH" : "LOW";
  Serial.printf("[WATER] 高水位:%s(%s) 低水位:%s(%s)  原始IO=GPIO13:%d GPIO12:%d\n",
                highStr.c_str(), high ? "有水" : "无水",
                lowStr.c_str(),  low  ? "有水" : "无水",
                highRaw, lowRaw);

  // 水位传感器retain上报（仅在高/低水位值发生跳变时发布，避免800ms补水轮询期间产生MQTT消息风暴）
  static String lastHighStr = "";
  static String lastLowStr  = "";
  if (highStr != lastHighStr) { lastHighStr = highStr; publishUnitState(topicWaterHighState, highStr); }
  if (lowStr  != lastLowStr)  { lastLowStr  = lowStr;  publishUnitState(topicWaterLowState,  lowStr);  }

  // 自动供水控制
  if (pumpMode != MODE_AUTO) return;

  if (!high && !low) {
    // 高水位、低水位均LOW → 泵开
    if (!pumpOn) setPump(true);
  } else if (high) {
    // 高水位HIGH → 泵关
    if (pumpOn) setPump(false);
  }
  // 高=LOW且低=HIGH → 保持前值不变
}

// ==================== 延迟清retained ====================
// 仅在MQTT回调期间做标记，实际发布推迟到 loop()（flushPendingClear）执行。
// 原因：在 PubSubClient 接收回调内再次 client.publish 会与收包共享的 _buffer 并发，
// 高并发高频(补水800ms轮询)时易把回调栈/String区写坏，触发 Exception(29) StoreProhibited。
void queueClearRetained(const String& topic) {
  pendingClearTopic = topic;
}

// loop 末尾调用：若存在待清retained主题，则发布空载荷覆盖并清空
// 掉线期间保持待清标记不消费（return），待重连成功后再发——否则该 retained 指令
// 永远不会被清，重连后被 broker 重放形成"幽灵指令"。原阻塞版重连必然先于本函数
// 完成，天然不丢；改非阻塞重连后必须显式保活该标记。
void flushPendingClear() {
  if (pendingClearTopic.length() == 0) return;
  if (!client.connected()) return;   // 掉线中：保持待清标记，重连后由下轮 loop 补发
  String t = pendingClearTopic;
  pendingClearTopic = "";
  publishUnitState(t, "");
}

// ==================== MQTT回调 ====================
// MQTT 回调载荷上限：本项目所有指令载荷都很短（ON/OFF/AUTO/数字等）。
// 固化为定长缓冲，避免逐字符 String += 造成的多次堆分配/搬家，缓解运行期堆碎片化。
#define MQTT_MAX_PAYLOAD 112
// 控制类消息防回环与消抖：返回 true 表示应丢弃本次消息。
// 1) 空载荷 = 自身清retained产生的回声，直接忽略不处理（切断无限回环）；
// 2) 同主题在消抖窗口（250ms）内的重复消息丢弃，折叠快速连点、降低收发频率。
bool controlThrottle(const String& message, unsigned long& lastHandle) {
  if (message.length() == 0) return true;             // 空载荷回声，忽略
  unsigned long now = millis();
  if (now - lastHandle < 250) return true;            // 消抖窗口，丢弃重复
  lastHandle = now;
  return false;
}

void callback(char* topic, byte* payload, unsigned int length) {
  // RAII：构造置 inMqttCallback=true，函数任何 return 出口析构时自动复位 false，
  // 保证回调内所有 publishUnitState 都进入延迟队列，不立即 client.publish 重入。
  struct CallbackGuard { CallbackGuard(){ inMqttCallback = true; } ~CallbackGuard(){ inMqttCallback = false; } } guard;

  bootMsgReceived = true;   // 收到任意 retained 配置/控制消息，视为模式已从云端送达
  String topicStr(topic);   // 主题为定长短串，单次分配
  unsigned int n = (length < MQTT_MAX_PAYLOAD - 1) ? length : (MQTT_MAX_PAYLOAD - 1);
  char msgBuf[MQTT_MAX_PAYLOAD];
  for (unsigned int i = 0; i < n; i++) {
    msgBuf[i] = (char)payload[i];
  }
  msgBuf[n] = '\0';
  String message(msgBuf);   // 仅一次堆分配，不再反复 realloc

  Serial.printf("[MQTT] 收到消息: %s -> %s\n", topicStr.c_str(), message.c_str());

  // 温度检测间隔（分钟）
  if (topicStr == topicTempInterval) {
    int v = message.toInt();
    if (v > 0 && v <= 1440) {
      tempIntervalMin = v;
      tempIntervalMs = (unsigned long)v * 60000UL;
      Serial.printf("[TEMP] 检测间隔更新为 %d 分钟\n", v);
    }
    return;
  }

  // 温度上限
  if (topicStr == topicTempHigh) {
    float v = message.toFloat();
    if (v > -50.0 && v < 125.0) {
      tempHigh = v;
      Serial.printf("[TEMP] 温度上限更新为 %.1f°C\n", v);
      applyAutoFanControl();
    }
    return;
  }

  // 温度下限
  if (topicStr == topicTempLow) {
    float v = message.toFloat();
    if (v > -50.0 && v < 125.0) {
      tempLow = v;
      Serial.printf("[TEMP] 温度下限更新为 %.1f°C\n", v);
      applyAutoFanControl();
    }
    return;
  }

  // 风扇控制（ON/OFF手动 / AUTO恢复自动）
  if (topicStr == topicFanControl) {
    if (controlThrottle(message, lastFanControl)) return;  // 空回声/快速重复 → 丢弃，不再回发（切断回环）
    // 理由：仅当指令确实改变模式/状态时才清retained（发空覆盖），
    // 避免"MANUAL已在AUTO"等无操作指令仍回发空载荷，形成周期性空回显，
    // 空回显虽被丢弃不崩，但会增加WiFi收包频率、放大省电bug下的固件收包重入窗口。
    if (message == "ON") {
      if (fanMode != MODE_MANUAL || !fanOn) queueClearRetained(topicFanControl);
      fanMode = MODE_MANUAL;
      modesDirty = true;
      setFan(true);
    } else if (message == "OFF") {
      if (fanMode != MODE_MANUAL || fanOn) queueClearRetained(topicFanControl);
      fanMode = MODE_MANUAL;
      modesDirty = true;
      setFan(false);
    } else if (message == "AUTO") {
      if (fanMode != MODE_AUTO) queueClearRetained(topicFanControl);
      fanMode = MODE_AUTO;
      modesDirty = true;
      Serial.println("[FAN] 切换到自动控制");
      applyAutoFanControl();
    } else if (message == "MANUAL") {
      // 手动模式：按钮/指令为 MANUAL → 进入手动控制，挂起自动动作。
      // 关键语义：自动触发条件（如温度越限）在手动模式下不执行，
      // 只有界面手动点击 ON/OFF 才执行动作。
      if (fanMode != MODE_MANUAL) queueClearRetained(topicFanControl);
      fanMode = MODE_MANUAL;
      modesDirty = true;
      Serial.println("[FAN] 切换到手动控制，自动动作挂起");
    }
    return;
  }

  // 水泵控制（ON/OFF手动 / AUTO恢复自动）
  if (topicStr == topicPumpControl) {
    if (controlThrottle(message, lastPumpControl)) return;  // 同上防回环
    if (message == "ON") {
      if (pumpMode != MODE_MANUAL || !pumpOn) queueClearRetained(topicPumpControl);
      pumpMode = MODE_MANUAL;
      modesDirty = true;
      setPump(true);
    } else if (message == "OFF") {
      if (pumpMode != MODE_MANUAL || pumpOn) queueClearRetained(topicPumpControl);
      pumpMode = MODE_MANUAL;
      modesDirty = true;
      setPump(false);
    } else if (message == "AUTO") {
      if (pumpMode != MODE_AUTO) queueClearRetained(topicPumpControl);
      pumpMode = MODE_AUTO;
      modesDirty = true;
      Serial.println("[PUMP] 切换到自动控制");
      checkWaterLevel();
    } else if (message == "MANUAL") {
      // 手动模式：按钮/指令为 MANUAL → 进入手动控制，挂起自动动作。
      // 关键语义：自动触发条件（如水位变 LOW）在手动模式下不执行，
      // 只有界面手动点击 ON/OFF 才执行动作。
      if (pumpMode != MODE_MANUAL) queueClearRetained(topicPumpControl);
      pumpMode = MODE_MANUAL;
      modesDirty = true;
      Serial.println("[PUMP] 切换到手动控制，自动动作挂起");
    }
    return;
  }

  // 氧气控制
  if (topicStr == topicOxygenControl) {
    if (controlThrottle(message, lastOxygenControl)) return;  // 防回环+消抖
    if (message == "ON") setOxygen(true);
    else if (message == "OFF") setOxygen(false);
    return;
  }

  // 喂食控制
  if (topicStr == topicFoodControl) {
    if (controlThrottle(message, lastFoodControl)) return;  // 防回环+消抖
    if (message == "ON") {
      startFeeding();
    }
    // OFF指令忽略，喂食完成后自动OFF
    return;
  }

  // 喂食速度
  if (topicStr == topicFeedspeed) {
    int v = message.toInt();
    if (v > 0 && v <= 1000) {
      feedDt = v;
      Serial.printf("[FOOD] 喂食速度更新为 %d ms\n", v);
    }
    return;
  }

  // 水位监测间隔（分钟）
  if (topicStr == topicWaterInterval) {
    unsigned long v = message.toInt();
    if (v > 0 && v <= 1440) {
      waterIntervalMin = v;
      Serial.printf("[WATER] 水位监测间隔更新为 %lu 分钟\n", v);
    }
    return;
  }
}

// ==================== MQTT重连（非阻塞） ====================
// 非阻塞重连：每次调用至多发起一次连接尝试，失败后立即返回 loop()，5秒后再试。
// 原阻塞版(while死循环)在 broker 掉线期间会卡死 loop()，水位检测/自动停泵保护/
// 喂食全部停摆——若水泵正ON将无法在高位停泵（水箱溢出风险）。
// 改为非阻塞后，掉线期间自动控制照常执行；publishUnitState 内部已用
// client.connected() 跳过发布，重连成功后统一补报真实状态。
// 说明：client.connect() 在 WiFi 正常但 broker 主机不可达时内部最长阻塞约5s
// （其等待循环调用 delay(1) 会喂软 WDT，不会触发复位），期间水位轮询最多延迟
// 一个周期；WiFi 本身掉线时下方直接 return，不发起尝试、无阻塞。
void reconnect() {
  if (client.connected()) return;
  if (WiFi.status() != WL_CONNECTED) return;   // WiFi未连上，本轮跳过（SDK自动重连WiFi）
  // 距上次尝试不足5秒：不阻塞，直接返回
  static unsigned long lastAttempt = 0;
  unsigned long now = millis();
  if (lastAttempt != 0 && now - lastAttempt < 5000) return;
  lastAttempt = now;

  Serial.println("[MQTT] 尝试连接...");
  String clientId = "ESP8266-" + String(deviceGroupId) + "-" + String(random(0xFFFF), HEX);

  if (client.connect(clientId.c_str(), mqttUser, mqttPassword)) {
    Serial.println("MQTT连接成功");
    for (int i = 0; i < TOPIC_SUB_COUNT; i++) {
      if (subscribeTopics[i].length() == 0) continue;
      client.subscribe(subscribeTopics[i].c_str());
      Serial.printf("[MQTT] 已订阅: %s\n", subscribeTopics[i].c_str());
    }
    publishHeartbeat();
    // 水位状态仅在跳变时发布，MQTT 连接成功后主动上报一次当前水位（retain），
    // 确保 broker 始终保有最新水位快照，服务端/App 启动或 broker 重启后也能读到真实值而非 unknown。
    reportWaterLevel();
    // 掉线期间自动控制可能已改变设备状态（如高位停泵），而发布当时被
    // client.connected() 跳过。重连成功后补报全部单元真实状态（retain），
    // 覆盖 broker 上残留的 stale retained，保证云端与设备一致。
    publishUnitState(topicFanState, fanOn ? "ON" : "OFF");
    publishUnitState(topicPumpState, pumpOn ? "ON" : "OFF");
    publishUnitState(topicOxygenState, oxygenOn ? "ON" : "OFF");
    publishUnitState(topicFoodState, feedingActive ? "ON" : "OFF");
    if (tempValue > -50.0) publishUnitState(topicTempSensorState, String(tempValue, 1));
  } else {
    // 非阻塞：不 delay 等待，直接返回 loop() 继续执行水位检测/喂食等
    Serial.printf("[MQTT] 连接失败 rc=%d，5秒后重试（期间自动控制继续运行）\n", client.state());
  }
}

// ==================== 版本号比较 (x.y.z) ====================
int compareVersion(const String& a, const String& b) {
  int av[3] = {0}, bv[3] = {0};
  sscanf(a.c_str(), "%d.%d.%d", &av[0], &av[1], &av[2]);
  sscanf(b.c_str(), "%d.%d.%d", &bv[0], &bv[1], &bv[2]);
  for (int i = 0; i < 3; i++) {
    if (av[i] != bv[i]) return (av[i] > bv[i]) ? 1 : -1;
  }
  return 0;
}

// ==================== 方式一：HTTP自动拉取升级 ====================
void checkHttpOta() {
  // 防重入：同一次持续期只允许一次检查。OTA 的 WiFiClient+HTTP GET 会占用 TCP 会话，
  // 若与 WiFi 固件收发包/扫描并发执行易在固件层（hostap_input/wpa/scan）触发出错（Exception(28)）。
  if (otaChecking) {
    Serial.println("[OTA] 上次检查仍在进行，跳过");
    return;
  }
  otaChecking = true;

  WiFiClient wc;
  HTTPClient http;
  http.setTimeout(3000);   // 3 秒超时快速返回，避免长时间占用连接占 CPU

  Serial.print("[OTA] 检查固件版本...");
  if (!http.begin(wc, otaVersionUrl)) {
    http.end();
    Serial.println("URL无效，跳过OTA检查");
    otaChecking = false;
    return;
  }
  int code = http.GET();
  ESP.wdtFeed();   // HTTP GET 可能阻塞至 3s 超时，立即喂狗防 Soft WDT
  if (code != 200) {
    http.end();
    Serial.printf("服务器不可达(%d)，跳过OTA检查\n", code);
    otaChecking = false;
    return;
  }
  // 限长读取版本号：正常版本号（x.y.z）很短且有 Content-Length。
  // 若无 Content-Length(-1，可能被错误路由到 chunked 大响应) 或长度超过 128 字节
  // （如误返回固件下载页/大 JSON），getString() 会一次性分配整个响应体导致堆耗尽崩溃。
  int verLen = http.getSize();
  if (verLen < 0 || verLen > 128) {
    http.end();
    Serial.printf("[OTA] 版本响应长度异常(%d)，跳过OTA检查\n", verLen);
    otaChecking = false;
    return;
  }
  String remoteVersion = http.getString();
  remoteVersion.trim();
  ESP.wdtFeed();   // 响应读取完成，喂狗
  http.end();

  Serial.printf("服务器版本 %s，本地版本 %s\n", remoteVersion.c_str(), FW_VERSION);
  if (compareVersion(remoteVersion, FW_VERSION) > 0) {
    Serial.println("[OTA] 发现新版本，开始下载固件升级...");
    otaChecking = false;   // 下载前先释放检查标志，避免长下载期间误判
    t_httpUpdate_return ret = ESPhttpUpdate.update(wc, otaBinUrl);
    switch (ret) {
      case HTTP_UPDATE_FAILED:
        Serial.printf("固件下载失败: %s，继续正常流程\n", ESPhttpUpdate.getLastErrorString().c_str());
        break;
      case HTTP_UPDATE_NO_UPDATES:
        Serial.println("服务器无可用更新，继续正常流程");
        break;
      case HTTP_UPDATE_OK:
        Serial.println("升级成功，重启中...");
        break;
    }
    return;
  }

  Serial.println("[OTA] 已是最新版本，无需升级");
  otaChecking = false;
}

// ==================== 模式持久化（EEPROM） ====================
// 目的：设备在 AUTO/MANUAL 间切换后，若发生重启（wdt reset/断电/OTA），
//       风扇/水泵的模式不丢失，仍保持用户最后的选择，避免"手动模式重启后回退自动"导致自动动作再次执行。
void saveModesToEeprom() {
  EEPROM.begin(EEPROM_SIZE);
  EEPROM.write(EE_FAN_MODE, (byte)(fanMode & 0xFF));
  EEPROM.write(EE_PUMP_MODE, (byte)(pumpMode & 0xFF));
  EEPROM.commit();
  EEPROM.end();
  modesDirty = false;
}

void loadModesFromEeprom() {
  EEPROM.begin(EEPROM_SIZE);
  byte f = EEPROM.read(EE_FAN_MODE);
  byte p = EEPROM.read(EE_PUMP_MODE);
  EEPROM.end();
  // 校验有效值（0=AUTO 1=MANUAL），无效则保持默认AUTO
  if (f == MODE_AUTO || f == MODE_MANUAL) { fanMode = (int)f; Serial.printf("[EEPROM] 恢复风扇模式: %d\n", fanMode); }
  if (p == MODE_AUTO || p == MODE_MANUAL) { pumpMode = (int)p; Serial.printf("[EEPROM] 恢复水泵模式: %d\n", pumpMode); }
}

// ==================== setup ====================
void setup() {
  Serial.begin(115200);
  delay(100);
  Serial.println("\n[INFO] ESP12S 小丑鱼缸控制器启动...");
  Serial.printf("[INFO] 固件版本: %s\n", FW_VERSION);

  // 初始化引脚
  pinMode(FAN_PIN, OUTPUT);
  digitalWrite(FAN_PIN, LOW);
  pinMode(PUMP_PIN, OUTPUT);
  digitalWrite(PUMP_PIN, LOW);
  pinMode(OXY_PIN, OUTPUT);
  digitalWrite(OXY_PIN, LOW);
  pinMode(HIGH_WATER_PIN, INPUT);
  pinMode(LOW_WATER_PIN, INPUT);

  // 开机恢复持久化的模式（AUTO/MANUAL），保证重启后不丢失用户选择
  loadModesFromEeprom();

  // 温度传感器
  tempSensors.begin();
  // 非阻塞异步温度：只在发出转换命令时不等待，下个周期读取结果。
  // 避免 750ms 同步转换阻塞 loop，导致补水高频轮询叠加时触发 Soft WDT reset。
  tempSensors.setWaitForConversion(false);
  // 诊断：探测 OneWire 总线上的 DS18B20 设备数量（辅助区分硬件未接 vs 软件读取异常）
  {
    uint8_t addr[8];
    int found = 0;
    oneWire.reset_search();
    while (oneWire.search(addr)) {
      if (OneWire::crc8(addr, 7) == addr[7]) {
        found++;
        Serial.printf("[TEMP] 探测到DS18B20设备: 地址=");
        for (int b = 0; b < 8; b++) Serial.printf("%02X", addr[b]);
        Serial.println();
      }
    }
    Serial.printf("[TEMP] OneWire总线DS18B20设备数: %d\n", found);
  }

  // 构建主题
  buildTopics();

  // 连接WiFi
  setupWiFi();

  // 配置MQTT
  client.setServer(mqttServer, mqttPort);
  client.setCallback(callback);
  // 放大收发缓冲与缩短保活，降低回调/发包并发导致 pubsubclient 内部 _buffer 越界(StoreProhibited)的概率
  client.setBufferSize(512);
  client.setKeepAlive(45);

  // ===== OTA配置 =====
  ArduinoOTA.setHostname(deviceGroupId);

  if (!MDNS.begin("esp8266")) {
    Serial.println("MDNS初始化失败");
  } else {
    Serial.println("MDNS初始化成功");
  }

  ArduinoOTA.onStart([]() {
    Serial.println("OTA更新开始，关闭执行中的喂食");
  });

  ArduinoOTA.onEnd([]() {
    Serial.println("\nOTA更新完成");
  });

  ArduinoOTA.onProgress([](unsigned int progress, unsigned int total) {
    Serial.printf("OTA进度: %u%%\r", (progress / (total / 100)));
  });

  ArduinoOTA.onError([](ota_error_t error) {
    Serial.printf("OTA错误[%u]: ", error);
    if (error == OTA_AUTH_ERROR) Serial.println("认证失败");
    else if (error == OTA_BEGIN_ERROR) Serial.println("开始失败");
    else if (error == OTA_CONNECT_ERROR) Serial.println("连接失败");
    else if (error == OTA_RECEIVE_ERROR) Serial.println("接收失败");
    else if (error == OTA_END_ERROR) Serial.println("结束失败");
  });

  ArduinoOTA.begin();
  Serial.println("OTA服务已启动");

  // 说明：初始状态上报不在 setup 进行——此时 MQTT 尚未连接，publishUnitState 会因
  // client.connected()=false 全部跳过（历史上此处的上报从未真正发出，属死代码，已移除）。
  // 实际初始上报由 loop 的 modesSettled 对账完成（含上下限阈值补发），重连时另有补报。

  Serial.println("[INFO] Setup完成");
}

// ==================== loop ====================
void loop() {
  // 软看门狗喂狗：弱网/mqtt 收包阻塞可能导致 loop 单轮耗时接近软 WDT(约8s) 阈值，
  // 运行数小时后 WiFi 收包路径一旦卡住就会 rst cause:4(Soft WDT reset)。
  // 每轮最先喂狗，避免长路径(OTA/HTTP/MQTT 收发)叠加后触发软看门狗复位。
  ESP.wdtFeed();

  ArduinoOTA.handle();

  // 非阻塞重连：失败时本轮立即返回（内部5秒节流），下方水位检测/喂食继续执行
  if (!client.connected()) {
    reconnect();
  }
  // 维持 MQTT 收发处理（OTA 检查已改为独立计时，不再依赖这里的收发刷新错峰基准）
  client.loop();

  // 非阻断喂食执行
  updateFeeding();

  // 回调期间标记的“清retained”在此(回调返回后)延迟发布，避免回调内二次publish重入越界
  flushPendingClear();
  // 回调内暂存的状态发布（setFan/setPump/checkWaterLevel 触发）在此统一真正发布，杜绝回调重入
  flushDeferredPublish();

  // 模式上报（retained）：风扇/水泵模式一变化立即上报（开机首轮恢复EEPROM后也会发布一次），
  // 服务端订阅 iot/device/+/mode 同步 devices.json 的 modeManual，自愈两端模式失步。
  // 仅在 MQTT 已连接时上报并更新已上报标记，断网期间的模式变化待重连后补报。
  static int lastFanModeSent = -1;
  static int lastPumpModeSent = -1;
  if (client.connected() && (fanMode != lastFanModeSent || pumpMode != lastPumpModeSent)) {
    reportModes();
    lastFanModeSent = fanMode;
    lastPumpModeSent = pumpMode;
  }

  // 模式已变更（回调内标记）：在 loop 上下文统一写 EEPROM，避免回调内阻塞写 flash
  if (modesDirty) saveModesToEeprom();

  unsigned long now = millis();

  // 开机模式对账：连接后等 retained 配置送达（或 3s 超时兜底），再首读温度/水位。
  // 目的：1) 先把云端的手动/自动模式、上下限解析到位，避免先用默认AUTO动作、随后又被改为manual；
  //       2) 对账补发一次 FAN/PUMP/OXYGEN/FOOD 真实状态，纠正云端保留的 stale 状态（如风扇并未开却显示ON）。
  static bool modesSettled = false;
  static unsigned long settleStart = 0;
  if (!modesSettled) {
    if (settleStart == 0) settleStart = now;
    if (bootMsgReceived || (now - settleStart >= 3000)) {
      modesSettled = true;
      publishUnitState(topicFanState, fanOn ? "ON" : "OFF");
      publishUnitState(topicPumpState, pumpOn ? "ON" : "OFF");
      publishUnitState(topicOxygenState, oxygenOn ? "ON" : "OFF");
      publishUnitState(topicFoodState, "OFF");
      // 补发当前上下限阈值（retain，1.0.21+）：setup 阶段 MQTT 未连接，历史上的
      // "初始上报默认阈值"从未真正发出（死代码已移除）；在此补发当前生效值，
      // 保证全新设备/broker retained 清空后云端也能拿到设备阈值。
      // 发布到自身订阅的 datasetting 主题会收到自身回声，回调幂等解析，无回环。
      publishUnitState(topicTempHigh, String(tempHigh, 1));
      publishUnitState(topicTempLow, String(tempLow, 1));
      Serial.println("[BOOT] 状态对账完成，开始自动控制");
    }
  }

  // 运行期堆余量监控：记录最低剩余堆，每60秒回报。
  // 用于在内存损坏/泄漏导致崩溃前给出警示（配合后续定位）。
  static uint32_t heapMin = ESP.getFreeHeap();
  uint32_t freeHeap = ESP.getFreeHeap();
  if (freeHeap < heapMin) heapMin = freeHeap;

  // 定时读取温度并控制（每 tempIntervalMs）
  static unsigned long lastTempRead = 0;
  static bool tempChecked = false;                  // 启动后立即发首次转换命令，避免等满一个周期
  static bool firstTempReadDone = false;            // 首个真实读数是否已完成
  // 冷启动首报加速：首次发转换命令后，约1.5s即读取首个真实值（或disconnect）并上报，
  // 不必等满一个 tempIntervalMs(=30分钟)，便于验收/排查即时看到温度或故障状态。
  bool fastFirstRead = !firstTempReadDone && temperatureRequested && (now - lastTempRead >= 1500);
  if ((modesSettled && !tempChecked) || now - lastTempRead >= tempIntervalMs || fastFirstRead) {
    tempChecked = true;
    lastTempRead = now;
    bool didRead = readTempAndControl();
    // 若本周期真正读取到并上报了数值 → 首报完成，随后按正常 tempIntervalMs 周期走
    if (didRead) firstTempReadDone = true;
  }

  // 水位检测与供水控制（补水期间每800ms，停泵后按 水位监测间隔(分钟)）
  static unsigned long lastWaterCheck = 0;
  static bool waterChecked = false;               // 启动后立即读一次水位，避免等满一个周期
  unsigned long waterInterval = pumpOn ? WATER_FAST_MS : (waterIntervalMin * 60000UL);
  if ((modesSettled && !waterChecked) || now - lastWaterCheck >= waterInterval) {
    waterChecked = true;
    lastWaterCheck = now;
    checkWaterLevel();
    // 停泵周期轮询点：无条件重发当前水位 retained，保证云端/前端即使掉线重连也拿到最新真值。
    // 补水(800ms)期间跳变去重已足够，不重复强制重发以免消息风暴。
    if (!pumpOn) reportWaterLevel();
  }

  // 每60秒：状态+心跳
  static unsigned long lastPublish = 0;
  if (now - lastPublish >= 60000) {
    lastPublish = now;

    publishHeartbeat();

    Serial.printf("[HEAP] 剩余=%u 历史最低=%u\n", freeHeap, heapMin);
  }

  // OTA 独立计时：到达固定间隔即检查，与 MQTT 收发/心跳完全解耦。
  // 不再用"距上次MQTT活动<1.5s就跳过"的错峰判断——周期上报会持续刷新该基准导致 OTA 永远被跳过。
  static unsigned long lastOtaCheck = 0;
  if (now - lastOtaCheck >= (unsigned long)OTA_CHECK_HEARTBEATS * 60000UL) {
    lastOtaCheck = now;
    checkHttpOta();
  }
}