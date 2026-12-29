# Release Notes

> 汇总各模块版本演进与近期变更。历史版本目录（`iot-web-ai/v8`~`v11`、`HarmonyOS-ArkTS/v1`~`v12` 等）均为快照备份，**当前维护版本为 `iot-web-ai/v`、`HarmonyOS-ArkTS/v`、`HarmonyOS-ArkTS/lite-v`、`Android/lite-v-android`、`ESP/*`**。

---

## 服务端及 H5 前端（iot-web-ai/v）

### v11.5.3（2026-12-01）— 定时任务时间偏移根治（ISO 误解析 + 时长格式）

- **事故现象**：App 定义"一小时后关闭扫地机"（快速选择时长 `01:00:00`），任务被排到凌晨 01:00 执行；H5 重新编辑为 11:59、提交正确的 ISO `2026-12-01T03:59:00.000Z` 后，服务端却存成 `2026-12-01T19:59:00.000Z`（= 次日 03:59 北京时间），H5 界面显示"一次性 03:59"，实际执行时间错误。
- **根因一（ISO 误解析，直接原因）**：`POST/PUT /api/schedule` 中 `parseChineseTimeExpression` 对完整 ISO 日期时间字符串仍按中文时刻表达解析，正则把其中的 `T03:59` 误提取为"本地时刻 03:59"，因已过当前时刻滚动到次日——正确的 UTC 时间被偏移 16 小时（11:59 → 次日 03:59）。
- **根因二（时长格式）**：App 快速选择提交的时长 `H:MM:SS`（如 `01:00:00` = 1 小时后）被 `convertTimeToDateTime` 按 `split(':')` 拆成时刻"凌晨 01:00"，而非"从现在起 +1 小时"。
- **修复**（仅 `server-control-tcp.js`）：① `parseChineseTimeExpression` 对 `YYYY-MM-DD(T| )…` 完整日期时间字符串直接返回 null，交由标准 `new Date()` 解析；② `parseChineseTimeExpression` / `convertTimeToDateTime` / `extractRelativeTime` / `fallbackParseSchedule` 全面支持 `H:MM:SS` 时长格式（按"从现在起的延迟"计算）；③ POST/PUT 中裸 `HH:MM` 每日/每周任务的时区双重偏移修正：`localTime.getTime() + getTimezoneOffset()*60000` → `localTime.toISOString()`（与原代码注释意图一致）。
- **回归验证**：用户场景复现 12/12 通过；`晚上六点十分`、`每天08:00`、`18:45`、`一小时后`、`晚上8点` 等原有时间表达行为不变；`node --check` 通过；`test-ai-resolver.js` 62 通过 / 5 失败（均为设备单元解析问题，与本次无关、修复前已存在）。
- **部署注意**：仅需更新 `server-control-tcp.js` 并 `pm2 restart AI-CTL-server`；已保存的错误任务（time=`19:59:00.000Z`）不会自愈，需删除重建或修复部署后重新编辑一次。

### v11.5.2（2026-11-30）— devices.json 并发损坏根治

- **事故根因**：`DataManager.writeData` 原子写入使用固定临时文件名 `devices.json.tmp`，AI-CTL / AI-CFG / AI-STA 多进程共享同一 tmp 文件时，并发 `open('w')` 截断 + 交错写入 + `rename` 产生跨进程竞态，最终替换成功的文件为两段 JSON 的字节级混合——表现为"合法 JSON 尾部多出/丢失字符"。2026-11-29 凌晨即由此导致 `devices.json` 被写坏，三个服务陆续报 `SyntaxError: Unexpected non-whitespace character after JSON at position 10923`。
- **根治方案**：`writeData` 临时文件名改为每进程唯一（`devices.json.tmp-<PID>-<时间戳>-<随机串>`），彻底消除跨进程共享临时文件的竞态；`server-config.js` / `server-control-tcp.js` / `server-status-ws.js` 三处 `fs.watch` 临时文件过滤逻辑同步适配新命名规则。
- **急救恢复**：清除 `devices.json` 尾部多余字符恢复可解析（损坏原件备份为 `devices.json.corrupt-20261129`）。
- 已知遗留：多进程对同一设备字段并发写仍为"最后写入覆盖"的 `read-modify-write` 语义，后续如需可引入进程级文件锁。

### v11.5（2026-10-31）— 离线残留清理与缓存时序

