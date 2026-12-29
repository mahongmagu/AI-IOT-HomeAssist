#include <ESP8266WiFi.h>
#include <PubSubClient.h>
#include <ESP8266mDNS.h>
#include <WiFiUdp.h>
#include <ArduinoOTA.h>
#include <ESP8266HTTPClient.h>   // HTTP客户端，用于GET版本号接口（方式一）
#include <ESP8266httpUpdate.h>   // HTTP OTA升级核心库，负责下载+写入Flash+重启（方式一）

// WiFi配置
const char* ssid = "<your-WIFI>";
const char* password = "<your-Password>";

// MQTT配置
const char* mqttServer = "<your-IP>";
const int mqttPort = 1883;
const char* mqttUser = "<your-user-ID>";
const char* mqttPassword = "<your-Password>";
const char* deviceId = "keting-ktd-60614408";  // 设备组ID
const char* unitId = "keting-ktd-60614408_ketingdeng-8634";  // 设备单元ID
const char* heartbeatId = "keting-ktd-60614408-heartbeat";  // 心跳单元ID（固定：{设备组ID}-heartbeat）

// OTA配置（方式一：HTTP自动拉取升级）
// 本设备为正常设备（非低功耗、常驻在线），不在唤醒时检测，
// 而是每个 OTA_CHECK_HEARTBEATS 个心跳周期自动检测
const char* FW_VERSION    = "1.0.3";  // 当前固件版本号，发布新固件时需同步递增
const char* otaVersionUrl = "http://<your-IP>:3002/OTA/keting-ktd-60614408/version";      // 版本检查接口（使用设备组ID）
const char* otaBinUrl     = "http://<your-IP>:3002/OTA/keting-ktd-60614408/firmware.bin"; // 固件下载地址（使用设备组ID）
const int OTA_CHECK_HEARTBEATS = 120;  // 每60个heartbeat周期（每周期60秒=每60分钟）检测一次OTA

// WiFi和MQTT客户端
WiFiClient espClient;
PubSubClient client(espClient);

// 主题字符串（运行时构建）
String topicControl;
String topicState;
String topicHeartbeat;  // 心跳主题（发布，retain恒为false，服务端统一离线判定信号源）

// 引脚定义
const int RELAY_PIN = 0;  // 继电器控制引脚
const int LED_PIN = 2;  // 继电器控制引脚
// 设备状态
String deviceState = "ON";

// 连接WiFi
void setupWiFi() {
  delay(10);
  Serial.println();
  Serial.print("连接WiFi: ");
  Serial.println(ssid);
  
  WiFi.begin(ssid, password);
  
  while (WiFi.status() != WL_CONNECTED) {
    delay(500);
    Serial.print(".");
  }
  
  Serial.println("");
  Serial.println("WiFi连接成功");
  Serial.println("IP地址: ");
  Serial.println(WiFi.localIP());
}

// 构建主题字符串
void buildTopics() {
  topicControl = String("iot/device/") + String(unitId) + "/control";
  topicState = String("iot/device/") + String(unitId) + "/state";
  topicHeartbeat = String("iot/device/") + String(heartbeatId) + "/heartbeat";
}

// 发布心跳（服务端统一离线判定信号源；retain恒为false，防止重连重放干扰离线判定）
void publishHeartbeat() {
  if (client.connected()) {
    client.publish(topicHeartbeat.c_str(), "1", false);
  }
}

// 重新连接MQTT
void reconnect() {
  while (!client.connected()) {
    Serial.print("尝试连接MQTT...");
    String clientId = "ESP8266-" + String(random(0xffff), HEX);
    
    if (client.connect(clientId.c_str(), mqttUser, mqttPassword)) {
      Serial.println("MQTT连接成功");
      
      // 订阅控制主题
      client.subscribe(topicControl.c_str());
      Serial.print("已订阅主题: ");
      Serial.println(topicControl);
      
      // 连接成功后立即发一次性跳，服务端尽快确认在线
      publishHeartbeat();
    } else {
      Serial.print("连接失败, rc=");
      Serial.print(client.state());
      Serial.println(" 5秒后重试");
      delay(5000);
    }
  }
}

// MQTT消息回调
void callback(char* topic, byte* payload, unsigned int length) {
  Serial.print("收到消息 [");
  Serial.print(topic);
  Serial.print("] ");
  
  String message;
  for (int i = 0; i < length; i++) {
    message += (char)payload[i];
  }
  Serial.println(message);
  
  // 处理控制指令
  if (String(topic) == topicControl) {
    if (message == "ON") {
      digitalWrite(RELAY_PIN, LOW);
      deviceState = "ON";
      Serial.println("继电器已打开");
    } else if (message == "OFF") {
      digitalWrite(RELAY_PIN, HIGH);
      deviceState = "OFF";
      Serial.println("继电器已关闭");
    }
    
    // 上报状态
    publishState();
  }
}

// 发布状态（持久运行状态，retained确保设备重启/服务重启后状态可恢复）
void publishState() {
  if (client.connected()) {
    client.publish(topicState.c_str(), deviceState.c_str(), true);
    Serial.print("发布状态: ");
    Serial.println(deviceState);
  }
}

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

// 方式一：HTTP自动拉取升级（正常设备周期性调用）。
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

void setup() {
  // 初始化串口
  Serial.begin(115200);
  delay(10);
  
  // 初始化继电器引脚
  pinMode(RELAY_PIN, OUTPUT);
  digitalWrite(RELAY_PIN, LOW);
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);
  
  // 连接WiFi
  setupWiFi();
  
  // 构建主题字符串
  buildTopics();
  
  // 配置MQTT
  client.setServer(mqttServer, mqttPort);
  client.setCallback(callback);
  
  // OTA配置
  ArduinoOTA.setHostname("keting-deng");  // 设置设备主机名，便于OTA发现
  
  // 初始化mDNS（OTA设备发现必需）
  if (!MDNS.begin("esp8266")) {
    Serial.println("MDNS初始化失败");
  } else {
    Serial.println("MDNS初始化成功");
  }
  
  ArduinoOTA.onStart([]() {
    Serial.println("OTA更新开始");
    // 在OTA更新前关闭继电器
    digitalWrite(RELAY_PIN, LOW);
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
  
  // 启动OTA
  ArduinoOTA.begin();
  
  Serial.println("OTA服务已启动");
  Serial.print("设备主机名: ");
  Serial.println(ArduinoOTA.getHostname());
  
  // 初始状态上报
  publishState();
}

void loop() {
  // OTA处理
  ArduinoOTA.handle();
  
  // 保持MQTT连接
  if (!client.connected()) {
    reconnect();
  }
  client.loop();
  
  // 定时上报状态与心跳（每60秒；心跳用于服务端统一离线判定，间隔需 < 离线超时5分钟）
  static unsigned long lastPublish = 0;
  static int otaCheckCounter = 0;  // 心跳周期计数器，用于周期性自动检测OTA
  if (millis() - lastPublish > 60000) {
    lastPublish = millis();
    publishState();
    publishHeartbeat();

    // 周期自动检测OTA（本设备为正常设备，非常驻在线，不在唤醒时检测；
    // 每 OTA_CHECK_HEARTBEATS 个心跳周期调用一次checkHttpOta）
    otaCheckCounter++;
    if (otaCheckCounter >= OTA_CHECK_HEARTBEATS) {
      otaCheckCounter = 0;
      checkHttpOta();
    }
  }
}