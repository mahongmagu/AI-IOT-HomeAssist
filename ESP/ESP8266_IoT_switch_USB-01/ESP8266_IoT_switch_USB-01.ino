/*
ESP8266 IoT Switch - 多设备单元支持
设备组: USB (lyg)
设备单元: 灯、氧气

OTA升级（正常设备·常驻在线·三重机制）：
  方式一（HTTP自动拉取）：本设备为常在线设备，loop中每 OTA_CHECK_HEARTBEATS(60) 个
    心跳周期（每周期60秒≈每60分钟）自动调用 checkHttpOta() 检查服务器固件版本，
    发现新版本自动下载升级并重启，无需人工干预。
    OTA服务: server-control-tcp.js挂载的OTA路由，端口=CONTROL_SERVICE_PORT(3002)
    固件存放: iot-web-ai/v11/OTA/firmware/keting-lyg-95175777/
  方式二（MQTT指令触发）：向任一 control 主题发布 retained 消息 "OTA"，
    设备进入OTA保持窗口3分钟，Arduino IDE 工具->端口 选择网络端口 esp8266-usb 上传固件。
  方式三（常驻ArduinoOTA）：本设备常驻在线，loop中一直运行 ArduinoOTA.handle()，
    可随时通过 Arduino IDE 网络端口直接上传固件。
*/

#include <ESP8266WiFi.h>
#include <PubSubClient.h>
#include <ESP8266mDNS.h>
#include <WiFiUdp.h>
#include <ArduinoOTA.h>
#include <ESP8266HTTPClient.h>   // HTTP客户端，用于GET版本号接口（方式一）
#include <ESP8266httpUpdate.h>   // HTTP OTA升级核心库，负责下载+写入Flash+重启（方式一）

// ==================== 设备配置 ====================
// WiFi配置
const char* ssid = "<your-WIFI>";
const char* password = "<your-Password>";

// MQTT配置
const char* mqtt_server = "<your-IP>";
const int mqtt_port = 1883;
const char* mqttUser = "<your-user-ID>";
const char* mqttPassword = "<your-Password>";

// 设备组ID
const char* deviceGroupId = "keting-lyg-95175777";
// 心跳单元ID（固定：{设备组ID}-heartbeat，服务端统一离线判定信号源）
const char* heartbeatId = "keting-lyg-95175777-heartbeat";

// ==================== OTA配置（方式一：HTTP自动拉取升级）====================
// 本设备为常在线设备，不依赖唤醒窗口，而是在loop中每 OTA_CHECK_HEARTBEATS 个心跳周期检测
// OTA地址 = .env的SERVER_IP + CONTROL_SERVICE_PORT(3002)，URL路径使用设备组ID
const char* FW_VERSION    = "1.0.1";  // 当前固件版本号，发布新固件时需同步递增
const char* otaVersionUrl = "http://<your-IP>:3002/OTA/keting-lyg-95175777/version";      // 版本检查接口（使用设备组ID）
const char* otaBinUrl     = "http://<your-IP>:3002/OTA/keting-lyg-95175777/firmware.bin"; // 固件下载地址（使用设备组ID）
const int OTA_CHECK_HEARTBEATS = 60;  // 每60个heartbeat周期（每周期60秒=每60分钟）检测一次OTA

// ==================== OTA超时常量 ====================
#define OTA_HOLD_TIMEOUT_MS  180000  // OTA模式保持在线窗口（3分钟）

// ==================== 设备单元配置 ====================
#define UNIT_COUNT 2
const int unitPins[UNIT_COUNT] = {2, 3};
const char* unitIds[UNIT_COUNT] = {
  "keting-lyg-95175777_deng-6722",
  "keting-lyg-95175777_yangqi-4943",
};
const char* unitNames[UNIT_COUNT] = {"灯","氧气"};
int unitStates[UNIT_COUNT] = {0, 0};

