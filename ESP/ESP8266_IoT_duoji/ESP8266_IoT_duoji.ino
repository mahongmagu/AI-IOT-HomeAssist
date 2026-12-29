#include <ESP8266WiFi.h>
#include <PubSubClient.h>
#include <ESP8266mDNS.h>
#include <WiFiUdp.h>
#include <ArduinoOTA.h>
#include <Servo.h>

// WiFi配置
const char* ssid = "<your-WIFI>";
const char* password = "<your-Password>";

// MQTT配置
const char* mqttServer = "<your-IP>";
const int mqttPort = 1883;
const char* mqttUser = "<your-user-ID>";
const char* mqttPassword = "<your-Password>";
const char* deviceId = "keting-lyws-57134878";  // 设备组ID
const char* unitId = "keting-lyws-57134878_liyuweishiqi-2169";  // 控制单元ID
const char* feedspeedId = "keting-lyws-57134878_feedspeed-6847";  // 速度参数单元ID
const char* heartbeatId = "keting-lyws-57134878-heartbeat";  // 心跳单元ID（固定：{设备组ID}-heartbeat）

Servo myservo;  // 创建舵机对象
int pos = 0;    // 舵机位置变量
int dt = 15;    // 舵机转动速度（毫秒），默认值

// WiFi和MQTT客户端
WiFiClient espClient;
PubSubClient client(espClient);

// 主题字符串（运行时构建）
String topicControl;    // 控制主题
String topicState;      // 状态主题
String topicFeedspeed;  // 速度参数主题
String topicHeartbeat;  // 心跳主题（发布，retain恒为false，服务端统一离线判定信号源）

// 引脚定义
const int SERVO_PIN = 2;  // 舵机控制引脚（GPIO2）

// 设备状态
String deviceState = "OFF";

// 防止重复执行标志
bool isExecuting = false;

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
  topicFeedspeed = String("iot/device/") + String(feedspeedId) + "/datasetting";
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
      
      // 订阅速度参数主题
      client.subscribe(topicFeedspeed.c_str());
      Serial.print("已订阅主题: ");
      Serial.println(topicFeedspeed);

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

// 舵机执行函数：正向旋转180°再旋转回0°
void executeServoMovement() {
  if (isExecuting) return;  // 如果正在执行，跳过
  
  isExecuting = true;
  deviceState = "ON";
  publishState();
  
  Serial.println("开始执行舵机转动...");
  
  // 正向旋转：从0°到180°
  for (pos = 0; pos <= 180; pos += 2) {
    myservo.write(pos);
    delay(dt);
  }
  
  // 反向旋转：从180°回到0°
  for (pos = 180; pos >= 0; pos -= 2) {
    myservo.write(pos);
    delay(dt);
  }
  
  Serial.println("舵机转动完成");
  
  // 完成后自动设为OFF状态
  deviceState = "OFF";
  publishState();
  isExecuting = false;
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
  
  // 处理速度参数更新
  if (String(topic) == topicFeedspeed) {
    int newSpeed = message.toInt();
    if (newSpeed > 0 && newSpeed <= 100) {  // 限制速度范围
      dt = newSpeed;
      Serial.print("速度参数更新为: ");
      Serial.println(dt);
    } else {
      Serial.println("无效的速度参数，保持原值");
    }
    return;
  }
  
  // 处理控制指令
  if (String(topic) == topicControl) {
    if (message == "ON") {
      executeServoMovement();
    }
    // 忽略OFF指令，因为完成后会自动设为OFF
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

void setup() {
  // 初始化串口
  Serial.begin(115200);
  delay(10);

  // 把舵机连接到GPIO2引脚
  myservo.attach(SERVO_PIN);
  
  // 连接WiFi
  setupWiFi();
  
  // 构建主题字符串
  buildTopics();
  
  // 配置MQTT
  client.setServer(mqttServer, mqttPort);
  client.setCallback(callback);
  
  // OTA配置
  ArduinoOTA.setHostname("liyuweishiqi");  // 设置设备主机名
  
  // 初始化mDNS
  if (!MDNS.begin("esp8266")) {
    Serial.println("MDNS初始化失败");
  } else {
    Serial.println("MDNS初始化成功");
  }
  
  ArduinoOTA.onStart([]() {
    Serial.println("OTA更新开始");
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
  if (millis() - lastPublish > 60000) {
    lastPublish = millis();
    publishState();
    publishHeartbeat();
  }
}