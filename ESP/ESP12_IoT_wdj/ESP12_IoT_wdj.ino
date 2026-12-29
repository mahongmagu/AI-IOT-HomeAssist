#include <ESP8266WiFi.h>
#include <PubSubClient.h>
#include <OneWire.h>
#include <DallasTemperature.h>
#include <ArduinoOTA.h>
#include <ESP8266HTTPClient.h>
#include <ESP8266httpUpdate.h>
#include <Wire.h>
#include <RTClib.h>
#include <EEPROM.h>
#include <user_interface.h>
// DeepSleep GPIO16→RST模式：GPIO16在休眠时输出LOW，唤醒时输出HIGH触发RST复位重启
// 硬件接线：ESP12F的GPIO16引脚 直连 RST引脚

#define TS do { Serial.print("["); Serial.print(millis()); Serial.print("ms] "); } while(0)

// ===================== WiFi配置 =====================

const char* ssid = "<your-WIFI>";
const char* password = "<your-Password>";

// ===================== MQTT配置 =====================
const char* mqttServer = "<your-IP>";
const int mqttPort = 1883;
const char* mqttUser = "<your-user-ID>";
const char* mqttPassword = "<your-Password>";
const char* deviceId = "keting-wdj-46716033";
const char* unitId = "keting-wdj-46716033_wdcgq-8684";
const char* intervalUnitId = "keting-wdj-46716033_fasongjiange-6920";
const char* statusUnitId = "keting-wdj-46716033_wdjstatus-2275";
// 心跳单元ID（lowPower设备专用，服务端以此作为唯一离线判定信号源；retain恒为false）
const char* heartbeatId = "keting-wdj-46716033-heartbeat";

// ===================== HTTP OTA配置 =====================
const char* FW_VERSION    = "1.2.0";
const char* otaVersionUrl = "http://<your-IP>:3002/OTA/keting-wdj-46716033/version";
const char* otaBinUrl     = "http://<your-IP>:3002/OTA/keting-wdj-46716033/firmware.bin";

// ===================== WiFi和MQTT客户端 =====================
WiFiClient espClient;
PubSubClient client(espClient);

String topicControl;
String topicState;
String topicInterval;
String topicStatus;
String topicHeartbeat;   // 心跳主题（发布，retain恒为false，服务端离线判定）

// ===================== 引脚定义 =====================
const int ONE_WIRE_BUS = 5;   // DS18B20 → GPIO5（独立引脚，不与Serial冲突）
const int DS3231_SDA   = 2;   // DS3231 SDA → GPIO2（模块上拉保证上电高电平）
const int DS3231_SCL   = 3;   // DS3231 SCL → GPIO3(RX)
// GPIO16 → RST 用于DeepSleep定时唤醒（无需代码配置，硬件直连即可）

// ===================== DS18B20 =====================
OneWire oneWire(ONE_WIRE_BUS);
DallasTemperature sensors(&oneWire);

// ===================== DS18B20错误码定义 =====================
// 这些宏在DallasTemperature.h中已定义，这里用#ifndef保护：库已定义则沿用，未定义则自行补充，避免重复定义/版本差异问题
#ifndef DEVICE_DISCONNECTED_C
#define DEVICE_DISCONNECTED_C -127
#endif
#ifndef DEVICE_FAULT_OPEN_C
#define DEVICE_FAULT_OPEN_C -254
#endif
#ifndef DEVICE_FAULT_SHORTGND_C
#define DEVICE_FAULT_SHORTGND_C -253
#endif
#ifndef DEVICE_FAULT_SHORTVDD_C
#define DEVICE_FAULT_SHORTVDD_C -252
#endif
#ifndef DEVICE_POWER_ON_RESET_C
#define DEVICE_POWER_ON_RESET_C -251
#endif
#ifndef DEVICE_INSUFFICIENT_POWER_C
#define DEVICE_INSUFFICIENT_POWER_C -250
#endif

