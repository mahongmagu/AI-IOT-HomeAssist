/*
 * ESP12F 空调控制器 AC01
 *
 * 系统架构：
 *   ESP12F做控制端，DeepSleep定时唤醒联网处理MQTT手动控制指令；
 *   舵机完全由手动指令（ON/OFF）控制，不再根据温度自动动作；
 *   状态和参数保存在RTC内存，DeepSleep重启不丢失，断电丢失
 *
 * 手动控制（低功耗设备离线时间长，服务端以retained发布指令，唤醒订阅时收到）：
 *   ON   舵机从起始角度运动到终止角度（完整往返一次），设备状态置为ON
 *   OFF  舵机从终止角度返回起始角度（完整往返一次），设备状态置为OFF
 *   设备处理指令后立即清除retained防止重复执行
 *   QUERY 上报kg01当前状态（ON/OFF）
 *
 * ESP12F硬件要求：
 *   GPIO16 杜邦线直连 RST，原生支持DeepSleep定时唤醒
 *   舵机信号线：GPIO5
 *   舵机必须独立5V供电，GND与ESP12F共地，不要用3.3V驱动舵机电源
 *
 * 公共依赖库：
 *   PubSubClient      MQTT客户端
 *   Servo             ESP8266内核自带
 *   ArduinoOTA        ESP8266内核自带（手动OTA升级）
 *   ESP8266HTTPClient ESP8266内核自带（HTTP拉取OTA）
 *
 * OTA升级（DeepSleep睡眠期间无法OTA，只能利用唤醒窗口）：
 *   方式一（自动，默认开启）：每次唤醒HTTP拉取检查服务器固件版本，
 *     发现新版本自动下载升级并重启，无需人工干预
 *     OTA服务: server-control-tcp.js挂载的OTA路由，端口用.env的CONTROL_SERVICE_PORT
 *     固件存放: iot-web-ai/v11/OTA/firmware/keting-AC-23343313_kg01-6432/
 *   方式二（手动备用）：向 iot/device/keting-AC-23343313_kg01-6432/control
 *     发布retained消息"OTA"，设备保持唤醒3分钟，
 *     Arduino IDE 工具->端口 选择网络端口 esp12f-ac01 上传固件
 *     上传完成自动重启（RTC参数保留），超时则恢复DeepSleep
 */

#include <ESP8266WiFi.h>
#include <PubSubClient.h>
#include <Servo.h>
#include <ArduinoOTA.h>
#include <ESP8266HTTPClient.h>
#include <ESP8266httpUpdate.h>

// ========== WiFi配置 ==========
const char* ssid = "<your-WIFI>";
const char* password = "<your-Password>";

// ========== MQTT配置 ==========
const char* mqttServer = "<your-IP>";
const int mqttPort = 1883;
const char* mqttUser = "<your-user-ID>";
const char* mqttPassword = "<your-Password>";

// ========== HTTP OTA配置 ==========
// OTA地址 = .env的SERVER_IP(<your-IP>) + CONTROL_SERVICE_PORT(3002)
const char* FW_VERSION    = "1.6.0";  // 当前固件版本号，每次发布新固件时递增（1.6.0: 移除温度传感器与温度上下限，完全改手动控制）
const char* otaVersionUrl = "http://<your-IP>:3002/ota/keting-AC-23343313/version";      // 版本检查接口
const char* otaBinUrl     = "http://<your-IP>:3002/ota/keting-AC-23343313/firmware.bin"; // 固件下载地址

// ========== 设备ID ==========
const char* kg01Id       = "keting-AC-23343313_kg01-6432";
const char* startAngleId = "keting-AC-23343313_qishijiaodu-9064";
const char* endAngleId   = "keting-AC-23343313_zhongzhijiaodu-1986";
const char* wakeupTimeId = "keting-AC-23343313_huanxingshijian-7645";
// 心跳单元ID（lowPower设备专用，服务端以此作为唯一离线判定信号源；retain恒为false）
const char* heartbeatId  = "keting-AC-23343313-heartbeat";

// ========== 引脚定义 ==========
const int SERVO_PIN = 5;  // ESP12F GPIO5 连接舵机信号线

