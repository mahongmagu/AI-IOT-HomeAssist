# IoT 智能控制系统 - AI解析及定时任务V12

> 本文档为 **V12 版本**，完整整合并取代以下历史文档：
> - 《AI指令解析优V10.md》——"只"命令精确匹配、普通命令多设备处理架构
> - 《IoT 智能控制系统 - AI解析及定时任务优化V11.md》——定时任务类型、interval校验、时区/状态显示修复
>
> V12 新增核心变更：**设备组优先级高于设备控制单元** 的统一匹配规则、`/api/ai-schedule` 多目标定时任务、组展开仅下发 control 类型单元、中文时间解析强化与 AI 时间反向校验。

---

## 一、AI指令架构总览

### 1.1 系统组件

```
┌──────────────┐   scheduleKeywords 路由   ┌─────────────────────────────────┐
│  index.html  │ ───────────────────────▶ │  server-control-tcp.js (3002)   │
│  sendAi()    │   /ai-schedule           │                                 │
│              │ ───────────────────────▶ │  parseScheduleCommand ──┐       │
│              │   /ai-advanced           │  parseAdvancedCommand ─┤       │
└──────────────┘                          │                         ▼       │
                                          │                 ┌───────────────┐
                                          │                 │ Ollama LLM    │
                                          │                 │ qwen2.5:1.5b  │
                                          │                 │ (AI_MODEL可配)│
                                          │                 └───────┬───────┘
                                          │                         │ JSON解析失败
                                          │                         ▼
                                          │                 ┌───────────────┐
                                          │                 │ 备用解析(纯规则)│
                                          │                 └───────────────┘
                                          │                         │
                                          │        ┌────────────────┴───────────────┐
                                          │        ▼                                ▼
                                          │  即时控制: processAiResult       定时: resolveScheduleTargets
                                          │  → sendMqttControl               → 多目标循环创建任务
                                          │  → updateDeviceStatus            → scheduledTasks + schedules.json
                                          └─────────────────────────────────┘
```

- **前端**：`index.html` 的 `sendAi()`（约第2234行）负责指令路由
- **控制服务**：`server-control-tcp.js`（端口 `CONTROL_SERVICE_PORT=3002`），承载全部 AI 解析与定时任务逻辑
- **LLM**：`@langchain/ollama` 的 `ChatOllama`，模型取自环境变量 `AI_MODEL`（默认 `qwen2.5:1.5b`）——小模型不可靠，**所有 LLM 输出均需服务端规则校验兜底**
- **设备数据**：`devices.json`（经 `data-manager.js` 的 `getDevices()` 读取，自动排除 `lastUpdated` 元数据键），运行时缓存于 `cachedDevices`
- **任务持久化**：`schedules.json`，服务启动时 `initSchedules()` 加载恢复

### 1.2 认证白名单

三个 AI 接口均为公开路由，无需 Token：

```
PUBLIC_ROUTES = ['/auth', '/auth/config', '/ai', '/ai-schedule', '/ai-advanced']
```

---

## 二、前端指令路由（sendAi）

前端按**关键词**决定指令走定时解析还是即时控制：

```javascript
const scheduleKeywords = [
  '点', '分', '秒', '时', '刻', '钟',
  '今天', '明天', '后天', '昨天', '前天',
  '每天', '每周', '每月', '每年',
  '周一', '周二', '周三', '周四', '周五', '周六', '周日', '这周', '下周', '上周',
  '上午', '下午', '晚上', '凌晨', '深夜',
  '定时', '提醒', '预约', '计划', '稍后', '今晚', '当天', '当月', '本周', '本月', '今年'
];
const apiEndpoint = hasScheduleKeyword ? '/ai-schedule' : '/ai-advanced';
```

| 指令 | 命中关键词 | 路由 |
| ---- | ---------- | ---- |
| "打开电视" | 无 | `/api/ai-advanced` |
| "只开电视" | 无（"只"**不在**关键词表） | `/api/ai-advanced` |
| "十九点二十五分打开电视" | 点、分 | `/api/ai-schedule` |
| "十九点二十五分只开电视" | 点、分 | `/api/ai-schedule` |
| "五分钟后开灯" | 分 | `/api/ai-schedule` |