// 将温度值映射为错误码宏名；正常温度返回NULL
const char* tempErrorMessage(float temp) {
  if (temp == DEVICE_DISCONNECTED_C) return "DEVICE_DISCONNECTED_C";
  if (temp == DEVICE_FAULT_OPEN_C) return "DEVICE_FAULT_OPEN_C";
  if (temp == DEVICE_FAULT_SHORTGND_C) return "DEVICE_FAULT_SHORTGND_C";
  if (temp == DEVICE_FAULT_SHORTVDD_C) return "DEVICE_FAULT_SHORTVDD_C";
  if (temp == DEVICE_POWER_ON_RESET_C) return "DEVICE_POWER_ON_RESET_C";
  if (temp == DEVICE_INSUFFICIENT_POWER_C) return "DEVICE_INSUFFICIENT_POWER_C";
  return NULL;
}

// 构造待发布/上报的温度消息：错误时返回宏名，正常时返回温度字符串
String temperatureMessage(float temp) {
  const char* err = tempErrorMessage(temp);
  if (err) return String(err);
  return String(temp, 1);
}

// ===================== DS3231 RTC =====================
RTC_DS3231 rtc;

// ===================== EEPROM =====================
#define EEPROM_SIZE          16
#define EEPROM_INTERVAL_ADDR 0

// ===================== 设备参数 =====================
int sendInterval = 10;       // 单位：分钟，从EEPROM恢复
float tempValue = 0.0;
bool g_otaMode = false;
bool g_queryRequest = false;

// ===================== 超时常量 =====================
#define WIFI_TIMEOUT_MS      15000
#define MQTT_TIMEOUT_MS      15000
#define OTA_HOLD_TIMEOUT_MS  180000
#define CMD_WINDOW_MS        2000

// ===================== 版本号比较 x.y.z =====================
int compareVersion(const String& a, const String& b) {
  int av[3] = {0}, bv[3] = {0};
  sscanf(a.c_str(), "%d.%d.%d", &av[0], &av[1], &av[2]);
  sscanf(b.c_str(), "%d.%d.%d", &bv[0], &bv[1], &bv[2]);
  for (int i = 0; i < 3; i++) {
    if (av[i] != bv[i]) return (av[i] > bv[i]) ? 1 : -1;
  }
  return 0;
}

// ===================== 构建主题字符串 =====================
void buildTopics() {
  topicControl = String("iot/device/") + String(unitId) + "/control";
  topicState = String("iot/device/") + String(unitId) + "/state";
  topicInterval = String("iot/device/") + String(intervalUnitId) + "/datasetting";
  topicStatus = String("iot/device/") + String(statusUnitId) + "/state";
  topicHeartbeat = String("iot/device/") + String(heartbeatId) + "/heartbeat";
}

// ===================== 发布发送间隔 =====================
void publishInterval() {
  if (client.connected()) {
    String msg = String(sendInterval);
    client.publish(topicInterval.c_str(), msg.c_str());
    TS; Serial.print("发布发送间隔: ");
    Serial.println(msg);
  }
}

// ===================== 发布设备状态（WiFi/传感器/MQTT/IP/温度） =====================
void publishStatus(bool wifiOk, bool sensorOk, bool mqttOk) {
  if (!client.connected()) return;
  String status = "";
  status += "wifi=";
  status += wifiOk ? "ok" : "fail";
  status += ",sensor=";
  status += sensorOk ? "ok" : "fail";
  status += ",mqtt=";
  status += mqttOk ? "ok" : "fail";
  if (wifiOk) {
    status += ",ip=";
    status += WiFi.localIP().toString();
  }
  // 无论成功失败都上报温度原始值：-127=设备断开, 85=上电默认值未转换；错误值时返回宏名
  status += ",temp=";
  status += temperatureMessage(tempValue);
  client.publish(topicStatus.c_str(), status.c_str());
  TS; Serial.print("上报设备状态: ");
  Serial.println(status);
}

// ===================== 发布心跳（lowPower设备专用，服务端唯一离线判定信号源） =====================
// 关键：retain必须为false——心跳是瞬时在线信号，若retained会在服务端重连时被broker重放，造成离线误判
void publishHeartbeat() {
  if (!client.connected()) return;
  // payload固定为"1"（与devices.json中heartbeat单元的status一致），服务端只看是否收到该主题
  client.publish(topicHeartbeat.c_str(), "1", false);
  TS; Serial.println("已发布心跳");
}