// ========== RTC内存 ==========
#define RTC_MEM_ADDR 0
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

// RTC内存结构（32位对齐，DeepSleep重启不丢失，断电丢失）
struct RtcData {
  uint32_t magic;        // 魔数，判断RTC内存是否有效
  uint32_t wakeupTime;   // 唤醒时间（分钟）
  uint32_t startAngle;   // 起始角度
  uint32_t endAngle;     // 终止角度
  uint32_t manualState;  // 手动控制状态（ManualState枚举）
};

// ========== 默认参数（与devices.json保持一致）=========
int   startAngle = 30;
int   endAngle   = 90;
int   wakeupTime = 5;  // 分钟

// ========== 全局变量 ==========
bool  g_otaMode = false;      // 是否收到OTA升级指令
int   manualState = STATE_OFF; // 手动控制状态（RTC持久化，跨唤醒周期保留）
ManualCommand g_manualCmd = CMD_NONE; // 本次唤醒收到的手动指令

// 参数更新标志（标记是否从MQTT收到了新参数）
bool g_startAngleUpdated = false;
bool g_endAngleUpdated   = false;
bool g_wakeupTimeUpdated = false;

Servo myservo;
WiFiClient espClient;
PubSubClient client(espClient);

// 主题字符串（运行时构建）
String topicKg01Control;        // kg01控制主题（接收ON/OFF/QUERY/OTA）
String topicKg01State;          // kg01状态主题（发布ON/OFF/OTA）
String topicStartAngle;         // 起始角度datasetting（双向）
String topicEndAngle;           // 终止角度datasetting（双向）
String topicWakeupTime;         // 唤醒时间datasetting（双向）
String topicHeartbeat;         // 心跳主题（发布，retain恒为false，服务端离线判定）

// ========== 构建主题字符串 ==========
void buildTopics() {
  topicKg01Control       = String("iot/device/") + String(kg01Id) + "/control";
  topicKg01State         = String("iot/device/") + String(kg01Id) + "/state";
  topicStartAngle        = String("iot/device/") + String(startAngleId) + "/datasetting";
  topicEndAngle          = String("iot/device/") + String(endAngleId) + "/datasetting";
  topicWakeupTime        = String("iot/device/") + String(wakeupTimeId) + "/datasetting";
  topicHeartbeat         = String("iot/device/") + String(heartbeatId) + "/heartbeat";
}

// ========== RTC内存读写 ==========
void readRtcData(RtcData& data) {
  uint32_t buf[8] = {0};
  ESP.rtcUserMemoryRead(RTC_MEM_ADDR, buf, sizeof(buf));
  memcpy(&data, buf, sizeof(RtcData));
}

void writeRtcData(const RtcData& data) {
  uint32_t buf[8] = {0};
  memcpy(buf, &data, sizeof(RtcData));
  ESP.rtcUserMemoryWrite(RTC_MEM_ADDR, buf, sizeof(buf));
}

// 从RTC内存恢复参数（如果magic匹配）
void restoreFromRtc() {
  RtcData data;
  readRtcData(data);

  if (data.magic == RTC_MAGIC) {
    wakeupTime = (int)data.wakeupTime;
    startAngle = (int)data.startAngle;
    endAngle   = (int)data.endAngle;
    manualState = (int)data.manualState;
    if (manualState < STATE_OFF || manualState > STATE_ON) manualState = STATE_OFF;
    Serial.print("从RTC内存恢复参数成功，当前状态: ");
    Serial.println(manualState == STATE_ON ? "ON" : "OFF");
  } else {
    Serial.println("RTC内存无效，使用默认参数");
  }
}

// 保存参数到RTC内存
void saveToRtc(int state) {
  RtcData data;
  data.magic       = RTC_MAGIC;
  data.wakeupTime  = (uint32_t)wakeupTime;
  data.startAngle  = (uint32_t)startAngle;
  data.endAngle    = (uint32_t)endAngle;
  data.manualState = (uint32_t)state;
  writeRtcData(data);
  Serial.println("参数已保存到RTC内存");
}