前端仅使用响应中的 `msg` 字段展示结果；定时指令成功后会刷新设备详情页。

---

## 三、核心匹配规则（V12：设备组优先级高于控制单元）

### 3.1 规则定义

以设备组"电视"（dskg）为例，其包含 control 类型单元"电视"（`..._dianshi-9088`）、"机顶盒"（`..._jidinghe-9921`）及一个 heartbeat 类型单元"心跳"：

| 指令 | 匹配结果 | 说明 |
| ---- | -------- | ---- |
| "打开电视" / "十九点二十五分打开电视" | 设备组"电视"下**全部 control 单元**（电视 + 机顶盒） | 无"只"字且设备组与单元均能匹配时，**设备组优先** |
| "只开电视" / "十九点二十五分只开电视" | 仅精确匹配 control 单元"电视" | 含"只"字时按指令文本提取目标名，精确匹配单个单元 |
| "打开机顶盒" / "十九点二十五分打开机顶盒" | 仅单元"机顶盒" | "机顶盒"是单元名而非设备组名，走单元级匹配 |
| "打开灯" | 灯组唯一 control 单元"客厅灯" | 组展开自动排除 heartbeat 单元 |

要点：

1. **组展开只下发 control 类型单元**：`isControlUnit(unit)` 判定 `unit.type === 'control' || unit.type === undefined`，heartbeat/state/data/text 类型一律排除，修复了此前 heartbeat 单元也会被下发 ON/OFF 的问题
2. **"只"命令的匹配优先级**：指令文本提取的目标名（`extractOnlyTargetName`）→ AI 返回的有效 slot → 组内第一个 control 单元。文本优先确保即使 LLM 返回错误 slot，仍忠实用户意图
3. **模糊匹配两轮制**：精确匹配（displayName/groupName 全等）优先，其次模糊匹配（"电视机"→"电视"，双向 includes）

### 3.2 即时控制路径（/api/ai-advanced）

整合自 V10，组展开处均已加入 control 类型过滤。

#### "只"命令处理流程（精确匹配）

```
用户输入 "只关客厅电视"
        │
        ▼
  提取目标名称（移除动作词）→ "客厅电视"
        │
        ▼
┌───────────────────────────────┐
│ 阶段1: 优先匹配设备单元名称   │
│ 结果: 唯一匹配 → 直接返回    │
│ 结果: 多个匹配 → 进入阶段2   │
│ 结果: 无匹配 → 进入阶段2     │
└───────────────────────────────┘
        │
        ▼
┌───────────────────────────────┐
│ 阶段2: 结合设备组名称匹配     │
│ 结果: 唯一匹配 → 直接返回    │
│ 结果: 多个匹配 → 进入阶段3   │
│ 结果: 无匹配 → 进入阶段3     │
└───────────────────────────────┘
        │
        ▼
┌───────────────────────────────┐
│ 阶段3: 结合位置信息匹配       │
│ 结果: 唯一匹配 → 直接返回    │
│ 结果: 多个匹配 → 进入阶段4   │
│ 结果: 无匹配 → 返回错误提示   │
└───────────────────────────────┘
        │
        ▼
┌───────────────────────────────┐
│ 阶段4: 位置+设备组合匹配      │
│ 结果: 唯一匹配 → 直接返回    │
│ 结果: 多个/无匹配 → 返回错误 │
└───────────────────────────────┘
```

#### 普通命令处理流程