// ===================== 保存sendInterval到EEPROM =====================
void saveInterval() {
  EEPROM.write(EEPROM_INTERVAL_ADDR, (uint8_t)sendInterval);
  EEPROM.commit();
  TS; Serial.printf("已保存发送间隔到EEPROM: %d 分钟\n", sendInterval);
}

// ===================== 从EEPROM恢复sendInterval =====================
void loadInterval() {
  EEPROM.begin(EEPROM_SIZE);
  uint8_t saved = EEPROM.read(EEPROM_INTERVAL_ADDR);
  if (saved >= 1 && saved <= 1440) {
    sendInterval = (int)saved;
  } else {
    // EEPROM无有效值，写入默认值
    EEPROM.write(EEPROM_INTERVAL_ADDR, (uint8_t)sendInterval);
    EEPROM.commit();
  }
}

// ===================== MQTT回调 =====================
void callback(char* topic, byte* payload, unsigned int length) {
  TS; Serial.print("收到MQTT指令 [");
  Serial.print(topic);
  Serial.print("] ");
  String message;
  for (int i = 0; i < length; i++) {
    message += (char)payload[i];
  }
  Serial.println(message);

  if (String(topic) == topicInterval) {
    int newInterval = message.toInt();
    if (newInterval > 0 && newInterval <= 1440 && newInterval != sendInterval) {
      sendInterval = newInterval;
      saveInterval();
      TS; Serial.print("发送间隔更新为: ");
      Serial.print(sendInterval);
      Serial.println(" 分钟");
      publishInterval();
    }
    return;
  }

  if (String(topic) == topicControl) {
    if (message == "QUERY") {
      TS; Serial.println("收到QUERY指令，标记主线程执行测温上报");
      g_queryRequest = true;
    } else if (message == "OTA") {
      TS; Serial.println("收到OTA指令，本循环保持在线等待固件上传");
      client.publish(topicControl.c_str(), "", true);
      g_otaMode = true;
    }
  }
}

// ===================== 连接WiFi =====================
bool connectWiFi() {
  if (WiFi.status() == WL_CONNECTED) {
    return true;
  }
  TS; Serial.print("连接WiFi: ");
  Serial.println(ssid);
  WiFi.begin(ssid, password);
  unsigned long start = millis();
  while (WiFi.status() != WL_CONNECTED) {
    if (millis() - start > WIFI_TIMEOUT_MS) {
      TS; Serial.println("\nWiFi连接超时！");
      return false;
    }
    delay(300);
    Serial.print(".");
  }
  Serial.println();
  TS; Serial.println("WiFi已连接, IP: " + WiFi.localIP().toString());
  return true;
}

// ===================== HTTP OTA版本检查升级 =====================
void checkHttpOta() {
  WiFiClient wc;
  HTTPClient http;
  TS; Serial.print("检查固件版本...");
  if (!http.begin(wc, otaVersionUrl)) {
    Serial.println("URL无效，跳过OTA检查");
    return;
  }
  http.setTimeout(5000);
  int code = http.GET();
  if (code != 200) {
    http.end();
    TS; Serial.printf("服务器不可达(%d)，跳过OTA检查\n", code);
    return;
  }
  String remoteVersion = http.getString();
  remoteVersion.trim();
  http.end();
  TS; Serial.print("服务器版本 ");
  Serial.print(remoteVersion);
  Serial.print("，本地版本 ");
  Serial.println(FW_VERSION);

  if (compareVersion(remoteVersion, FW_VERSION) <= 0) {
    TS; Serial.println("已是最新版本，无需升级");
    return;
  }
  TS; Serial.println("发现新版本，开始下载固件升级...");
  t_httpUpdate_return ret = ESPhttpUpdate.update(wc, otaBinUrl);
  switch (ret) {
    case HTTP_UPDATE_FAILED:
      TS; Serial.printf("固件下载失败: %s，继续正常流程\n", ESPhttpUpdate.getLastErrorString().c_str());
      break;
    case HTTP_UPDATE_NO_UPDATES:
      TS; Serial.println("服务器无可用更新，继续正常流程");
      break;
    case HTTP_UPDATE_OK:
      TS; Serial.println("升级成功，重启中...");
      break;
    default: break;
  }
}