// MQTT主题数组 (使用char数组避免String问题)
char subscribeTopics[UNIT_COUNT][128];
char publishTopics[UNIT_COUNT][128];
char topicHeartbeat[128];  // 心跳主题（发布，retain恒为false，服务端统一离线判定信号源）

// ==================== 全局标志 ====================
bool g_otaMode = false;  // 是否收到OTA指令，进入OTA保持窗口

// ==================== 客户端对象 ====================
WiFiClient espClient;
PubSubClient client(espClient);

// ==================== 函数声明 ====================
void setup_wifi();
void callback(char* topic, byte* payload, unsigned int length);
void reconnect();
void publishState(int unitIndex);
void controlDevice(int unitIndex, int state);
void buildTopics();
void enterOtaMode();
int compareVersion(const String& a, const String& b);
void checkHttpOta();

// ==================== 设置函数 ====================
void setup() {
  // 首先初始化串口（关键！）
  Serial.begin(115200);
  delay(100); // 等待串口稳定
  Serial.println("\n[INFO] ESP8266 IoT Switch Booting...");
  
  // 初始化设备单元引脚
  Serial.println("[INFO] Initializing pins...");
  for (int i = 0; i < UNIT_COUNT; i++) {
    pinMode(unitPins[i], OUTPUT);
    if (unitPins[i] == 0 ) {
      digitalWrite(unitPins[i], LOW);
    }
    else {
      digitalWrite(unitPins[i], HIGH);
    }
    unitStates[i] = 1;
    Serial.printf("[INFO] Pin D%d initialized as OUTPUT\n", unitPins[i]);
  }
  
  // 构建MQTT主题
  Serial.println("[INFO] Building MQTT topics...");
  buildTopics();
  
  // 连接WiFi
  Serial.println("[INFO] Connecting to WiFi...");
  setup_wifi();
  
  // 配置MQTT
  Serial.println("[INFO] Configuring MQTT...");
  client.setServer(mqtt_server, mqtt_port);
  client.setCallback(callback);
  
  // ===== OTA配置（方式三：常驻ArduinoOTA，loop中一直可升级）=====
  ArduinoOTA.setHostname("esp8266-usb");  // 设置设备主机名，便于OTA发现
  
  // 初始化mDNS（OTA设备发现必需）
  if (!MDNS.begin("esp8266-usb-liyugang")) {
    Serial.println("MDNS初始化失败");
  } else {
    Serial.println("MDNS初始化成功");
  }
  
  ArduinoOTA.onStart([]() {
    Serial.println("OTA更新开始");
    // 在OTA更新前全部关闭（默认关闭）
    for (int i = 0; i < UNIT_COUNT; i++) {
      digitalWrite(unitPins[i], (unitPins[i] == 0) ? HIGH : LOW);
      unitStates[i] = 0;
    }
  });
  
  ArduinoOTA.onEnd([]() {
    Serial.println("\nOTA更新完成，重启加载新固件...");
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
  
  // 启动OTA
  ArduinoOTA.begin();
  
  Serial.println("OTA服务已启动");
  Serial.print("设备主机名: ");
  Serial.println(ArduinoOTA.getHostname());

  Serial.println("[INFO] Setup completed!");
}

// ==================== 构建MQTT主题 ====================
void buildTopics() {
  for (int i = 0; i < UNIT_COUNT; i++) {
    sprintf(subscribeTopics[i], "iot/device/%s/control", unitIds[i]);
    sprintf(publishTopics[i], "iot/device/%s/state", unitIds[i]);
    Serial.printf("[INFO] Topic[%d] Subscribe: %s\n", i, subscribeTopics[i]);
    Serial.printf("[INFO] Topic[%d] Publish: %s\n", i, publishTopics[i]);
  }
  sprintf(topicHeartbeat, "iot/device/%s/heartbeat", heartbeatId);
  Serial.printf("[INFO] Heartbeat Topic: %s\n", topicHeartbeat);
}

// ==================== 发布心跳 ====================
void publishHeartbeat() {
  if (client.connected()) {
    client.publish(topicHeartbeat, "1", false);
    Serial.printf("[MQTT] Publishing heartbeat: %s\n", topicHeartbeat);
  }
}

// ==================== OTA模式保持在线窗口（方式二）====================
// 收到OTA指令后进入，保持常驻OTA运行等待固件上传3分钟
void enterOtaMode() {
  Serial.println("\n==== 进入OTA模式，保持3分钟等待固件上传 ====");
  Serial.print("OTA主机名: esp8266-usb  IP: ");
  Serial.println(WiFi.localIP());
  Serial.println("请在Arduino IDE 工具->端口 选择网络端口上传固件");

  // 发布OTA状态（retain，便于服务端/前端观察升级过程）
  for (int i = 0; i < UNIT_COUNT; i++) {
    client.publish(publishTopics[i], "OTA", true);
  }

  unsigned long start = millis();
  while (millis() - start < OTA_HOLD_TIMEOUT_MS) {
    ArduinoOTA.handle();
    if (client.connected()) {
      client.loop();
    }
    delay(10);
  }

  Serial.println("\nOTA窗口超时，恢复常驻OTA运行");
  for (int i = 0; i < UNIT_COUNT; i++) {
    publishState(i);
  }
  g_otaMode = false;
}

// ==================== 版本号比较 ====================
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

// ==================== 方式一：HTTP自动拉取升级 ====================
// 正常设备周期性调用（loop中每 OTA_CHECK_HEARTBEATS 个心跳周期调用一次）。
// 全容错设计：任何异常都静默跳过，不影响正常控制与心跳流程。
// 升级成功时 ESPhttpUpdate 内部直接重启，升级失败则继续正常流程。
void checkHttpOta() {
  WiFiClient wc;
  HTTPClient http;

  // 第1步：请求版本号接口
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

  // 第2步：版本比对
  Serial.print("服务器版本 ");
  Serial.print(remoteVersion);
  Serial.print("，本地版本 ");
  Serial.println(FW_VERSION);

  if (compareVersion(remoteVersion, FW_VERSION) <= 0) {
    Serial.println("已是最新版本，无需升级");
    return;
  }

  // 第3步：下载固件并写入Flash
  Serial.println("发现新版本，开始下载固件升级...");
  t_httpUpdate_return ret = ESPhttpUpdate.update(wc, otaBinUrl);
  // 升级成功时ESP8266httpUpdate直接重启，以下代码不会执行

  // 第4步：处理升级失败的情况
  switch (ret) {
    case HTTP_UPDATE_FAILED:
      Serial.printf("固件下载失败: %s，继续正常流程\n",
                    ESPhttpUpdate.getLastErrorString().c_str());
      break;
    case HTTP_UPDATE_NO_UPDATES:
      Serial.println("服务器无可用更新，继续正常流程");
      break;
    case HTTP_UPDATE_OK:
      Serial.println("升级成功，重启中...");
      break;
  }
}

// ==================== 主循环 ====================
void loop() {
    // OTA处理（常驻，随时可升级）
  ArduinoOTA.handle();

  if (!client.connected()) {
    reconnect();
  }
  client.loop();
  
  // MQTT指令触发OTA模式（发布retained "OTA"后进入）
  if (g_otaMode) {
    enterOtaMode();
  }
  
  static unsigned long lastPublish = 0;
  static int otaCheckCounter = 0;  // 心跳周期计数器，用于周期性自动检测OTA
  if (millis() - lastPublish > 60000) {
    lastPublish = millis();
    for (int i = 0; i < UNIT_COUNT; i++) {
      publishState(i);
    }
    publishHeartbeat();  // 心跳用于服务端统一离线判定，间隔需 < 离线超时5分钟

    // 方式一：周期自动检测OTA（正常设备常驻在线，不在唤醒时检测；
    // 每 OTA_CHECK_HEARTBEATS 个心跳周期调用一次checkHttpOta）
    otaCheckCounter++;
    if (otaCheckCounter >= OTA_CHECK_HEARTBEATS) {
      otaCheckCounter = 0;
      checkHttpOta();
    }
  }
}

// ==================== WiFi连接 ====================
void setup_wifi() {
  WiFi.begin(ssid, password);
  
  int count = 0;
  while (WiFi.status() != WL_CONNECTED && count < 20) {
    delay(500);
    Serial.print(".");
    count++;
  }
  
  if (WiFi.status() == WL_CONNECTED) {
    Serial.println("");
    Serial.println("[INFO] WiFi connected");
    Serial.print("[INFO] IP address: ");
    Serial.println(WiFi.localIP());
  } else {
    Serial.println("");
    Serial.println("[ERROR] WiFi connection failed!");
  }
}

// ==================== MQTT回调函数 ====================
void callback(char* topic, byte* payload, unsigned int length) {
  char message[length + 1];
  for (int i = 0; i < length; i++) {
    message[i] = (char)payload[i];
  }
  message[length] = '\0';
  
  Serial.printf("[MQTT] Message arrived: %s -> %s\n", topic, message);
  
  // OTA指令：任意control主题收到 "OTA" 即进入OTA保持窗口
  if (strcmp(message, "OTA") == 0) {
    Serial.println("收到OTA指令，进入OTA保持窗口等待固件上传");
    // 清除retained命令，防止重启后重复进入
    client.publish(topic, "", true);
    g_otaMode = true;
    return;
  }
  
  for (int i = 0; i < UNIT_COUNT; i++) {
    if (strcmp(topic, subscribeTopics[i]) == 0) {
      if (strcmp(message, "ON") == 0) {
        controlDevice(i, 1);
      } else if (strcmp(message, "OFF") == 0) {
        controlDevice(i, 0);
      }
      break;
    }
  }
}

// ==================== MQTT重连 ====================
void reconnect() {
  while (!client.connected()) {
    Serial.print("[MQTT] Attempting connection...");
    
    char clientId[32];
    sprintf(clientId, "ESP8266-%s-%04X", deviceGroupId, random(0xFFFF));
    
    if (client.connect(clientId, mqttUser, mqttPassword)) {
      Serial.println(" connected!");
      
      for (int i = 0; i < UNIT_COUNT; i++) {
        client.subscribe(subscribeTopics[i]);
        Serial.printf("[MQTT] Subscribed to: %s\n", subscribeTopics[i]);
      }
      
      for (int i = 0; i < UNIT_COUNT; i++) {
        publishState(i);
      }
      
      publishHeartbeat();  // 连接成功后立即发一次性跳，服务端尽快确认在线
    } else {
      Serial.printf(" failed (rc=%d), retrying in 5s...\n", client.state());
      delay(5000);
    }
  }
}

// ==================== 发布设备状态 ====================
void publishState(int unitIndex) {
  const char* stateStr = unitStates[unitIndex] ? "ON" : "OFF";
  Serial.printf("[MQTT] Publishing state: %s -> %s\n", publishTopics[unitIndex], stateStr);
  client.publish(publishTopics[unitIndex], stateStr, true);
}

// ==================== 控制设备 ====================
void controlDevice(int unitIndex, int state) {
  Serial.printf("[CONTROL] %s (%s) -> %s\n", unitNames[unitIndex], unitIds[unitIndex], state ? "ON" : "OFF");
  
  unitStates[unitIndex] = state;
  if (unitPins[unitIndex] == 0) {
    // unitPin 为 0 时，ON 对应 LOW，OFF 对应 HIGH
    digitalWrite(unitPins[unitIndex], state ? LOW : HIGH);
  } else {
    digitalWrite(unitPins[unitIndex], state ? HIGH : LOW);
  }
  publishState(unitIndex);
}