```
用户输入 "关电视" 或 "关闭电视和空调"
        │
        ▼
  检测是否多设备指令（含"和"、"与"、"、"、"，"、"以及"、"还有"分隔符）
        │
    ┌────┴────┐
    │         │
   是        否
    │         │
    ▼         ▼
多设备处理   单设备处理
    │         │
    ▼         ▼
分割设备名  ┌───────────────────────────────┐
分别匹配    │ 阶段1: 匹配设备组名称         │
合并去重    │ 结果: 1个 → 该组全部control单元│
            │ 结果: 多个 → 结合位置筛选     │
            │ 结果: 0个 → 进入阶段2        │
            └───────────────────────────────┘
                    │
                    ▼
            ┌───────────────────────────────┐
            │ 阶段2: 匹配控制单元名称       │
            │ 结果: 1个 → 直接返回          │
            │ 结果: 多个 → 结合位置筛选     │
            │ 结果: 0个 → 返回错误提示      │
            └───────────────────────────────┘
```

`processAiResult` 执行阶段按单元类型分发：control → `sendMqttControl` 下发并更新数据库状态；state/text/data → 返回查询结果；组展开兜底分支同样仅收集 control 单元。

#### 处理逻辑对比

| 指令类型           | 处理方式          | 返回结果                       |
| ------------------ | ----------------- | ------------------------------ |
| `"只关电视"`       | 精确匹配单元名称  | 单个设备单元                   |
| `"只关客厅电视"`   | 位置+单元组合匹配 | 单个设备单元                   |
| `"关电视"`         | 匹配设备组        | 设备组下所有 control 单元      |
| `"关闭电视和空调"` | 多设备处理        | 两个设备组的所有 control 单元  |
| `"关客厅灯"`       | 位置+设备组匹配   | 客厅灯设备组所有 control 单元  |
| `"关不存在的设备"` | 无匹配            | 错误提示 + 建议指令            |

### 3.3 定时路径（/api/ai-schedule）——V12 多目标架构

定时路径复用与即时控制一致的"组优先/只精确"规则，核心入口为 `resolveScheduleTargets(text, parsed)`：

```
parseScheduleCommand(text)  ← Ollama 解析 + 服务端校验修正
        │
        ▼
resolveScheduleTargets(text, parsed)
        │
        ├─ 1. 匹配设备组（精确 → 模糊"电视机"→"电视"）
        │
        ├─ 2. 组匹配成功：
        │      ├─ 含"只" → 文本目标名 → AI slot → 首个control单元（单目标）
        │      └─ 无"只" → 组内全部 control 单元（多目标）
        │
        ├─ 3. 无组匹配：AI有效slot / 全局单元名（"机顶盒"）/ findSlotByName 兜底
        │
        ▼
for (const target of targets)  ← 每个目标独立创建定时任务
        │
        ├─ once: setTimeout → 到点 sendMqttControl，执行后自动删除
        ├─ daily: setTimeout + setInterval（24h）
        ├─ weekly: setTimeout + setInterval（7天）
        └─ interval: setInterval + 立即执行一次
```

**关键行为**：

- "十九点二十五分打开电视" → 为"电视"和"机顶盒"两个单元**各创建一个** schedule（任务ID分别为 `{slot}-{timestamp}`）
- "十九点二十五分只开电视" → 仅为"电视"单元创建 schedule
- 多目标时任务名称列出各单元名（如 `19:25 打开电视、机顶盒`）
- `parseScheduleCommand` 内的 slot 校验链：AI slot 无效（如 `"1"`）→ `findSlotByName` 模糊查找 → 仍无则置 null，交给 `resolveScheduleTargets` 组级解析

---

## 四、时间解析能力

### 4.1 支持的时间格式

| 类别 | 示例 | 解析结果 |
| ---- | ---- | -------- |
| 中文数字绝对时间 | "十九点二十五分"、"十七点二十五" | 19:25 / 17:25 |
| 时段前缀 | "晚上7点"、"下午3点15分"、"凌晨12点"、"中午12点" | 19:00 / 15:15 / 00:00 / 12:00 |
| 午夜处理 | "晚上12点开灯"、"晚上十二点" | 24:00（午夜） |
| "刻"表达 | "十点一刻"、"九点三刻" | 10:15 / 09:45 |
| "半"表达 | "9点半"、"下午三点半" | 09:30 / 15:30 |
| 数字时间 | "6:10"、"21:00"、"晚上8点10分" | 06:10 / 21:00 / 20:10 |
| 相对时间 | "五分钟后"、"两分钟后"、"半小时后"、"1小时后" | once + 延迟执行 |
| 周期间隔 | "每隔10分钟"、"每五分钟" | interval 任务 |