- **恢复在线清理 OFFLINE 残留**：`updateDeviceActive` 在设备恢复在线时删除 `cachedStates` 中的 `'OFFLINE'` 超时残留，消除 `/api/status` 中 `states` 与 `online` 自相矛盾导致的设备组离线卡死。
- **配置加载只补缺失**：`loadInitialDevices` / `watchDevicesFile` 热重载由整体重置改为仅补充缺失单元，devices.json 静态占位（如水位 `unknown`）不再覆盖 retained 重放已写入的真实值。
- **MQTT 连接时序后移**：`connectMqttWhenReady()` 移至 `loadInitialDevices()` 之后执行，broker retained 重放不再因配置未加载而被丢弃，"变化才上报"的单元在服务重启后可立即恢复真实值。
- **状态服务同步修复**：`server-status-ws.js` 热重载同样改为"仅补缺失"（排除 heartbeat 单元），WS 初始推送不再用陈旧缓存覆盖客户端正确值。
- **v11.5.1**：`server-status-ws.js` 增加启动版本标记日志 `[VERSION]`，便于确认部署版本。

### 其他近期变更

- **模式失步系统性修复**（2026-11-08）：新增 `mode` 主题（`iot/device/{unitId}/mode`，retained）与 `syncUnitModeAndStatus` 集中落库；服务端订阅 `iot/device/+/mode` 同步 `devices.json` 的 `modeManual`；**模式真值来源改为设备端上报**，失步自动纠正。`/api/control-slot` MANUAL/AUTO 切换持久化 `modeManual`（仅 modeCapable 单元），且不再把指令字符串写入 `status`。
- **定时任务 NaN:NaN 立即执行修复**（2026-11-09）：`parseRecurringTimePoint()` 统一解析时间点（兼容纯 `HH:mm`），recurring POST/PUT 与 `restoreTask` 拒绝非法时间（400/降级），杜绝 `new Date("11:00")` → NaN → 任务立即执行的问题。
- **权威目录变更**（2026-10-26）：服务端权威目录由 `iot-web-ai/v11` 变更为 `iot-web-ai/v`，后续所有服务端改动在 `v` 目录进行。

### V12 / v11.4（2026-10-12）— heartbeat 统一离线信号源

- 离线判定从「按 lowPower/正常分流、依赖业务消息」收敛为「**所有设备统一以 heartbeat 心跳为唯一离线信号源**」，根除 MQTT retained 重放导致的离线误判。
- 全量 retained 过滤、离线超时倍率参数化（`LOW_POWER_TIMEOUT_MULTIPLIER`，默认 3）、向后兼容分流、「唤醒时间」单元自动管理（自动添加/删除/修复）。
- 配套全部 ESP 固件统一加入 heartbeat 发布逻辑。
- **AI 解析（V12）**：设备组优先级高于设备控制单元的统一匹配规则；`/api/ai-schedule` 多目标定时任务；组展开仅下发 control 类型单元；中文时间解析强化与 AI 时间反向校验。

### 更早版本

| 版本 | 变更 |
| --- | --- |
| v11.2 | 统一认证模块 `auth.js`（MQTT 凭据、Token、认证中间件，三服务共享） |
| v11.1 | 场景自动化模块 `server-auto.js`（条件 AND/OR 组合触发动作，CRUD + 自动评估引擎） |
| v11 | 状态服务端口 8084→8090；控制服务挂载 OTA 路由；配置服务 lowPower 解析 + 静态资源安全过滤 |
| v10 | AI 指令解析优化："只"命令精确匹配、普通命令多设备处理 |
| v9 | 前端认证功能（Token 认证、登录失败锁定） |
| v8.x | HTTP OTA 自动升级、MQTT retained 策略统一、手动/自动模式切换、设备离线检测 |
| v2.2.1 | 初始版本（2026-05-07） |

---

## 鸿蒙全功能版 App「AI智家」（HarmonyOS-ArkTS/v）

含设备管理、设备单元管理、场景自动化、拖动排序等完整功能。