// ===================== 连接MQTT =====================
bool connectMQTT() {
  if (client.connected()) {
    return true;
  }
  unsigned long start = millis();
  while (!client.connected()) {
    if (millis() - start > MQTT_TIMEOUT_MS) {
      TS; Serial.println("MQTT连接超时！");
      return false;
    }
    String clientId = "ESP8266-wdj-" + String(random(0xffff), HEX);
    if (client.connect(clientId.c_str(), mqttUser, mqttPassword)) {
      client.subscribe(topicControl.c_str());
      TS; Serial.print("已订阅主题: ");
      Serial.println(topicControl);
      client.subscribe(topicInterval.c_str());
      TS; Serial.print("已订阅主题: ");
      Serial.println(topicInterval);
      TS; Serial.println("MQTT连接成功");
      publishInterval();
      return true;
    } else {
      TS; Serial.print("MQTT连接失败 rc=");
      Serial.print(client.state());
      delay(500);
    }
  }
  return false;
}

// ===================== 读取DS18B20（GPIO5，独立引脚无需释放Serial） =====================
bool readDS18B20() {
  // GPIO16→RST冷启动模式下，ESP8266与DS18B20几乎同时上电；
  // DS18B20在上电复位(POR)期间会拉低DQ总线，必须先等供电稳定再初始化单总线
  delay(500);

  // 重试搜索：POR/供电未稳窗口内search可能直接失败（缓存0个设备→-127），
  // begin()后必须确认 getDeviceCount()>0，失败则200ms后重试，最多5次
  bool found = false;
  for (int attempt = 1; attempt <= 5; attempt++) {
    sensors.begin();
    if (sensors.getDeviceCount() > 0) {
      found = true;
      break;
    }
    TS; Serial.printf("DS18B20搜索失败(第%d次)，200ms后重试\n", attempt);
    delay(200);
  }

  if (!found) {
    // search多次失败：设备断开或供电异常，上报错误码
    tempValue = DEVICE_DISCONNECTED_C;
    TS; Serial.println("DS18B20未找到设备（多次重试后仍失败）！");
    return false;
  }

  sensors.requestTemperatures();
  // 等待温度转换完成：12位分辨率最长750ms，立即读取会得到85（上电默认值，未完成转换）
  delay(800);
  tempValue = sensors.getTempCByIndex(0);

  if (tempValue == DEVICE_DISCONNECTED_C || tempValue < -50 || tempValue > 125) {
    TS; Serial.println("DS18B20读取失败！");
    return false;
  }
  TS; Serial.print("温度: ");
  Serial.print(tempValue);
  Serial.println(" °C");
  return true;
}