### 4.2 AI 输出校验与修正（不盲信 LLM）

`parseScheduleCommand` 对 LLM 输出执行四层校验：

1. **JSON 清理**：移除 ```` ```json ```` 围栏、`//` 单行注释、多余空白
2. **"后"字强制修正**：输入含"后"时，`extractRelativeTime` 提取相对时间，强制 `recurring='once'`
3. **"每/每隔"强制修正**：`recurring` 被错误识别为 once 时修正为 interval
4. **AI 时间反向校验**（`correctScheduleTimeFromInput`）：用用户原始输入重新解析绝对时间，与 AI 返回的 `HH:MM` 比对，不符则改写。典型场景：用户输入"十九点二十五分打开电视"，AI 返回 `21:25`，校验后修正为 `19:25`（interval 类型跳过此校验）

底层保障函数：

- `chineseToNumber`：统一版本，支持中文数字、阿拉伯数字、"两"
- `parseTimeOfDay`：从指令文本解析 `{hour, minute}`，支持中文分钟、"刻"、时段调整、"晚上12点"→24
- `convertTimeToDateTime`：`HH:MM` / 中文绝对时间 / 相对时间（`^(\d+)(分钟|小时|秒)$` 锚定整体格式）→ `Date` 对象；空串返回 null 不崩溃
- `fallbackParseSchedule`：LLM 解析失败时的纯规则兜底，timePatterns 支持中文/阿拉伯数字分钟捕获

---

## 五、API 调用方式

基础地址：`http://<SERVER_IP>:3002`（`CONTROL_SERVICE_PORT`）

### 5.1 POST /api/ai-advanced（即时控制，前端默认）

```bash
curl -X POST http://<your-IP>:3002/api/ai-advanced \
  -H "Content-Type: application/json" \
  -d '{"text": "十九点二十五分只开电视"}'
```

成功响应：

```json
{
  "code": 200,
  "msg": "AI高级解析完成，处理了 1 个设备",
  "details": [
    {
      "code": 200,
      "msg": "AI解析：通过内网TCP执行ON成功，目标：插槽 keting-dskg-70483120_dianshi-9088 (type: control)",
      "success": true,
      "slot": "keting-dskg-70483120_dianshi-9088",
      "unitType": "control"
    }
  ]
}
```

### 5.2 POST /api/ai-schedule（定时任务）

```bash
curl -X POST http://<your-IP>:3002/api/ai-schedule \
  -H "Content-Type: application/json" \
  -d '{"text": "十九点二十五分打开电视"}'
```

成功响应（组展开为多目标时 `taskIds` 为数组，`taskId` 为首个任务ID）：

```json
{
  "code": 200,
  "msg": "一次性定时任务已设置：2026/10/28 19:25:00 打开电视、机顶盒",
  "taskId": "keting-dskg-70483120_dianshi-9088-1761953100000",
  "taskIds": [
    "keting-dskg-70483120_dianshi-9088-1761953100000",
    "keting-dskg-70483120_jidinghe-9921-1761953100000"
  ],
  "schedule": {
    "action": "打开",
    "device": "电视、机顶盒",
    "slot": "keting-dskg-70483120_dianshi-9088",
    "time": "19:25",
    "recurring": "once",
    "weekday": null
  },
  "taskList": { "...": "当前全部任务（不含timer句柄）" }
}
```

错误响应：

| 状态码 | msg | 触发条件 |
| ------ | --- | -------- |
| 400 | 无效的输入，需要文本内容 | text 为空或非字符串 |
| 400 | 无法解析定时指令 | LLM 与备用解析均失败 |
| 400 | 解析结果不完整，请检查指令格式 | action/device/time 缺失 |
| 400 | 无法找到对应的设备控制单元 | `resolveScheduleTargets` 返回空 |
| 400 | 无法解析时间格式: xxx | once 时间无法转换为 Date |
| 400 | 定时时间必须在未来 | once 目标时间已过 |
| 400 | 无效的间隔时间，最小为1分钟 | interval < 60000ms |
| 500 | 服务器内部错误 | 异常兜底 |

