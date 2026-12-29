// 场景自动化数据模型

// 场景条件：设备单元的状态/值判断，支持 AND/OR 链式组合
export interface SceneCondition {
  id: string;
  unitId: string;
  unitName: string;
  unitType: string;
  operator: string; // '>' '>=' '<' '<=' '==' '!='
  value: string;
  logic: string; // 'AND' / 'OR'，与上一条条件的逻辑关系，首条忽略
}

// 场景动作：满足条件后执行的操作
export interface SceneAction {
  id: string;
  type: string; // 'control' / 'data' / 'text' / 'scene'
  unitId: string; // scene 类型为空
  unitName: string;
  value: string; // scene 类型为目标场景ID
}

// 场景对象
export interface Scene {
  id: string;
  name: string;
  description: string;
  enabled: boolean;
  conditions: SceneCondition[];
  actions: SceneAction[];
  createdAt?: string;
  updatedAt?: string;
  lastTriggered?: string | null;
}

// 创建/更新场景请求体
export interface SceneRequest {
  name: string;
  description: string;
  enabled: boolean;
  conditions: SceneCondition[];
  actions: SceneAction[];
}

// 场景列表响应：data 为以场景ID为key的对象
export interface SceneListResponse {
  code: number;
  msg?: string;
  data?: Record<string, Scene>;
}

// 创建/更新场景响应
export interface SceneApiResponse {
  code: number;
  msg?: string;
  data?: Scene;
}

// 删除/清空日志等基础响应
export interface SceneBaseResponse {
  code: number;
  msg?: string;
}

// 动作执行结果
export interface SceneActionResult {
  action?: string;
  unitId?: string;
  value?: string;
  ok?: boolean;
}

// 手动触发响应数据
export interface SceneTriggerData {
  ok?: boolean;
  sceneName?: string;
  results?: SceneActionResult[];
  msg?: string;
}

// 手动触发响应
export interface SceneTriggerResponse {
  code: number;
  msg?: string;
  data?: SceneTriggerData;
}

// 触发日志条件快照
export interface TriggerLogSnapshot {
  unitId?: string;
  unitName?: string;
  currentValue?: string;
  operator?: string;
  conditionValue?: string;
  satisfied?: boolean;
  logic?: string;
}

// 触发日志条目
export interface TriggerLogEntry {
  id?: string;
  sceneId?: string;
  sceneName?: string;
  source?: string;
  triggeredAt?: string;
  conditionSnapshot?: TriggerLogSnapshot[];
  actionResults?: SceneActionResult[];
  ok?: boolean;
}

// 触发日志响应数据
export interface TriggerLogData {
  logs?: TriggerLogEntry[];
  total?: number;
}

// 触发日志响应
export interface TriggerLogResponse {
  code: number;
  msg?: string;
  data?: TriggerLogData;
}

// 场景工具类
export class SceneUtil {
  static readonly OPERATORS: string[] = ['>', '>=', '<', '<=', '==', '!='];
  static readonly OPERATOR_LABELS: Record<string, string> = {
    '>': '大于',
    '>=': '大于等于',
    '<': '小于',
    '<=': '小于等于',
    '==': '等于',
    '!=': '不等于'
  };

  static getOperatorLabel(op: string): string {
    return SceneUtil.OPERATOR_LABELS[op] ?? op;
  }

  // 点击操作符徽章循环切换
  static nextOperator(op: string): string {
    const idx: number = SceneUtil.OPERATORS.indexOf(op);
    const next: number = (idx < 0 || idx === SceneUtil.OPERATORS.length - 1) ? 0 : idx + 1;
    return SceneUtil.OPERATORS[next];
  }

  static getActionTypeLabel(type: string): string {
    if (type === 'control') {
      return '控制';
    }
    if (type === 'data') {
      return '数值设置';
    }
    if (type === 'text') {
      return '文本设置';
    }
    if (type === 'scene') {
      return '场景调用';
    }
    return type;
  }

  static getSourceLabel(source: string | undefined): string {
    if (source === undefined || source === '') {
      return '未知';
    }
    if (source === 'auto') {
      return '自动触发';
    }
    if (source === 'manual') {
      return '手动触发';
    }
    if (source === 'periodic') {
      return '定时兜底';
    }
    if (source.startsWith('scene:')) {
      return '场景嵌套';
    }
    return source;
  }

  static formatTime(iso: string | undefined | null): string {
    if (iso === undefined || iso === null || iso === '') {
      return '';
    }
    const d: Date = new Date(iso);
    if (isNaN(d.getTime())) {
      return iso;
    }
    const y: number = d.getFullYear();
    const month: string = String(d.getMonth() + 1).padStart(2, '0');
    const day: string = String(d.getDate()).padStart(2, '0');
    const h: string = String(d.getHours()).padStart(2, '0');
    const m: string = String(d.getMinutes()).padStart(2, '0');
    const s: string = String(d.getSeconds()).padStart(2, '0');
    return `${y}-${month}-${day} ${h}:${m}:${s}`;
  }

  // 生成条件/动作条目ID（与服务端 genItemId 风格一致，服务端缺失时会自动补）
  static genItemId(prefix: string): string {
    const rand: string = Math.floor(Math.random() * 0xfff).toString(16);
    return `${prefix}_${Date.now().toString(36)}${rand}`;
  }
}