// ========== WiFi连接 ==========
bool connectWifi() {
  // DeepSleep唤醒是冷启动，WiFi模块处于初始关闭状态（非forceSleep），
  // 不需要forceSleepWake()，改为显式设置站点模式
  WiFi.mode(WIFI_STA);
  delay(100);  // 等待射频芯片就绪
  WiFi.begin(ssid, password);
  Serial.print("连接WiFi");
  int cnt = 0;
  // 超时改为50次×200ms=10秒，冷启动连接WiFi+DHCP需要较长时间
  while (WiFi.status() != WL_CONNECTED && cnt < 50) {
    delay(200);
    Serial.print(".");
    cnt++;
  }
  if (WiFi.status() == WL_CONNECTED) {
    Serial.println(" 成功");
    return true;
  }
  Serial.println(" 失败");
  return false;
}

// 关闭WiFi降低功耗
void closeWifi() {
  client.disconnect();
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
  WiFi.forceSleepBegin();
  delay(10);
}

// ========== HTTP OTA自动升级（每次唤醒拉取检查）==========
// 版本号比较: a>b返回1, a==b返回0, a<b返回-1（支持x.y.z格式）
int compareVersion(const String& a, const String& b) {
  int av[3] = {0}, bv[3] = {0};
  sscanf(a.c_str(), "%d.%d.%d", &av[0], &av[1], &av[2]);
  sscanf(b.c_str(), "%d.%d.%d", &bv[0], &bv[1], &bv[2]);
  for (int i = 0; i < 3; i++) {
    if (av[i] != bv[i]) return (av[i] > bv[i]) ? 1 : -1;
  }
  return 0;
}

// 每次唤醒检查服务器固件版本，发现新版本则下载升级并自动重启
// 服务器不可达或已是最新版本时静默跳过，不影响正常温控流程
void checkHttpOta() {
  WiFiClient wc;
  HTTPClient http;

  Serial.print("检查固件版本...");
  if (!http.begin(wc, otaVersionUrl)) {
    Serial.println("URL无效，跳过OTA检查");
    return;
  }
  int code = http.GET();
  if (code != 200) {
    http.end();
    Serial.printf("服务器不可达(%d)，跳过OTA检查\n", code);
    return;
  }
  String remoteVersion = http.getString();
  remoteVersion.trim();
  http.end();

  Serial.print("服务器版本 ");
  Serial.print(remoteVersion);
  Serial.print("，本地版本 ");
  Serial.println(FW_VERSION);

  if (compareVersion(remoteVersion, FW_VERSION) <= 0) {
    Serial.println("已是最新版本，无需升级");
    return;
  }

  Serial.println("发现新版本，开始下载固件升级...");
  t_httpUpdate_return ret = ESPhttpUpdate.update(wc, otaBinUrl);
  // 升级成功时ESP8266httpUpdate直接重启，不会执行到这里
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
}

// ========== MQTT回调 ==========
void callback(char* topic, byte* payload, unsigned int length) {
  String topicStr(topic);
  String message;
  for (unsigned int i = 0; i < length; i++) {
    message += (char)payload[i];
  }

  Serial.print("收到消息 [");
  Serial.print(topicStr);
  Serial.print("] ");
  Serial.println(message);

  // 起始角度
  if (topicStr == topicStartAngle) {
    int v = message.toInt();
    if (v >= 0 && v <= 180) {
      startAngle = v;
      g_startAngleUpdated = true;
    }
    return;
  }

  // 终止角度
  if (topicStr == topicEndAngle) {
    int v = message.toInt();
    if (v >= 0 && v <= 180) {
      endAngle = v;
      g_endAngleUpdated = true;
    }
    return;
  }

  // 唤醒时间
  if (topicStr == topicWakeupTime) {
    int v = message.toInt();
    if (v > 0 && v <= 1440) {
      wakeupTime = v;
      g_wakeupTimeUpdated = true;
    }
    return;
  }

  // kg01控制指令
  if (topicStr == topicKg01Control) {
    if (message == "QUERY") {
      // 上报kg01当前状态
      Serial.println("收到QUERY指令，上报kg01当前状态");
      publishKg01State(manualState == STATE_ON ? "ON" : "OFF");
    } else if (message == "OTA") {
      // OTA升级指令：清除retained命令（防止下次唤醒重复进入），标记进入OTA模式
      Serial.println("收到OTA指令，本唤醒周期将保持在线等待固件上传");
      client.publish(topicKg01Control.c_str(), "", true);  // 发布空payload清除retained
      g_otaMode = true;
    } else if (message == "ON" || message == "OFF") {
      // 手动控制指令：服务端以retained发布（低功耗设备离线时间长），
      // 处理前先清除retained防止下次唤醒重复执行
      client.publish(topicKg01Control.c_str(), "", true);
      if (message == "ON")       g_manualCmd = CMD_ON;
      else                       g_manualCmd = CMD_OFF;
      Serial.printf("收到手动指令 %s，将在参数同步后执行\n", message.c_str());
    }
  }
}