### 5.3 POST /api/ai（基础版，CLI/调试用）

单目标解析 + 单元执行，逻辑同 ai-advanced 但不返回批量 details。前端不使用此接口。

---

## 六、定时任务类型与持久化

| 类型 | recurring 值 | 说明 | 触发机制 |
| ---- | ------------ | ---- | -------- |
| 一次性任务 | `once` | 执行一次后自动删除 | `setTimeout`，到点后从 `scheduledTasks` 移除并落盘 |
| 每日任务 | `daily` | 每天指定时间执行 | 首次 `setTimeout` + 24h `setInterval` |
| 每周任务 | `weekly` | 每周指定日期执行 | 首次 `setTimeout` + 7天 `setInterval` |
| 周期性任务 | `interval` | 每隔X分钟/小时执行 | `setInterval` + 创建时立即执行一次 |

- 任务经 `getSchedulesForSave()` 序列化（剥离 timer 句柄）写入 `schedules.json`，服务重启时 `initSchedules()` 恢复
- interval 任务创建即执行一次首拍；最小间隔 1 分钟
- interval 值双重校验：AI 返回的毫秒数与用户原文（`每(隔)?N(分钟|小时)`）重新解析值比对，差异超 1 分钟时采用用户输入值

## 七、关键函数索引

### 7.1 设备匹配与执行（server-control-tcp.js）

| 函数 | 功能 | 位置（约） |
| ---- | ---- | ---------- |
| `sendAi()` | 前端关键词路由 | index.html:2234 |
| `parseAdvancedCommand` | 即时指令 AI 解析入口，按"只"分发 | :2053 |
| `processOnlyCommand` | "只"命令四阶段精确匹配 | :2181 |
| `processNormalCommand` | 普通命令：组匹配（control过滤）→ 单元匹配 → 位置筛选 | :2360 |
| `processMultiDeviceCommand` | 多设备指令分割与合并去重 | :2570 |
| `matchSingleDevice` | 单设备匹配（组优先，仅 control） | :2633 |
| `extractAction` | 提取动作 ON/OFF | :2689 |
| `fallbackParse` | 即时指令备用解析 | :2702 |
| `generateSuggestions` | 生成指令建议（最多5条随机） | 备用解析之后 |
| `processAiResult` | 执行解析结果（组展开兜底仅 control） | :2965 |
| `isControlUnit` | 判定 control 类型单元 | :3532 |
| `parseScheduleCommand` | 定时指令 AI 解析 + 四层校验 | :3320 |
| `correctScheduleTimeFromInput` | AI 时间反向校验修正 | :3295 |
| `isValidSlotId` | slot 是否为有效单元ID | :3479 |
| `findSlotByName` | 两轮制设备名匹配（精确→模糊） | :3491 |
| `findUnitInConfig` | 组内单元匹配（空名回退首个 control 单元） | :3514 |
| `extractOnlyTargetName` | 提取"只"后目标名 | :3539 |
| `resolveScheduleTargets` | **V12核心**：定时多目标解析（组优先/只精确） | :3556 |
| `fallbackParseSchedule` | 定时指令纯规则兜底 | :3635 |
| `convertTimeToDateTime` | 时间字符串 → Date（绝对/中文/相对） | :3837 |

### 7.2 时间解析

| 函数 | 功能 | 位置 |
| ---- | ---- | ---- |
| `chineseToNumber` | 中文数字/阿拉伯数字/"两" → 数值 | :75 |
| `extractRelativeTime` | "X分钟后" → 规范化字符串（"两分钟后"→"2分钟"） | :106 |
| `parseTimeOfDay` | 指令文本 → `{hour, minute}`，支持时段/"刻"/"半"/午夜 | :151 |
| `getNextOccurrenceForTime` | 计算下一次触发时间 | — |

---

## 八、日志体系与问题处理

### 8.1 日志前缀速查

