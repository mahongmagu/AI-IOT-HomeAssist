# V2 版本核心功能说明（固件版本 1.6.0）

> 本文档描述 V2 系列固件与 V1 旧版的完整功能差异。
> **1.6.0 起**：设备已从"自动温控+手动控制"彻底改为**纯手动控制**（温度传感器联动、温度上下限、控制模式单元全部移除）。

---

## 1. OTA 升级能力（V1 无 → 新版有）

| 能力                         | V1 旧版              | 新版                                                         |
| ---------------------------- | -------------------- | ------------------------------------------------------------ |
| 头文件                       | 只有 WiFi/MQTT/Servo | 新增 `ArduinoOTA.h`、`ESP8266HTTPClient.h`、`ESP8266httpUpdate.h` |
| HTTP 自动 OTA                | ❌ 无                 | ✅ 每次唤醒先调 [checkHttpOta()](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L223-L266)，`compareVersion` 比对本地 `FW_VERSION = "1.6.0"`，发现新版本自动下载升级重启 |
| 手动 OTA（Arduino 网络端口） | ❌ 无                 | ✅ 收到控制主题 `"OTA"` 触发 [enterOtaMode()](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L455-L500)，保持唤醒 3 分钟（`OTA_HOLD_TIMEOUT_MS`）等固件上传，超时恢复 DeepSleep |

**失败重试**：升级失败一律静默降级、下个唤醒周期自动重试（方式一）；方式二失败需重新发布 retained "OTA" 指令（详见[设计文档 §4.5](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01_设计说明文档.md)）。

## 2. 手动控制（V1 无 → 新版有；1.6.0 起为唯一控制方式）

- **V1**：`callback` 收到 `kg01/control` 指令时**只响应 QUERY**，完全依赖自动温控。
- **1.5.x 版**：新增 `ManualMode`（AUTO/MANUAL_ON/MANUAL_OFF）枚举，手动 ON/OFF 驱动舵机往返一次，直到 AUTO 恢复自动温控。
- **1.6.0 版（纯手动）**：
  - 移除 `ManualMode` 中的 AUTO 与温度/滞回逻辑，仅保留 `ManualState`（`STATE_OFF`/`STATE_ON`）和 `ManualCommand`（`CMD_NONE`/`CMD_ON`/`CMD_OFF`）；
  - 收到 ON/OFF 后先发布空 payload **清除 retained**（防止下次唤醒重复执行），由 [handleManualCommand()](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L503-L518) 执行；
  - ON/OFF 时舵机均做一次完整往返（起始→终止→起始），动作后回到起始角度，开关状态由 kg01 状态（RTC 持久化）表示；
  - 保留 QUERY（立即上报状态）与 OTA 指令。

## 3. 温度相关功能（1.6.0 起全部移除）