// ========== 发布参数到MQTT（retained，同步前端显示）==========
void publishAllParams() {
  if (!client.connected()) return;

  // 起始角度
  client.publish(topicStartAngle.c_str(), String(startAngle).c_str(), true);
  // 终止角度
  client.publish(topicEndAngle.c_str(), String(endAngle).c_str(), true);
  // 唤醒时间
  client.publish(topicWakeupTime.c_str(), String(wakeupTime).c_str(), true);

  Serial.println("已发布所有参数到MQTT服务端");
}

// 发布心跳（lowPower设备专用，服务端唯一离线判定信号源；返回是否成功）
// 关键：retain必须为false——心跳是瞬时在线信号，若retained会在服务端重连时被broker重放，造成离线误判
bool publishHeartbeat() {
  if (!client.connected()) {
    Serial.printf("发布心跳失败: MQTT未连接 (state=%d)\n", client.state());
    return false;
  }
  // payload固定为"1"（与devices.json中heartbeat单元的status一致），服务端只看是否收到该主题
  if (client.publish(topicHeartbeat.c_str(), "1", false)) {
    Serial.println("已发布心跳");
    return true;
  }
  Serial.printf("发布心跳失败: publish返回false (state=%d, buffer剩余=%u)\n",
                client.state(), client.getBufferSize());
  return false;
}

// 发布kg01状态（返回是否成功；失败时输出失败原因用于调试）
bool publishKg01State(const String& state) {
  if (!client.connected()) {
    Serial.printf("发布kg01状态失败: MQTT未连接 (state=%d)\n", client.state());
    return false;
  }
  // kg01开关状态是持久运行状态（ON/OFF/OTA），retained确保：
  // 1. 低功耗设备DeepSleep期间，前端打开能看到最后确认的开关状态
  // 2. 服务端重启后从broker恢复设备状态
  // 3. OTA瞬时状态安全：超时后publishKg01State("OFF")覆盖，升级成功后新固件正常状态覆盖
  bool ok = client.publish(topicKg01State.c_str(), state.c_str(), true);
  if (ok) {
    Serial.print("发布kg01状态: ");
    Serial.println(state);
  } else {
    Serial.printf("发布kg01状态失败: publish返回false (state=%d, buffer剩余=%u)\n",
                  client.state(), client.getBufferSize());
  }
  return ok;
}

// ========== 舵机动作：从起始角度运动到终止角度 ==========
void servoAction(int fromAngle, int toAngle) {
  Serial.printf("舵机动作: %d° → %d°\n", fromAngle, toAngle);

  myservo.attach(SERVO_PIN);
  myservo.write(fromAngle);
  delay(300);  // 等待舵机到达起始位置

  if (fromAngle < toAngle) {
    for (int pos = fromAngle; pos <= toAngle; pos += 5) {
      myservo.write(pos);
      delay(10);
    }
  } else if (fromAngle > toAngle) {
    for (int pos = fromAngle; pos >= toAngle; pos -= 5) {
      myservo.write(pos);
      delay(10);
    }
  }

  delay(300);  // 等待舵机到达终点
  myservo.detach();  // 释放PWM降低功耗

  Serial.println("舵机动作完成");
}