| 日志前缀 | 含义 |
| -------- | ---- |
| `==================== AI指令请求 ====================` | /api/ai 入口，含用户原始输入 |
| `==================== AI高级指令请求 ====================` | /api/ai-advanced 入口 |
| `==================== AI定时指令请求 ====================` | /api/ai-schedule 入口 |
| `AI高级解析原始响应:` / `AI定时解析原始响应:` | LLM 原始输出（排查解析问题的第一现场） |
| `AI高级解析结果:` / `AI定时解析结果:` | 标准化后的解析结果 |
| `处理"只"命令：` / `处理普通命令：` | 分发到对应处理器 |
| `阶段1 - 设备组匹配结果: N 个` 等 | 匹配阶段追踪 |
| `[定时验证] ...` | 四层校验修正动作（含"已修正"明细） |
| `备用定时解析:` / `备用解析` | LLM 失败进入规则兜底 |
| `[AI定时任务] 一次性任务已保存到文件: {taskId}` | 任务落盘 |
| `[定时任务] 执行 {taskId}: {slot} -> {cmd}` | once 任务到点执行 |
| `[日任务]` / `[周任务]` / `[周期任务]` | 各类型任务执行/循环定时器启动 |
| `AI批量操作完成，共处理 N 个设备单元` | 组展开批量下发结果 |

### 8.2 常见问题排查

| 现象 | 根因 | 处理 |
| ---- | ---- | ---- |
| "每隔20分钟"触发 RangeError（历史） | `convertTimeToDateTime` 不支持相对时间 | 已支持"X分钟/小时"整体格式解析 |
| "每隔10分钟"解析为每天10:00（历史） | 提示词缺 interval 说明 | 提示词已加 interval 类型与"后/每"区分规则 |
| "每天早上10点"解析为08:00（历史） | AI 时段理解错误 | 提示词加时段转换规则 + `correctScheduleTimeFromInput` 反向校验 |
| AI 返回 JSON 含注释/围栏导致解析失败（历史） | LLM 输出污染 | cleanResponse 四步清理 |
| AI interval 值错误 10分钟→1分钟（历史） | AI 计算错误 | 用户原文重新解析比对，差异>1分钟即改写 |
| "十九点二十五分打开电视"定时到 21:25 | LLM 时间换算错误 | `[定时验证] AI时间与用户输入不符，已修正: AI返回 21:25 -> 用户输入 19:25` |
| AI 返回 device="电视机"、slot="1" | LLM 字段不可靠 | `findSlotByName` 模糊匹配 + `resolveScheduleTargets` 组级解析 + slot 垃圾值置 null |
| "打开电视"时 heartbeat 单元收到 ON/OFF | 组展开未过滤单元类型 | V12 起 `isControlUnit` 过滤，仅 control 下发 |
| 中文时间（"十七点二十五"）解析失败 | 曾存在重复定义的残缺 `chineseToNumber` 覆盖完整版本 | 已删除重复定义，保留支持阿拉伯数字/"两"的完整版本 |
| 定时时间前端显示偏差8小时（历史） | `new Date()` 时区转换 | 前端直接从 ISO 字符串提取 `T(HH:MM)` |
| state/data 类型单元显示 OFFLINE（历史） | 渲染未区分单元类型 | 仅 control 保留 OFFLINE，其余显示实际值 |
| 指令不明确 | 无法匹配任何设备/单元 | 返回 `action:'NULL'` + 错误提示 + `generateSuggestions` 动态建议（含"只"前缀与位置组合） |

### 8.3 排查流程建议

1. 看入口日志确认用户原始输入与路由是否正确
2. 看 `AI定时解析原始响应` 判断 LLM 输出是否为合法 JSON、字段是否合理
3. 看 `[定时验证]` 系列日志确认校验修正链是否介入
4. 看 `[AI定时任务] ...已保存到文件` 与 `当前任务列表` 确认目标任务ID是否创建
5. 任务未执行时按类型查 `[定时任务]`/`[日任务]`/`[周任务]`/`[周期任务]` 执行日志

### 8.4 MQTT 主题结构