对应 [devices.json](file:///d:/.openclaw/workspace/iot-web-ai/v/devices.json#L386-L428) 中 AC01 已删除的单元，固件同步移除：

| 移除项 | 1.5.x 旧版 | 1.6.0 新版 |
| --- | --- | --- |
| 温度传感器单元 `wdcgq` | 订阅 `state` 主题、发送 QUERY 获取温度 | ❌ 已移除，不再跨设备读取温度 |
| 温度上限/下限单元 | `wendushangxian`/`wenduxiaxian` datasetting 同步（默认 30.0/23.0℃） | ❌ 已移除，不再做阈值比较 |
| 滞回自动温控 | setup 中 `>=上限 触发开 / <=下限 触发关`，状态机锁存 ON/OFF | ❌ 已移除，无自动动作 |
| 控制模式单元 `kongzhimoshi` | 发布"自动/手动"模式，支持"恢复自动"按钮 | ❌ 已移除，设备只有手动 |

**相关定义同步清理**：
- 删除 `modeId`/`tempHighId`/`tempLowId`/`tempSensorId` 的 ID 定义与主题订阅/发布；
- 删除 `TriggerState` 枚举（滞回状态不再需要）；
- 删除全局变量 `g_temperature`/`g_tempReceived`/`g_tempHighUpdated`/`g_tempLowUpdated`；
- 删除回调中温度传感器、温度上下限消息分支及 `publishKg01Mode()`；
- **`RtcData` 精简**：删除 `tempHigh`/`tempLow`/`triggerState` 字段，`magic = 0xAC01AC01 → 0xAC01AC02 → 0xAC01AC03`（1.6.0），旧 RTC 数据自动失效。

## 4. RTC 内存结构（1.6.0 精简版）

```c
#define RTC_MAGIC    0xAC01AC03
struct RtcData {
  uint32_t magic;        // 魔数，判断RTC内存是否有效
  uint32_t wakeupTime;   // 唤醒时间（分钟）
  uint32_t startAngle;   // 起始角度
  uint32_t endAngle;     // 终止角度
  uint32_t manualState;  // 手动控制状态（ManualState）
};
```

V1 无 RTC 持久化；1.5.x 版加入 `defaultMode`/`tempHigh`/`tempLow`/`triggerState` 等字段；1.6.0 精简为**参数 + 手动状态**，magic 由 `0xAC01AC02` 递增到 `0xAC01AC03`，断电丢失、DeepSleep 保留。

## 5. MQTT 状态发布（1.6.0 纯手动版）

- **控制单元**：`kg01-6432` 的 `state` 使用 **retain=true** 发布 ON/OFF（以及 OTA 瞬时状态后恢复），保证 DeepSleep 离线期间前端仍能看到最后状态。
- **控制模式**：`publishKg01Mode()` 与 `kongzhimoshi` state 主题**已删除**（前端不再需要"恢复自动"按钮，设备只有手动）。
- **心跳**：独立 `publishHeartbeat()` 发布到心跳主题（retain 恒 false，低功耗设备唯一离线判定信号源），带**失败重试（3 次）**与详细打印；V1 只在 MQTT 连接成功后发一次、无重试。

## 6. 主流程（setup）差异

1.6.0 版 setup 为统一 13 步周期（见 [setup](file:///d:/.openclaw/workspace/ESP/ESP12_IoT_AC01/ESP12_IoT_AC01.ino#L521-L620)）：

```
1.  restoreFromRtc()   从RTC恢复参数与手动状态
2.  buildTopics()      构建MQTT主题
3.  connectWifi()      连接WiFi（失败 → DeepSleep）
4.  checkHttpOta()     HTTP OTA自动升级检查
5.  connectMqtt()      连接并订阅（失败 → DeepSleep）
6.  等待2秒接收retained参数与指令
7.  publishAllParams() 发布当前参数（retained）
7.5 心跳发布（3次重试，retain=false）
8.  kg01状态发布（3次重试，retained）
9.  g_manualCmd==ON/OFF → handleManualCommand() 执行舵机往返
10. saveToRtc(manualState)
11. if(g_otaMode) → enterOtaMode()   保持唤醒3分钟等待固件上传
12. closeWifi()
13. ESP.deepSleep()   按唤醒时间休眠
```

与 1.5.x 的差异集中在**第 9 步**：去掉了"手动指令优先 → 手动模式挂起 → 自动温控"三段式分支和温度判断，改为只有手动指令/无指令两种情况；全流程不再发起温度查询、不再等待温度响应。

## 7. 文档与版本对应

| 版本 | 固件 | 说明 |
| --- | --- | --- |
| V1 | 1.0.x | 只读温控执行器：定时唤醒→读温度→超阈/低阈动一次舵机→睡眠，无手动、无 OTA |
| V2 (1.5.x) | 1.5.4 | 新增手动 ON/OFF/AUTO、双通道 OTA、参数 retained 同步、模式上报、心跳重试 |
| V2 (1.6.0) | 1.6.0 | **删除全部温度功能（传感器/上下限/滞回/控制模式），完全改为纯手动控制**，RTC 结构精简，magic 递增为 `0xAC01AC03` |

## 小结

- **V1 是"只读温控执行器"**：定时唤醒 → 读温度 → 超阈/低阈动一次舵机 → 睡眠，功能简单稳定。
- **V2 1.5.x 是"双向可管理的智能执行器"**：在自动温控基础上叠加手动 ON/OFF/AUTO、前端参数在线同步与模式显示、自动 OTA + 手动 OTA 双通道升级、带重试的心跳上报。
- **V2 1.6.0 是"纯手动低功耗执行器"**：去掉温度传感器依赖与自动逻辑，只保留手动 ON/OFF 控制、参数同步、心跳与双通道 OTA，RTC/主题/主流程全面精简，与服务端 devices.json 完全对齐。

如果你需要，我可以把两份固件合并成精确的逐行 diff，或帮你基于 1.6.0 继续开发新功能。