// ========== MQTT连接与订阅 ==========
bool connectMqtt() {
  client.setServer(mqttServer, mqttPort);
  client.setCallback(callback);

  String clientId = "ESP12F-AC01-" + String(random(0xffff), HEX);
  Serial.print("连接MQTT...");

  int cnt = 0;
  while (!client.connected() && cnt < 15) {
    if (client.connect(clientId.c_str(), mqttUser, mqttPassword)) {
      Serial.println(" 成功");

      // 订阅参数datasetting主题（获取前端修改的retained消息）
      client.subscribe(topicStartAngle.c_str());
      client.subscribe(topicEndAngle.c_str());
      client.subscribe(topicWakeupTime.c_str());

      // 订阅kg01控制主题
      client.subscribe(topicKg01Control.c_str());

      Serial.println("已订阅所有主题");
      return true;
    }
    delay(300);
    cnt++;
    Serial.print(".");
  }

  Serial.println(" 失败");
  return false;
}

// 等待并处理MQTT消息（超时毫秒）
void processMqttMessages(unsigned long timeoutMs) {
  unsigned long start = millis();
  while (millis() - start < timeoutMs) {
    client.loop();
    delay(10);
  }
}

// ========== OTA模式：保持唤醒等待固件上传 ==========
// DeepSleep睡眠期间CPU和射频断电，无法OTA，只能利用唤醒后的在线窗口升级
#define OTA_HOLD_TIMEOUT_MS 180000UL  // OTA窗口保持3分钟

void enterOtaMode() {
  Serial.println("\n==== 进入OTA模式，保持唤醒3分钟等待固件上传 ====");
  Serial.print("OTA主机名: esp12f-ac01  IP: ");
  Serial.println(WiFi.localIP());
  Serial.println("请在Arduino IDE 工具->端口 选择网络端口上传固件");

  // 发布OTA状态到kg01 state主题（前端可见设备处于升级模式）
  publishKg01State("OTA");

  ArduinoOTA.setHostname("esp12f-ac01");
  ArduinoOTA.onStart([]() {
    String type = (ArduinoOTA.getCommand() == U_FLASH) ? "程序固件" : "文件系统";
    Serial.println("OTA开始上传: " + type);
  });
  ArduinoOTA.onProgress([](unsigned int progress, unsigned int total) {
    Serial.printf("OTA进度: %u%%\r", (progress * 100) / total);
  });
  ArduinoOTA.onEnd([]() {
    Serial.println("\nOTA上传完成，重启加载新固件...");
  });
  ArduinoOTA.onError([](ota_error_t error) {
    Serial.printf("\nOTA错误[%u]: ", error);
    if (error == OTA_AUTH_ERROR) Serial.println("认证失败");
    else if (error == OTA_BEGIN_ERROR) Serial.println("开始失败");
    else if (error == OTA_CONNECT_ERROR) Serial.println("连接失败");
    else if (error == OTA_RECEIVE_ERROR) Serial.println("接收失败");
    else if (error == OTA_END_ERROR) Serial.println("结束失败");
  });
  ArduinoOTA.begin();

  unsigned long start = millis();
  while (millis() - start < OTA_HOLD_TIMEOUT_MS) {
    ArduinoOTA.handle();
    client.loop();  // 保持MQTT在线
    delay(10);
  }

  // 超时未收到固件，恢复状态显示并返回主流程进入DeepSleep
  Serial.println("\nOTA窗口超时，未收到固件");
  publishKg01State("OFF");
}

// ========== 手动控制指令处理 ==========
// 低功耗设备离线时间长，指令由服务端以retained发布，唤醒订阅时收到后在此执行
// 收到ON指令：舵机从起始角度运动到终止角度（完整往返一次），状态置为ON
// 收到OFF指令：舵机从终止角度返回起始角度（完整往返一次），状态置为OFF
void handleManualCommand() {
  if (g_manualCmd == CMD_ON) {
    Serial.println("执行手动ON：舵机完整往返一次（起始→终止→起始），状态置为ON");
    publishKg01State("ON");
    servoAction(startAngle, endAngle);
    servoAction(endAngle, startAngle);
    manualState = STATE_ON;
  } else if (g_manualCmd == CMD_OFF) {
    Serial.println("执行手动OFF：舵机完整往返一次（起始→终止→起始），状态置为OFF");
    publishKg01State("OFF");
    servoAction(startAngle, endAngle);
    servoAction(endAngle, startAngle);
    manualState = STATE_OFF;
  }
  g_manualCmd = CMD_NONE;
}