| 设备单元类型 | MQTT主题格式 | 示例 |
| ------------ | ------------- | ---- |
| control 类型 | `iot/device/{unitId}/control` | `iot/device/keting-lyws-57134878_liyuweishiqi-2169/control` |
| data 类型 | `iot/device/{unitId}/datasetting` | `iot/device/keting-lyws-57134878_feedspeed-6847/datasetting` |
| state 类型 | `iot/device/{unitId}/state` | `iot/device/{unitId}/state` |

定时任务到点后通过 `sendMqttControl(cmd, slot)` 向内网 MQTT TCP 下发，control 主题 payload 为 `ON`/`OFF`。

---

## 九、验证结果

### 9.1 V11 历史验证

| 测试场景 | 输入指令 | 预期结果 | 实际结果 |
| -------- | -------- | -------- | -------- |
| 相对时间 | 每隔20分钟鲤鱼喂食 | interval任务，间隔20分钟 | ✅ 通过 |
| 周期性间隔 | 每隔10分钟开鲤鱼喂食 | interval任务，间隔10分钟 | ✅ 通过 |
| 每日定时 | 每天上午10:00开鲤鱼喂食 | daily任务，10:00执行 | ✅ 通过 |
| 时段解析 | 每天晚上8点开灯 | daily任务，20:00执行 | ✅ 通过 |
| 时区显示 | 服务器存储10:00 | 前端显示10:00 | ✅ 通过 |
| 设备状态 | state类型设备离线 | 显示实际值，不显示OFFLINE | ✅ 通过 |

### 9.2 V12 验证（46项行为测试 + 57项回归全通过）

| 测试组 | 覆盖场景 | 结果 |
| ------ | -------- | ---- |
| resolveScheduleTargets 组优先 | "十九点二十五分打开电视"（含AI给有效slot/垃圾slot/模糊设备名三种输入）→ 电视+机顶盒 | ✅ 16/16 |
| "只"精确 | "只开电视"（含AI给错误slot仍以文本为准）→ 仅电视单元 | ✅ |
| 单元级 | "打开机顶盒"/"只开机顶盒" → 仅机顶盒 | ✅ |
| control过滤 | 灯/珊瑚缸/鲤鱼缸/扫地机组展开均排除 heartbeat/state/data | ✅ |
| 中文时间回归 | 十九点二十五分→19:25、十七点二十五→17:25、晚上7点→19:00、九点三刻→09:45、晚上12点→24:00 | ✅ |
| AI时间反向校验 | AI返回21:25修正为19:25；正确值不变；interval跳过 | ✅ |
| fallback/convert回归 | 空串不崩溃、"30分钟"相对解析、备用解析全字段 | ✅ |

---

## 十、注意事项

1. **修改后必须重启服务生效**：`pm2 restart` 或 `pm2 delete AI-CTL-server` 后重新 `pm2-ctl`
2. **interval 任务最小间隔为 1 分钟**，小于 1 分钟会被拒绝
3. **AI 提示词中的时段规则**需与 `parseTimeOfDay`/`convertTimeToDateTime` 代码逻辑保持一致，修改任一侧需同步另一侧
4. **LLM 输出永远不可盲信**：新增指令格式时，同步为 `parseScheduleCommand` 校验链与 `fallbackParseSchedule` 规则兜底补充对应模式
5. **时区处理**：服务器存储 UTC ISO 时间，前端显示直接提取 `T(HH:MM)` 部分，避免 `new Date()` 本地时区转换
6. **设备状态显示**：仅 control 类型显示 OFFLINE，其他类型显示实际值
7. **"只"字路由特性**："只开电视"不含定时关键词时走 `/api/ai-advanced`（即时执行）；"十九点二十五分只开电视"因含"点/分"走 `/api/ai-schedule`（定时），两条路径的"组优先/只精确"规则已对齐
8. **组展开语义**：对设备组的操作（打开/关闭/定时）始终作用于组内**全部 control 类型单元**；仅需单个单元时必须使用"只"前缀或直接指明单元名（如"机顶盒"）