// ===================== OTA模式保持在线窗口 =====================
void enterOtaMode() {
  TS; Serial.println("\n==== 进入OTA模式，保持唤醒3分钟等待固件上传 ====");
  TS; Serial.print("OTA主机名: esp01s-wdj  IP: ");
  Serial.println(WiFi.localIP());
  TS; Serial.println("请在Arduino IDE 工具->端口 选择网络端口上传固件");

  connectMQTT();
  if (client.connected()) {
    client.publish(topicState.c_str(), "OTA", false);
  }

  ArduinoOTA.setHostname("esp01s-wdj");
  ArduinoOTA.onStart([]() {
    String type = (ArduinoOTA.getCommand() == U_FLASH) ? "程序固件" : "文件系统";
    TS; Serial.println("OTA开始上传: " + type);
  });
  ArduinoOTA.onProgress([](unsigned int progress, unsigned int total) {
    TS; Serial.printf("OTA进度: %u%%\r", (progress * 100) / total);
  });
  ArduinoOTA.onEnd([]() {
    TS; Serial.println("\nOTA上传完成，重启加载新固件...");
  });
  ArduinoOTA.onError([](ota_error_t error) {
    TS; Serial.printf("\nOTA错误[%u]: ", error);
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
    if (client.connected()) {
      client.loop();
    }
    delay(10);
  }

  TS; Serial.println("\nOTA窗口超时，未收到固件");
  if (client.connected()) {
    client.publish(topicState.c_str(), "OFF", false);
    client.disconnect();
  }
  g_otaMode = false;
  g_queryRequest = false;
}

// ===================== GPIO16→RST定时DeepSleep =====================
// ESP12F内置RTC定时器控制GPIO16：
//   休眠期间 GPIO16 输出 LOW（RST被拉低，芯片休眠）
//   定时到达 GPIO16 输出 HIGH（RST被释放，芯片复位重启执行setup()）
//   无需代码配置GPIO16，只需硬件将GPIO16直连RST即可
void enterTimedDeepSleep() {
  uint64_t sleepUs = (uint64_t)sendInterval * 60 * 1000000ULL;
  TS; Serial.printf("进入DeepSleep，%d分钟后GPIO16→RST自动唤醒\n", sendInterval);
  Serial.flush();
  ESP.deepSleep(sleepUs);
}

// ===================== setup（DeepSleep每次唤醒从这里开始） =====================
void setup() {
  Serial.begin(115200);
  delay(100);

  // 判断唤醒原因
  rst_info* rsti = system_get_rst_info();
  uint8_t reason = rsti ? rsti->reason : 0;

  loadInterval();

  Serial.println();
  TS; Serial.println("==== ESP8266 温度计启动 (GPIO16→RST DeepSleep模式) ====");
  TS; Serial.print("固件版本: ");
  Serial.println(FW_VERSION);
  TS; Serial.printf("复位原因: %u (0=PWRON,1=WDT,2=异常,4=SWWDT,6=DEEPSLEEP)\n", reason);
  TS; Serial.printf("发送间隔(EEPROM): %d 分钟\n", sendInterval);

  // DS3231初始化（可选，仅用于记录时间日志，非唤醒用途）
  Wire.begin(DS3231_SDA, DS3231_SCL);
  if (rtc.begin()) {
    rtc.disableAlarm(1);
    rtc.clearAlarm(1);
    DateTime now = rtc.now();
    TS; Serial.printf("DS3231时间: %04d-%02d-%02d %02d:%02d:%02d\n",
      now.year(), now.month(), now.day(), now.hour(), now.minute(), now.second());
  } else {
    TS; Serial.println("DS3231未连接（非必须，仅影响时间日志）");
  }

  buildTopics();
  client.setServer(mqttServer, mqttPort);
  client.setCallback(callback);

  // 读取温度（GPIO5独立引脚，不干扰Serial）
  bool tempOk = readDS18B20();

  // 连接WiFi
  bool wifiOk = connectWiFi();
  if (wifiOk) {
    checkHttpOta();

    if (connectMQTT()) {
      // 上报设备连接状态（WiFi/传感器/MQTT）
      publishStatus(true, tempOk, true);

      // 发布心跳：服务端以 heartbeat 单元作为 lowPower 设备唯一离线判定信号源
      // 每次唤醒发布一次，retain恒为false，不额外高频唤醒，不破坏DeepSleep省电
      publishHeartbeat();

      unsigned long cmdStart = millis();
      while (millis() - cmdStart < CMD_WINDOW_MS) {
        client.loop();
        if (g_queryRequest || g_otaMode) break;
        delay(10);
      }

      // 温度消息：错误码状态返回宏名（如DEVICE_DISCONNECTED_C），正常时返回温度值
      String tempStr = temperatureMessage(tempValue);
      // retain=true：设备DeepSleep休眠期间，broker保留最后温度/错误状态，前端/服务端重启后仍能看到
      if (g_queryRequest) {
        client.publish(topicState.c_str(), tempStr.c_str(), true);
        TS; Serial.print("QUERY上报温度：");
        Serial.println(tempStr);
        g_queryRequest = false;
      } else {
        client.publish(topicState.c_str(), tempStr.c_str(), true);
        TS; Serial.print("周期上报温度 ");
        Serial.println(tempStr);
      }

      if (g_otaMode) {
        enterOtaMode();
      }

      client.disconnect();
    }
  } else {
    TS; Serial.println("WiFi未连接，跳过上报，进入休眠");
  }

  // 断开WiFi，降低功耗
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);

  // GPIO16→RST定时DeepSleep唤醒
  enterTimedDeepSleep();
}

// ===================== loop（DeepSleep模式下不会执行到这里） =====================
void loop() {
}