// ========== setup: DeepSleep唤醒主流程 ==========
void setup() {
  Serial.begin(115200);
  delay(10);

  Serial.println("\n==== AC01 DeepSleep Wakeup ====");

  // 1. 从RTC内存恢复参数
  restoreFromRtc();

  // 2. 构建主题
  buildTopics();

  // 3. 连接WiFi
  if (!connectWifi()) {
    Serial.println("WiFi连接失败，直接进入DeepSleep");
    goto enterSleep;
  }

  // 4. HTTP OTA自动升级检查（发现新版本则下载升级并自动重启；无更新或服务器不可达则继续）
  checkHttpOta();

  // 5. 连接MQTT并订阅
  if (!connectMqtt()) {
    Serial.println("MQTT连接失败，直接进入DeepSleep");
    closeWifi();
    goto enterSleep;
  }

  // 6. 等待接收参数retained消息（2秒）
  Serial.println("等待接收MQTT参数...");
  processMqttMessages(2000);

  // 7. 向MQTT服务端更新所有参数的最新值（同步前端页面显示）
  publishAllParams();

  // 7.5 发布心跳：服务端以 heartbeat 单元作为 lowPower 设备唯一离线判定信号源
  // 每次唤醒发布一次，retain恒为false，不额外高频唤醒，不破坏DeepSleep省电
  // 失败时重试2次（PubSubClient偶发返回false，通常是前序数据包还未flush）
  {
    bool hbOk = false;
    for (int attempt = 0; attempt < 3 && !hbOk; attempt++) {
      if (attempt > 0) {
        Serial.printf("心跳发布重试 %d/2...\n", attempt);
        client.loop();
        delay(50);
      }
      hbOk = publishHeartbeat();
    }
    if (!hbOk) {
      Serial.println("⚠️ 心跳发布失败，本次唤醒无法刷新在线状态（下周期再试）");
    }
  }

  // 8. 发布kg01当前状态，供前端/鸿蒙App显示开关状态
  {
    const char* curState = (manualState == STATE_ON) ? "ON" : "OFF";
    bool hbOk = false;
    for (int attempt = 0; attempt < 3 && !hbOk; attempt++) {
      if (attempt > 0) {
        Serial.printf("状态发布重试 %d/2...\n", attempt);
        client.loop();
        delay(50);
      }
      hbOk = publishKg01State(curState);
    }
    if (!hbOk) {
      Serial.println("⚠️ kg01状态发布失败，本次唤醒无法刷新前端显示（下周期再试）");
    }
  }

  // 9. 舵机动作：仅手动控制，收到ON/OFF指令（retained）立即执行
  if (g_manualCmd != CMD_NONE) {
    handleManualCommand();
  } else {
    Serial.print("本次唤醒无手动指令，当前状态: ");
    Serial.println(manualState == STATE_ON ? "ON" : "OFF");
  }

  // 10. 保存参数和手动控制状态到RTC内存
  saveToRtc(manualState);

  // 11. OTA模式：收到OTA指令则保持唤醒等待固件上传（上传完成后自动重启，不会走到下方休眠）
  if (g_otaMode) {
    enterOtaMode();
  }

  // 12. 关闭WiFi
  closeWifi();

enterSleep:
  // 13. 进入DeepSleep，根据唤醒时间定时唤醒
  {
    unsigned long sleepUs = (unsigned long)wakeupTime * 60UL * 1000000UL;
    Serial.printf("进入DeepSleep，%d分钟后唤醒\n", wakeupTime);
    delay(100);  // 等待串口输出完成
    ESP.deepSleep(sleepUs);
  }
}

void loop() {
  // DeepSleep唤醒后执行setup，不进入loop
}