- **低功耗设备图标标识**（2026-11-10）：设备组卡片右上角显示"低功耗设备"角标（`lowPower` 标记，绿色 #20c997），LazyForEach key 纳入 lowPower。
- **定时任务 HH:mm 修复**（2026-11-09）：快速选择时间转 ISO 提交，`getTimeDisplay()` 兼容裸 `HH:mm`，与 lite-v 同步修复。
- **离线残留守卫**（2026-10-31）：`WebSocketService.seedCachedStates` 对 `states` 的 OFFLINE 值增加 online 标志守卫，设备恢复在线后设备组不再显示离线。
- **拖动排序**（2026-10-26）：长按组卡片/单元卡片拖动排序，持久化到服务端 devices.json。
- **V12 heartbeat 兼容**（2026-10-22）：对照服务端 V12 离线检测实施兼容性修复（隐藏心跳单元、离线判定适配）。

## 鸿蒙 lite 版 App「智家」（HarmonyOS-ArkTS/lite-v）

不含设备管理功能，聚焦设备控制、定时任务与 AI 控制。

- **低功耗设备图标标识**（2026-11-10）：同全功能版方案（`DeviceIconAndPowerButton` Stack TopEnd 布局 + lowPower 角标）。
- **定时任务 NaN 修复**（2026-11-09）：`DeviceDetail.ets` 快速选择走 `convertHHMMToISO()`；`ScheduleModel.ets` 显示兼容裸 `HH:mm`。
- **V12 heartbeat 兼容**（2026-10-22）：对照服务端 V12 统一以 heartbeat 为离线信号源实施兼容性修复。
- **三端差距修复**（2026-10-08）：参照设备状态刷新逻辑分析修复 7 个差距问题（启动/回前台 state 单元自动刷新到当前值等）。

## Android App（Android/lite-v-android）

Kotlin + Jetpack Compose（Material 3），对齐鸿蒙 lite 版功能。

- **定时任务路由修复**（2026-11-08）：`DeviceDetailScreen` 创建定时任务的路由反转修复——仅一次性（ONCE）走 `/api/schedule`，每天/每周/间隔统一走 `/api/schedule/recurring`，修复"每天"任务被存成一次性、执行一次后被删除的问题。
- **统一认证对齐**（2026-10-09）：对齐服务端 v11 统一认证（Token + 登录锁定 + 凭证加密存储）。
- 语音输入采用华为 HMS ML Kit ASR（标准 SpeechRecognizer 在部分系统不可用的替代方案）。

## ESP 固件（ESP/）

### ESP12-IoT-yugang-s 小丑鱼缸控制器（FW 1.0.21，2026-11-09）

- **1.0.21**：温度故障上报 60s 节流（消除 ~40 条/分钟 retained 风暴）；modesSettled 对账补发 tempHigh/tempLow；头注释 300ms→800ms 修正。
- **1.0.20**（2026-11-09 崩溃风险审查修复）：`checkHttpOta()` 响应体限长（0~128 字节，防 OOM）；`reconnect()` 改非阻塞（单次尝试 + 5s 节流 + WiFi 掉线跳过，修复 broker 掉线阻塞 loop 导致水泵无法自动停泵的水箱溢出风险）；`flushPendingClear()` 掉线保持待清 retained 标记，防"幽灵指令"重放。
- **1.0.19/1.0.20**：新增 `mode` 主题 retained 上报（`reportModes()`，带变更检测，断网补报），模式真值以设备端为准。
- **1.0.16~1.0.17**：温度异常值语义上报（`disconnect`/`error`）；开机 OneWire 探测诊断；首报加速。
- **1.0.14**：MANUAL 语义修正——切入手动后自动动作完全挂起；模式 EEPROM 延迟持久化（重启不丢失）。

### 其他固件

- **全部固件**：统一加入 heartbeat 心跳发布（服务端 V12 配套）。
- **ESP12_IoT_AC01 空调手指机器人**：低功耗 DeepSleep + 舵机滞回温控 + RTC 持久化 + 双模式 OTA（设计文档已完善）。
- **ESP12_IoT_wdj 低功耗温度计**：DS18B20 + DeepSleep 定时唤醒 + HTTP OTA，远程配置上报间隔，README 与设计文档齐备。

## 小爱音箱集成（xiaoai/）

- 提供《小爱音箱 + Home Assistant (HA) + 自定义 API 完整集成文档》：Xiaomi MIoT 集成接入小爱、语音文字经 HA 自动化（推荐 shell_command 方案）转发到本系统 AI 接口，实现"打开扫地机"等语音控制。
- 提供《HomeAssistant 集成小爱音箱 Play（xiaomi-miot 方案）操作手册》。