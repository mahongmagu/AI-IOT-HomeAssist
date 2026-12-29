// 设备组模型

@ObservedV2
export class DeviceGroup {
  @Trace id: string = '';
  @Trace name: string = '';
  @Trace displayName: string = '';
  @Trace location?: string = '';
  @Trace lowPower?: boolean = false;
  @Trace units: DeviceUnit[] = [];
  // 兼容Index.ets中使用的属性
  @Trace groupName: string = '';
  @Trace icon: string = '';
  @Trace hasControlUnit: boolean = false;
  @Trace isOffline: boolean = false;
}

// 设备单元模型

@ObservedV2
export class DeviceUnit {
  @Trace id: string = '';
  @Trace name: string = '';
  @Trace type: 'control' | 'state' | 'text' | 'data' | 'heartbeat' = 'control';
  @Trace status: string | number | boolean | object = '';
  @Trace customIcon?: string = '';
  // ===== 手动/自动模式切换（服务端V12 modeCapable 支持）=====
  // modeCapable: 持久标识，控制单元是否支持手动/自动切换；设备实时状态只写 status，不会覆盖该字段
  @Trace modeCapable: boolean = false;
  // modeManual: 运行模式（true=手动，false=自动），作为界面初始模式
  @Trace modeManual: boolean = false;
  // autoState / manualState: 自动/手动模式各自的状态（默认 OFF）
  @Trace autoState: string = 'OFF';
  @Trace manualState: string = 'OFF';
}

// 定时任务模型
export class ScheduleTask {
  id: string = '';
  groupId: string = '';
  unitId: string = '';
  type: 'once' | 'daily' | 'weekly' | 'interval' = 'once';
  time: string = '';
  cmd: string = '';
  enabled: boolean = true;
  weekdays?: number[] = [];
  interval?: number = 0;
}