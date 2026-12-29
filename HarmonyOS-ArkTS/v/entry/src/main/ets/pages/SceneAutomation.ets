// 场景及自动化页面：场景列表、场景编辑器（条件+动作）、触发历史
import router from '@ohos.router';
import hilog from '@ohos.hilog';
import promptAction from '@ohos.promptAction';
import {
  Scene,
  SceneCondition,
  SceneAction,
  SceneRequest,
  SceneListResponse,
  SceneApiResponse,
  SceneBaseResponse,
  SceneTriggerResponse,
  TriggerLogResponse,
  TriggerLogEntry,
  TriggerLogSnapshot,
  TriggerLogData,
  SceneActionResult,
  SceneUtil
} from '../model/SceneModel';
import { SceneService } from '../services/SceneService';
import { ApiService, DeviceApiResponse } from '../services/ApiService';
import { ServerConfig } from '../model/ServerConfig';
import { DeviceGroup, DeviceUnit } from '../model/DeviceModel';
import { ApiCompatibilityUtil } from '../utils/ApiCompatibilityUtil';

const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'SceneAutomation';

// 设备单元选项（用于条件/动作选择器展示）
interface UnitOption {
  unitId: string;
  unitName: string;
  unitType: string;
  groupDisplayName: string;
  location: string;
}

@Entry
@ComponentV2
struct SceneAutomation {
  @Local scenes: Scene[] = [];
  @Local isLoading: boolean = false;
  @Local loadErrorMsg: string = '';

  // 场景编辑器
  @Local showEditor: boolean = false;
  @Local editingSceneId: string = ''; // 空 = 新建
  @Local editName: string = '';
  @Local editDescription: string = '';
  @Local editEnabled: boolean = true;
  @Local editConditions: SceneCondition[] = [];
  @Local editActions: SceneAction[] = [];
  @Local isSaving: boolean = false;

  // 设备数据（用于选择器）
  @Local deviceGroups: DeviceGroup[] = [];
  @Local isLoadingDevices: boolean = false;

  // 条件选择器
  @Local showConditionPicker: boolean = false;
  @Local conditionFilterType: string = 'all'; // all/control/state/data/text
  @Local selectedConditionUnitIds: string[] = [];

  // 动作选择器
  @Local showActionPicker: boolean = false;
  @Local newActionType: string = ''; // '' = 未选类型
  @Local newActionUnitId: string = '';
  @Local newActionUnitName: string = '';
  @Local newActionValue: string = '';
  @Local newActionTargetSceneId: string = '';

  // 触发历史
  @Local showHistory: boolean = false;
  @Local historyLogs: TriggerLogEntry[] = [];
  @Local historyTotal: number = 0;
  @Local isLoadingHistory: boolean = false;

  // 触发中防重复点击
  @Local triggeringSceneId: string = '';

  private sceneService: SceneService = SceneService.getInstance();

  aboutToAppear(): void {
    this.loadScenes();
  }

  private showToastMessage(message: string): void {
    if (!ApiCompatibilityUtil.isPromptActionSupported()) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'PromptAction not supported on this device');
      return;
    }
    try {
      promptAction.showToast({
        message: message,
        duration: 2000
      });
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to show toast: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
    }
  }

  // ==================== 数据加载 ====================

  private loadScenes(): void {
    if (!ServerConfig.isConfigured()) {
      this.loadErrorMsg = '服务器未配置，请返回主页在"配置"中设置';
      return;
    }
    this.isLoading = true;
    this.loadErrorMsg = '';
    this.sceneService.getAllScenes().then((response: SceneListResponse) => {
      this.isLoading = false;
      if (response.code === 200 && response.data) {
        const keys: string[] = Object.keys(response.data);
        const list: Scene[] = [];
        for (let i = 0; i < keys.length; i++) {
          const key: string = keys[i];
          const scene: Scene | undefined = response.data[key];
          if (scene) {
            if (!scene.id) {
              scene.id = key;
            }
            list.push(scene);
          }
        }
        this.scenes = list;
      } else {
        this.loadErrorMsg = response.msg ?? '获取场景列表失败';
      }
    }).catch((error: Error) => {
      this.isLoading = false;
      this.loadErrorMsg = error.message;
      hilog.error(LOG_DOMAIN, LOG_TAG, 'loadScenes error: %{public}s', [error.message]);
    });
  }

  private loadDeviceGroups(): void {
    if (this.deviceGroups.length > 0) {
      return;
    }
    this.isLoadingDevices = true;
    ApiService.getInstance().getDevices().then((response: DeviceApiResponse) => {
      this.isLoadingDevices = false;
      if (response.success && response.data) {
        this.deviceGroups = response.data;
      } else {
        this.showToastMessage('获取设备列表失败');
      }
    }).catch((error: Error) => {
      this.isLoadingDevices = false;
      this.showToastMessage(`获取设备列表失败: ${error.message}`);
    });
  }

  // ==================== 汇总显示 ====================

  private getConditionSummary(scene: Scene): string {
    const conds: SceneCondition[] = scene.conditions ?? [];
    if (conds.length === 0) {
      return '无条件';
    }
    let result: string = '';
    for (let i = 0; i < conds.length; i++) {
      const c: SceneCondition = conds[i];
      const prefix: string = i === 0 ? '' : (c.logic === 'OR' ? ' 或 ' : ' 且 ');
      result += `${prefix}${c.unitName} ${c.operator} ${c.value}`;
    }
    return result;
  }

  private getActionSummary(scene: Scene): string {
    const acts: SceneAction[] = scene.actions ?? [];
    if (acts.length === 0) {
      return '无动作';
    }
    const parts: string[] = [];
    for (let i = 0; i < acts.length; i++) {
      const a: SceneAction = acts[i];
      if (a.type === 'scene') {
        const sceneName: string = a.unitName !== '' ? a.unitName : a.value;
        parts.push(`调用场景[${sceneName}]`);
      } else {
        parts.push(`${a.unitName} → ${a.value}`);
      }
    }
    return parts.join('；');
  }

  // ==================== 场景操作 ====================

  private triggerScene(scene: Scene): void {
    if (this.triggeringSceneId !== '') {
      return;
    }
    this.triggeringSceneId = scene.id;
    this.sceneService.triggerScene(scene.id).then((response: SceneTriggerResponse) => {
      this.triggeringSceneId = '';
      if (response.code === 200 && response.data) {
        const resultText: string = response.data.ok === true ? '成功' : '失败';
        this.showToastMessage(`场景"${scene.name}"已触发（${resultText}）`);
        this.loadScenes();
      } else {
        this.showToastMessage(`场景触发失败: ${response.msg ?? '未知错误'}`);
      }
    }).catch((error: Error) => {
      this.triggeringSceneId = '';
      this.showToastMessage(`场景触发失败: ${error.message}`);
    });
  }

  private toggleSceneEnabled(scene: Scene): void {
    const request: SceneRequest = {
      name: scene.name,
      description: scene.description ?? '',
      enabled: !(scene.enabled !== false),
      conditions: scene.conditions ?? [],
      actions: scene.actions ?? []
    };
    this.sceneService.updateScene(scene.id, request).then((response: SceneApiResponse) => {
      if (response.code === 200) {
        const stateText: string = request.enabled ? '已启用' : '已禁用';
        this.showToastMessage(`场景"${scene.name}"${stateText}`);
      } else {
        this.showToastMessage(`操作失败: ${response.msg ?? '未知错误'}`);
      }
      this.loadScenes();
    }).catch((error: Error) => {
      this.showToastMessage(`操作失败: ${error.message}`);
      this.loadScenes();
    });
  }

  private deleteScene(scene: Scene): void {
    promptAction.showDialog({
      title: '删除场景',
      message: `确定删除场景"${scene.name}"吗？删除后不可恢复。`,
      buttons: [
        { text: '取消', color: '#666666' },
        { text: '删除', color: '#dc3545' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        this.doDeleteScene(scene);
      }
    }).catch(() => {
    });
  }

  private doDeleteScene(scene: Scene): void {
    this.sceneService.deleteScene(scene.id).then((response: SceneBaseResponse) => {
      if (response.code === 200) {
        this.showToastMessage('场景已删除');
        this.loadScenes();
      } else {
        this.showToastMessage(`删除失败: ${response.msg ?? '未知错误'}`);
      }
    }).catch((error: Error) => {
      this.showToastMessage(`删除失败: ${error.message}`);
    });
  }

  // ==================== 场景编辑器 ====================

  private openCreateEditor(): void {
    this.editingSceneId = '';
    this.editName = '';
    this.editDescription = '';
    this.editEnabled = true;
    this.editConditions = [];
    this.editActions = [];
    this.showEditor = true;
    this.loadDeviceGroups();
  }

  private openEditEditor(scene: Scene): void {
    this.editingSceneId = scene.id;
    this.editName = scene.name;
    this.editDescription = scene.description ?? '';
    this.editEnabled = scene.enabled !== false;

    const conditions: SceneCondition[] = [];
    const srcConditions: SceneCondition[] = scene.conditions ?? [];
    for (let i = 0; i < srcConditions.length; i++) {
      const c: SceneCondition = srcConditions[i];
      const nc: SceneCondition = {
        id: c.id,
        unitId: c.unitId,
        unitName: c.unitName,
        unitType: c.unitType,
        operator: c.operator,
        value: c.value,
        logic: c.logic
      };
      conditions.push(nc);
    }
    this.editConditions = conditions;

    const actions: SceneAction[] = [];
    const srcActions: SceneAction[] = scene.actions ?? [];
    for (let i = 0; i < srcActions.length; i++) {
      const a: SceneAction = srcActions[i];
      const na: SceneAction = {
        id: a.id,
        type: a.type,
        unitId: a.unitId,
        unitName: a.unitName,
        value: a.value
      };
      actions.push(na);
    }
    this.editActions = actions;

    this.showEditor = true;
    this.loadDeviceGroups();
  }

  private closeEditor(): void {
    this.showEditor = false;
  }

  private saveScene(): void {
    const name: string = this.editName.trim();
    if (name === '') {
      this.showToastMessage('场景名称不能为空');
      return;
    }
    if (this.editConditions.length === 0) {
      this.showToastMessage('至少需要一个条件');
      return;
    }
    if (this.editActions.length === 0) {
      this.showToastMessage('至少需要一个执行动作');
      return;
    }
    const request: SceneRequest = {
      name: name,
      description: this.editDescription.trim(),
      enabled: this.editEnabled,
      conditions: this.editConditions,
      actions: this.editActions
    };
    this.isSaving = true;
    if (this.editingSceneId === '') {
      this.sceneService.createScene(request).then((response: SceneApiResponse) => {
        this.isSaving = false;
        if (response.code === 200) {
          this.showToastMessage('场景创建成功');
          this.showEditor = false;
          this.loadScenes();
        } else {
          this.showToastMessage(`场景创建失败: ${response.msg ?? '未知错误'}`);
        }
      }).catch((error: Error) => {
        this.isSaving = false;
        this.showToastMessage(`场景创建失败: ${error.message}`);
      });
    } else {
      this.sceneService.updateScene(this.editingSceneId, request).then((response: SceneApiResponse) => {
        this.isSaving = false;
        if (response.code === 200) {
          this.showToastMessage('场景更新成功');
          this.showEditor = false;
          this.loadScenes();
        } else {
          this.showToastMessage(`场景更新失败: ${response.msg ?? '未知错误'}`);
        }
      }).catch((error: Error) => {
        this.isSaving = false;
        this.showToastMessage(`场景更新失败: ${error.message}`);
      });
    }
  }

  // ==================== 条件编辑 ====================

  private openConditionPicker(): void {
    this.selectedConditionUnitIds = [];
    this.conditionFilterType = 'all';
    this.showConditionPicker = true;
    this.loadDeviceGroups();
  }

  private getUnitOptions(): UnitOption[] {
    const options: UnitOption[] = [];
    for (let g = 0; g < this.deviceGroups.length; g++) {
      const group: DeviceGroup = this.deviceGroups[g];
      const units: DeviceUnit[] = group.units;
      for (let i = 0; i < units.length; i++) {
        const unit: DeviceUnit = units[i];
        // 心跳单元为服务端内部离线信号源，不参与场景条件/动作
        if (unit.type === 'heartbeat') {
          continue;
        }
        const opt: UnitOption = {
          unitId: unit.id,
          unitName: unit.name,
          unitType: unit.type,
          groupDisplayName: group.displayName || group.groupName,
          location: group.location ?? ''
        };
        options.push(opt);
      }
    }
    return options;
  }

  private getFilteredUnitOptions(): UnitOption[] {
    const all: UnitOption[] = this.getUnitOptions();
    if (this.conditionFilterType === 'all') {
      return all;
    }
    return all.filter((o: UnitOption): boolean => o.unitType === this.conditionFilterType);
  }

  private toggleConditionUnitSelection(unitId: string): void {
    const idx: number = this.selectedConditionUnitIds.indexOf(unitId);
    if (idx >= 0) {
      this.selectedConditionUnitIds.splice(idx, 1);
    } else {
      this.selectedConditionUnitIds.push(unitId);
    }
    this.selectedConditionUnitIds = [...this.selectedConditionUnitIds];
  }

  private confirmAddConditions(): void {
    if (this.selectedConditionUnitIds.length === 0) {
      this.showToastMessage('请先勾选设备单元');
      return;
    }
    const options: UnitOption[] = this.getUnitOptions();
    const newConditions: SceneCondition[] = [...this.editConditions];
    for (let i = 0; i < this.selectedConditionUnitIds.length; i++) {
      const unitId: string = this.selectedConditionUnitIds[i];
      const opt: UnitOption | undefined = options.find((o: UnitOption): boolean => o.unitId === unitId);
      if (opt) {
        const cond: SceneCondition = {
          id: SceneUtil.genItemId('c'),
          unitId: opt.unitId,
          unitName: opt.unitName,
          unitType: opt.unitType,
          operator: '==',
          value: '',
          logic: 'AND'
        };
        newConditions.push(cond);
      }
    }
    this.editConditions = newConditions;
    this.showConditionPicker = false;
  }

  private removeCondition(index: number): void {
    const list: SceneCondition[] = [...this.editConditions];
    list.splice(index, 1);
    this.editConditions = list;
  }

  private cycleConditionOperator(index: number): void {
    const list: SceneCondition[] = [...this.editConditions];
    list[index].operator = SceneUtil.nextOperator(list[index].operator);
    this.editConditions = list;
  }

  private updateConditionValue(index: number, value: string): void {
    this.editConditions[index].value = value;
  }

  private toggleConditionLogic(index: number): void {
    if (index === 0) {
      return; // 首条条件的 logic 被服务端忽略
    }
    const list: SceneCondition[] = [...this.editConditions];
    list[index].logic = list[index].logic === 'OR' ? 'AND' : 'OR';
    this.editConditions = list;
  }

  // ==================== 动作编辑 ====================

  private openActionPicker(): void {
    this.newActionType = '';
    this.newActionUnitId = '';
    this.newActionUnitName = '';
    this.newActionValue = '';
    this.newActionTargetSceneId = '';
    this.showActionPicker = true;
    this.loadDeviceGroups();
  }

  private setNewActionType(type: string): void {
    this.newActionType = type;
    this.newActionUnitId = '';
    this.newActionUnitName = '';
    this.newActionValue = '';
    this.newActionTargetSceneId = '';
  }

  private getActionUnitOptions(): UnitOption[] {
    const all: UnitOption[] = this.getUnitOptions();
    return all.filter((o: UnitOption): boolean => o.unitType === this.newActionType);
  }

  private getSceneOptions(): Scene[] {
    return this.scenes.filter((s: Scene): boolean => s.id !== this.editingSceneId);
  }

  private selectActionUnit(opt: UnitOption): void {
    this.newActionUnitId = opt.unitId;
    this.newActionUnitName = opt.unitName;
    if (this.newActionType === 'control' && this.newActionValue === '') {
      this.newActionValue = 'ON';
    }
  }

  private selectActionScene(scene: Scene): void {
    this.newActionTargetSceneId = scene.id;
    this.newActionUnitName = scene.name;
  }

  private confirmAddAction(): void {
    if (this.newActionType === 'scene') {
      if (this.newActionTargetSceneId === '') {
        this.showToastMessage('请选择要调用的场景');
        return;
      }
      const action: SceneAction = {
        id: SceneUtil.genItemId('a'),
        type: 'scene',
        unitId: '',
        unitName: this.newActionUnitName,
        value: this.newActionTargetSceneId
      };
      this.editActions = [...this.editActions, action];
    } else {
      if (this.newActionUnitId === '') {
        this.showToastMessage('请选择设备单元');
        return;
      }
      if (this.newActionValue.trim() === '') {
        this.showToastMessage('请设置动作值');
        return;
      }
      const action: SceneAction = {
        id: SceneUtil.genItemId('a'),
        type: this.newActionType,
        unitId: this.newActionUnitId,
        unitName: this.newActionUnitName,
        value: this.newActionValue
      };
      this.editActions = [...this.editActions, action];
    }
    this.showActionPicker = false;
  }

  private removeAction(index: number): void {
    const list: SceneAction[] = [...this.editActions];
    list.splice(index, 1);
    this.editActions = list;
  }

  private setControlActionValue(index: number, value: string): void {
    const list: SceneAction[] = [...this.editActions];
    list[index].value = value;
    this.editActions = list;
  }

  private updateActionValue(index: number, value: string): void {
    this.editActions[index].value = value;
  }

  // ==================== 触发历史 ====================

  private openHistory(): void {
    this.showHistory = true;
    this.loadHistory();
  }

  private loadHistory(): void {
    this.isLoadingHistory = true;
    this.sceneService.getTriggerLog(50).then((response: TriggerLogResponse) => {
      this.isLoadingHistory = false;
      if (response.code === 200 && response.data) {
        const data: TriggerLogData = response.data;
        const logs: TriggerLogEntry[] = [...(data.logs ?? [])];
        logs.sort((a: TriggerLogEntry, b: TriggerLogEntry): number => {
          return (b.triggeredAt ?? '').localeCompare(a.triggeredAt ?? '');
        });
        this.historyLogs = logs;
        this.historyTotal = data.total ?? logs.length;
      } else {
        this.showToastMessage(`获取触发日志失败: ${response.msg ?? '未知错误'}`);
      }
    }).catch((error: Error) => {
      this.isLoadingHistory = false;
      this.showToastMessage(`获取触发日志失败: ${error.message}`);
    });
  }

  private clearHistory(): void {
    promptAction.showDialog({
      title: '清空触发日志',
      message: '确定清空所有触发历史记录吗？',
      buttons: [
        { text: '取消', color: '#666666' },
        { text: '清空', color: '#dc3545' }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        this.doClearHistory();
      }
    }).catch(() => {
    });
  }

  private doClearHistory(): void {
    this.sceneService.clearTriggerLog().then((response: SceneBaseResponse) => {
      if (response.code === 200) {
        this.showToastMessage('触发日志已清空');
        this.loadHistory();
      } else {
        this.showToastMessage(`清空失败: ${response.msg ?? '未知错误'}`);
      }
    }).catch((error: Error) => {
      this.showToastMessage(`清空失败: ${error.message}`);
    });
  }

  private getSnapshotText(snapshot: TriggerLogSnapshot): string {
    const current: string = String(snapshot.currentValue ?? '?');
    const op: string = snapshot.operator ?? '==';
    const condValue: string = String(snapshot.conditionValue ?? '?');
    const mark: string = snapshot.satisfied === true ? '✓' : '✗';
    return `${snapshot.unitName ?? ''}: ${current} ${op} ${condValue} ${mark}`;
  }

  // ==================== UI 构建 ====================

  build() {
    Stack() {
      // 主内容
      Column() {
        // 标题栏
        Row() {
          Button() {
            Text('←')
              .fontSize(20)
              .fontColor('#333')
          }
          .width(40)
          .height(40)
          .backgroundColor(Color.Transparent)
          .borderRadius(20)
          .onClick(() => {
            router.back();
          })

          Text('场景及自动化')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333')
            .layoutWeight(1)
            .textAlign(TextAlign.Center)

          Text('')
            .width(40)
            .height(40)
        }
        .width('100%')
        .height(60)
        .padding({ left: 16, right: 16 })
        .backgroundColor('#f8f9fa')
        .border({
          width: { bottom: 1 },
          color: '#e0e0e0'
        })
        .justifyContent(FlexAlign.SpaceBetween)
        .alignItems(VerticalAlign.Center)

        // 操作按钮行
        Row() {
          Button() {
            Text('＋ 创建场景')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#ffffff')
          }
          .backgroundColor('#0099ff')
          .borderRadius(20)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .onClick(() => {
            this.openCreateEditor();
          })

          Button() {
            Text('📋 触发历史')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#333')
          }
          .backgroundColor('#e9ecef')
          .borderRadius(20)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .margin({ left: 10 })
          .onClick(() => {
            this.openHistory();
          })

          Button() {
            Text('⟳')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor('#333')
          }
          .backgroundColor('#e9ecef')
          .borderRadius(20)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .margin({ left: 10 })
          .onClick(() => {
            this.loadScenes();
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })

        // 场景列表
        if (this.isLoading) {
          Column() {
            LoadingProgress()
              .width(40)
              .height(40)
              .color('#0099ff')
            Text('加载中...')
              .fontSize(14)
              .fontColor('#999')
              .margin({ top: 10 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.loadErrorMsg !== '') {
          Column() {
            Text(this.loadErrorMsg)
              .fontSize(14)
              .fontColor('#dc3545')
              .textAlign(TextAlign.Center)
              .padding({ left: 30, right: 30 })
            Button('重新加载')
              .fontSize(14)
              .backgroundColor('#0099ff')
              .fontColor('#ffffff')
              .borderRadius(20)
              .padding({ left: 20, right: 20, top: 8, bottom: 8 })
              .margin({ top: 16 })
              .onClick(() => {
                this.loadScenes();
              })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.scenes.length === 0) {
          Column() {
            Text('暂无场景')
              .fontSize(16)
              .fontColor('#999')
            Text('点击"创建场景"添加自动化规则')
              .fontSize(12)
              .fontColor('#bbb')
              .margin({ top: 8 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column() {
              ForEach(this.scenes, (scene: Scene) => {
                this.SceneCard(scene)
              }, (scene: Scene) => scene.id)
            }
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 20 })
          }
          .width('100%')
          .layoutWeight(1)
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#f5f5f5')

      // 弹窗层
      if (this.showEditor) {
        this.SceneEditorOverlay()
      }
      if (this.showConditionPicker) {
        this.ConditionPickerOverlay()
      }
      if (this.showActionPicker) {
        this.ActionPickerOverlay()
      }
      if (this.showHistory) {
        this.HistoryOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }

  // 场景卡片
  @Builder SceneCard(scene: Scene) {
    Column() {
      // 名称 + 启用开关
      Row() {
        Text(scene.name)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor('#333')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Toggle({ type: ToggleType.Switch, isOn: scene.enabled !== false })
          .onChange(() => {
            this.toggleSceneEnabled(scene);
          })
      }
      .width('100%')

      if (scene.description && scene.description !== '') {
        Text(scene.description)
          .fontSize(12)
          .fontColor('#666')
          .margin({ top: 4 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      // 条件摘要
      Row() {
        Text('条件')
          .fontSize(11)
          .fontColor('#ffffff')
          .backgroundColor('#17a2b8')
          .borderRadius(4)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })

        Text(this.getConditionSummary(scene))
          .fontSize(12)
          .fontColor('#555')
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 6 })
      }
      .width('100%')
      .margin({ top: 10 })

      // 动作摘要
      Row() {
        Text('动作')
          .fontSize(11)
          .fontColor('#ffffff')
          .backgroundColor('#fd7e14')
          .borderRadius(4)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })

        Text(this.getActionSummary(scene))
          .fontSize(12)
          .fontColor('#555')
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 6 })
      }
      .width('100%')
      .margin({ top: 6 })

      // 上次触发时间
      if (scene.lastTriggered) {
        Text(`上次触发: ${SceneUtil.formatTime(scene.lastTriggered)}`)
          .fontSize(11)
          .fontColor('#999')
          .margin({ top: 6 })
      }

      // 操作按钮
      Row() {
        Button() {
          Text(this.triggeringSceneId === scene.id ? '执行中...' : '⚡ 立即执行')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor('#ffffff')
        }
        .backgroundColor('#28a745')
        .borderRadius(14)
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .onClick(() => {
          this.triggerScene(scene);
        })

        Button() {
          Text('编辑')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor('#ffffff')
        }
        .backgroundColor('#0099ff')
        .borderRadius(14)
        .padding({ left: 16, right: 16, top: 6, bottom: 6 })
        .margin({ left: 8 })
        .onClick(() => {
          this.openEditEditor(scene);
        })

        Button() {
          Text('删除')
            .fontSize(12)
            .fontWeight(FontWeight.Bold)
            .fontColor('#ffffff')
        }
        .backgroundColor('#dc3545')
        .borderRadius(14)
        .padding({ left: 16, right: 16, top: 6, bottom: 6 })
        .margin({ left: 8 })
        .onClick(() => {
          this.deleteScene(scene);
        })
      }
      .width('100%')
      .margin({ top: 12 })
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .padding(14)
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .margin({ top: 12 })
    .shadow({
      radius: 4,
      color: '#00000015',
      offsetX: 0,
      offsetY: 2
    })
  }

  // ==================== 场景编辑器弹窗 ====================

  @Builder SceneEditorOverlay() {
    Stack() {
      // 遮罩
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#80000000')
        .onClick(() => {
          this.closeEditor();
        })

      // 内容
      Column() {
        // 标题栏
        Row() {
          Text(this.editingSceneId === '' ? '创建场景' : '编辑场景')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333')
            .layoutWeight(1)

          Text('✕')
            .fontSize(18)
            .fontColor('#999')
            .padding(6)
            .onClick(() => {
              this.closeEditor();
            })
        }
        .width('100%')
        .margin({ bottom: 12 })

        Scroll() {
          Column() {
            // 场景名称
            Text('场景名称（必填）')
              .fontSize(13)
              .fontColor('#666')
              .width('100%')
            TextInput({ placeholder: '如：高温开风扇', text: this.editName })
              .width('100%')
              .height(42)
              .fontSize(14)
              .backgroundColor('#f5f5f5')
              .borderRadius(8)
              .margin({ top: 6 })
              .onChange((value: string) => {
                this.editName = value;
              })

            // 场景描述
            Text('场景描述（可选）')
              .fontSize(13)
              .fontColor('#666')
              .width('100%')
              .margin({ top: 12 })
            TextInput({ placeholder: '如：当温度超过28度时自动打开风扇', text: this.editDescription })
              .width('100%')
              .height(42)
              .fontSize(14)
              .backgroundColor('#f5f5f5')
              .borderRadius(8)
              .margin({ top: 6 })
              .onChange((value: string) => {
                this.editDescription = value;
              })

            // 启用开关
            Row() {
              Text('启用场景')
                .fontSize(13)
                .fontColor('#666')
                .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.editEnabled })
                .onChange((isOn: boolean) => {
                  this.editEnabled = isOn;
                })
            }
            .width('100%')
            .margin({ top: 12 })

            Divider()
              .color('#e9ecef')
              .margin({ top: 14, bottom: 10 })

            // 条件区
            Row() {
              Text('条件（当…时）')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#333')
                .layoutWeight(1)
              Text('＋ 添加条件')
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor('#0099ff')
                .padding(4)
                .onClick(() => {
                  this.openConditionPicker();
                })
            }
            .width('100%')

            if (this.editConditions.length === 0) {
              Text('尚未添加条件，点击"添加条件"选择设备单元')
                .fontSize(12)
                .fontColor('#bbb')
                .width('100%')
                .margin({ top: 8 })
            } else {
              ForEach(this.editConditions, (cond: SceneCondition, index: number) => {
                Column() {
                  Row() {
                    // 逻辑徽章：首条显示"条件"，其余点击切换 AND/OR
                    Text(index === 0 ? '条件' : cond.logic)
                      .fontSize(11)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#ffffff')
                      .backgroundColor(index === 0 ? '#6c757d' : (cond.logic === 'OR' ? '#fd7e14' : '#0099ff'))
                      .borderRadius(4)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .onClick(() => {
                        this.toggleConditionLogic(index);
                      })

                    Text(cond.unitName)
                      .fontSize(13)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#333')
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ left: 8 })

                    Text(`(${cond.unitType})`)
                      .fontSize(11)
                      .fontColor('#999')

                    Text('✕')
                      .fontSize(15)
                      .fontColor('#dc3545')
                      .padding({ left: 10 })
                      .onClick(() => {
                        this.removeCondition(index);
                      })
                  }
                  .width('100%')

                  Row() {
                    // 操作符徽章：点击循环切换
                    Text(`${cond.operator} ${SceneUtil.getOperatorLabel(cond.operator)}`)
                      .fontSize(12)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#17a2b8')
                      .backgroundColor('#e7f6f9')
                      .borderRadius(4)
                      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                      .onClick(() => {
                        this.cycleConditionOperator(index);
                      })

                    TextInput({ placeholder: '条件值（如 28 / ON）', text: cond.value })
                      .layoutWeight(1)
                      .height(38)
                      .fontSize(13)
                      .backgroundColor('#f5f5f5')
                      .borderRadius(8)
                      .margin({ left: 8 })
                      .onChange((value: string) => {
                        this.updateConditionValue(index, value);
                      })
                  }
                  .width('100%')
                  .margin({ top: 6 })
                }
                .width('100%')
                .padding(10)
                .backgroundColor('#fafbfc')
                .borderRadius(8)
                .margin({ top: 8 })
              }, (cond: SceneCondition) => cond.id)
            }

            Divider()
              .color('#e9ecef')
              .margin({ top: 14, bottom: 10 })

            // 动作区
            Row() {
              Text('执行动作（则…）')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor('#333')
                .layoutWeight(1)
              Text('＋ 添加任务')
                .fontSize(13)
                .fontWeight(FontWeight.Bold)
                .fontColor('#0099ff')
                .padding(4)
                .onClick(() => {
                  this.openActionPicker();
                })
            }
            .width('100%')

            if (this.editActions.length === 0) {
              Text('尚未添加动作，点击"添加任务"设置执行操作')
                .fontSize(12)
                .fontColor('#bbb')
                .width('100%')
                .margin({ top: 8 })
            } else {
              ForEach(this.editActions, (action: SceneAction, index: number) => {
                Column() {
                  Row() {
                    Text(SceneUtil.getActionTypeLabel(action.type))
                      .fontSize(11)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#ffffff')
                      .backgroundColor(action.type === 'scene' ? '#6f42c1' : '#fd7e14')
                      .borderRadius(4)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })

                    Text(action.type === 'scene' ? `调用场景: ${action.unitName}` : action.unitName)
                      .fontSize(13)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#333')
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ left: 8 })

                    Text('✕')
                      .fontSize(15)
                      .fontColor('#dc3545')
                      .padding({ left: 10 })
                      .onClick(() => {
                        this.removeAction(index);
                      })
                  }
                  .width('100%')

                  if (action.type === 'control') {
                    // 控制动作：ON/OFF 选择
                    Row() {
                      Text('ON')
                        .fontSize(12)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(action.value === 'ON' ? '#ffffff' : '#28a745')
                        .backgroundColor(action.value === 'ON' ? '#28a745' : '#e9f7ee')
                        .borderRadius(4)
                        .padding({ left: 14, right: 14, top: 4, bottom: 4 })
                        .onClick(() => {
                          this.setControlActionValue(index, 'ON');
                        })

                      Text('OFF')
                        .fontSize(12)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(action.value === 'OFF' ? '#ffffff' : '#dc3545')
                        .backgroundColor(action.value === 'OFF' ? '#dc3545' : '#fdeaec')
                        .borderRadius(4)
                        .padding({ left: 14, right: 14, top: 4, bottom: 4 })
                        .margin({ left: 8 })
                        .onClick(() => {
                          this.setControlActionValue(index, 'OFF');
                        })
                    }
                    .width('100%')
                    .margin({ top: 6 })
                  } else if (action.type === 'data' || action.type === 'text') {
                    // 数值/文本动作：值编辑
                    TextInput({
                      placeholder: action.type === 'data' ? '数值（如 28）' : '文本内容',
                      text: action.value
                    })
                      .width('100%')
                      .height(38)
                      .fontSize(13)
                      .backgroundColor('#f5f5f5')
                      .borderRadius(8)
                      .margin({ top: 6 })
                      .onChange((value: string) => {
                        this.updateActionValue(index, value);
                      })
                  } else {
                    // 场景调用：只读展示
                    Text('触发时将执行该子场景（最大嵌套5层，循环引用自动拦截）')
                      .fontSize(11)
                      .fontColor('#999')
                      .margin({ top: 6 })
                  }
                }
                .width('100%')
                .padding(10)
                .backgroundColor('#fafbfc')
                .borderRadius(8)
                .margin({ top: 8 })
              }, (action: SceneAction) => action.id)
            }
          }
          .width('100%')
          .padding({ bottom: 10 })
        }
        .layoutWeight(1)
        .width('100%')
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring)

        // 保存/取消按钮
        Row() {
          Button() {
            Text(this.isSaving ? '保存中...' : '保存')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#ffffff')
          }
          .layoutWeight(1)
          .height(42)
          .backgroundColor('#0099ff')
          .borderRadius(21)
          .enabled(!this.isSaving)
          .onClick(() => {
            this.saveScene();
          })

          Button() {
            Text('取消')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#666')
          }
          .layoutWeight(1)
          .height(42)
          .backgroundColor('#e9ecef')
          .borderRadius(21)
          .margin({ left: 10 })
          .onClick(() => {
            this.closeEditor();
          })
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('92%')
      .height('86%')
      .padding(16)
      .backgroundColor('#ffffff')
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  // ==================== 条件选择器弹窗 ====================

  @Builder ConditionPickerOverlay() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#80000000')
        .onClick(() => {
          this.showConditionPicker = false;
        })

      Column() {
        Row() {
          Text('添加条件（可多选设备单元）')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333')
            .layoutWeight(1)

          Text('✕')
            .fontSize(18)
            .fontColor('#999')
            .padding(6)
            .onClick(() => {
              this.showConditionPicker = false;
            })
        }
        .width('100%')
        .margin({ bottom: 10 })

        // 类型过滤
        Row() {
          this.ConditionFilterChip('all', '全部')
          this.ConditionFilterChip('control', '控制')
          this.ConditionFilterChip('state', '状态')
          this.ConditionFilterChip('data', '数值')
          this.ConditionFilterChip('text', '文本')
        }
        .width('100%')

        if (this.isLoadingDevices) {
          Column() {
            LoadingProgress()
              .width(30)
              .height(30)
              .color('#0099ff')
            Text('加载设备中...')
              .fontSize(12)
              .fontColor('#999')
              .margin({ top: 6 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.getFilteredUnitOptions().length === 0) {
          Column() {
            Text('暂无符合条件的设备单元')
              .fontSize(13)
              .fontColor('#999')
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.getFilteredUnitOptions(), (opt: UnitOption) => {
              ListItem() {
                Row() {
                  Column() {
                    Text(opt.unitName)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#333')
                    Text(`${opt.location !== '' ? `${opt.location} · ` : ''}${opt.groupDisplayName} · ${opt.unitType}`)
                      .fontSize(11)
                      .fontColor('#999')
                      .margin({ top: 2 })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  Text(this.selectedConditionUnitIds.indexOf(opt.unitId) >= 0 ? '✅' : '⬜')
                    .fontSize(20)
                }
                .width('100%')
                .padding({ top: 10, bottom: 10 })
                .onClick(() => {
                  this.toggleConditionUnitSelection(opt.unitId);
                })
              }
            }, (opt: UnitOption) => opt.unitId)
          }
          .layoutWeight(1)
          .width('100%')
          .divider({ strokeWidth: 1, color: '#f0f0f0' })
          .edgeEffect(EdgeEffect.Spring)
        }

        // 底部按钮
        Row() {
          Button() {
            Text(`添加选中（${this.selectedConditionUnitIds.length}）`)
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#ffffff')
          }
          .layoutWeight(1)
          .height(42)
          .backgroundColor('#0099ff')
          .borderRadius(21)
          .enabled(this.selectedConditionUnitIds.length > 0)
          .onClick(() => {
            this.confirmAddConditions();
          })

          Button() {
            Text('取消')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#666')
          }
          .width(90)
          .height(42)
          .backgroundColor('#e9ecef')
          .borderRadius(21)
          .margin({ left: 10 })
          .onClick(() => {
            this.showConditionPicker = false;
          })
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('92%')
      .height('80%')
      .padding(16)
      .backgroundColor('#ffffff')
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  @Builder ConditionFilterChip(type: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.conditionFilterType === type ? '#ffffff' : '#666')
      .backgroundColor(this.conditionFilterType === type ? '#0099ff' : '#f0f0f0')
      .borderRadius(12)
      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
      .margin({ right: 6 })
      .onClick(() => {
        this.conditionFilterType = type;
      })
  }

  // ==================== 动作选择器弹窗 ====================

  @Builder ActionPickerOverlay() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#80000000')
        .onClick(() => {
          this.showActionPicker = false;
        })

      Column() {
        Row() {
          Text('添加执行动作')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333')
            .layoutWeight(1)

          Text('✕')
            .fontSize(18)
            .fontColor('#999')
            .padding(6)
            .onClick(() => {
              this.showActionPicker = false;
            })
        }
        .width('100%')
        .margin({ bottom: 10 })

        // 第一步：选择动作类型
        Text('选择动作类型')
          .fontSize(13)
          .fontColor('#666')
          .width('100%')
        Row() {
          this.ActionTypeChip('control', '控制')
          this.ActionTypeChip('data', '数值设置')
          this.ActionTypeChip('text', '文本设置')
          this.ActionTypeChip('scene', '场景调用')
        }
        .width('100%')
        .margin({ top: 6 })

        // 第二步：选择设备单元或目标场景
        if (this.newActionType !== '') {
          Divider()
            .color('#e9ecef')
            .margin({ top: 12, bottom: 10 })

          if (this.newActionType === 'scene') {
            Text('选择要调用的场景')
              .fontSize(13)
              .fontColor('#666')
              .width('100%')
            if (this.getSceneOptions().length === 0) {
              Text('暂无可调用的场景（不能调用自身）')
                .fontSize(12)
                .fontColor('#bbb')
                .margin({ top: 10 })
            } else {
              List() {
                ForEach(this.getSceneOptions(), (optScene: Scene) => {
                  ListItem() {
                    Row() {
                      Column() {
                        Text(optScene.name)
                          .fontSize(14)
                          .fontWeight(FontWeight.Medium)
                          .fontColor('#333')
                        if (optScene.description && optScene.description !== '') {
                          Text(optScene.description)
                            .fontSize(11)
                            .fontColor('#999')
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .margin({ top: 2 })
                        }
                      }
                      .alignItems(HorizontalAlign.Start)
                      .layoutWeight(1)

                      Text(this.newActionTargetSceneId === optScene.id ? '✅' : '⬜')
                        .fontSize(20)
                    }
                    .width('100%')
                    .padding({ top: 10, bottom: 10 })
                    .onClick(() => {
                      this.selectActionScene(optScene);
                    })
                  }
                }, (optScene: Scene) => optScene.id)
              }
              .layoutWeight(1)
              .width('100%')
              .divider({ strokeWidth: 1, color: '#f0f0f0' })
              .edgeEffect(EdgeEffect.Spring)
            }
          } else {
            Text(`选择设备单元（${SceneUtil.getActionTypeLabel(this.newActionType)}类型）`)
              .fontSize(13)
              .fontColor('#666')
              .width('100%')
            if (this.isLoadingDevices) {
              Column() {
                LoadingProgress()
                  .width(30)
                  .height(30)
                  .color('#0099ff')
                Text('加载设备中...')
                  .fontSize(12)
                  .fontColor('#999')
                  .margin({ top: 6 })
              }
              .width('100%')
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else if (this.getActionUnitOptions().length === 0) {
              Text('暂无该类型的设备单元')
                .fontSize(12)
                .fontColor('#bbb')
                .margin({ top: 10 })
            } else {
              List() {
                ForEach(this.getActionUnitOptions(), (opt: UnitOption) => {
                  ListItem() {
                    Row() {
                      Column() {
                        Text(opt.unitName)
                          .fontSize(14)
                          .fontWeight(FontWeight.Medium)
                          .fontColor('#333')
                        Text(`${opt.location !== '' ? `${opt.location} · ` : ''}${opt.groupDisplayName}`)
                          .fontSize(11)
                          .fontColor('#999')
                          .margin({ top: 2 })
                      }
                      .alignItems(HorizontalAlign.Start)
                      .layoutWeight(1)

                      Text(this.newActionUnitId === opt.unitId ? '✅' : '⬜')
                        .fontSize(20)
                    }
                    .width('100%')
                    .padding({ top: 10, bottom: 10 })
                    .onClick(() => {
                      this.selectActionUnit(opt);
                    })
                  }
                }, (opt: UnitOption) => opt.unitId)
              }
              .layoutWeight(1)
              .width('100%')
              .divider({ strokeWidth: 1, color: '#f0f0f0' })
              .edgeEffect(EdgeEffect.Spring)
            }
          }
        }

        // 第三步：设置动作值
        if (this.newActionType === 'control' && this.newActionUnitId !== '') {
          Divider()
            .color('#e9ecef')
            .margin({ top: 12, bottom: 10 })
          Text('控制指令')
            .fontSize(13)
            .fontColor('#666')
            .width('100%')
          Row() {
            Text('ON（开启）')
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.newActionValue === 'ON' ? '#ffffff' : '#28a745')
              .backgroundColor(this.newActionValue === 'ON' ? '#28a745' : '#e9f7ee')
              .borderRadius(16)
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .onClick(() => {
                this.newActionValue = 'ON';
              })

            Text('OFF（关闭）')
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.newActionValue === 'OFF' ? '#ffffff' : '#dc3545')
              .backgroundColor(this.newActionValue === 'OFF' ? '#dc3545' : '#fdeaec')
              .borderRadius(16)
              .padding({ left: 16, right: 16, top: 6, bottom: 6 })
              .margin({ left: 10 })
              .onClick(() => {
                this.newActionValue = 'OFF';
              })
          }
          .width('100%')
          .margin({ top: 6 })
        } else if ((this.newActionType === 'data' || this.newActionType === 'text') && this.newActionUnitId !== '') {
          Divider()
            .color('#e9ecef')
            .margin({ top: 12, bottom: 10 })
          Text(this.newActionType === 'data' ? '设置数值' : '设置文本')
            .fontSize(13)
            .fontColor('#666')
            .width('100%')
          TextInput({
            placeholder: this.newActionType === 'data' ? '数值（如 28）' : '文本内容',
            text: this.newActionValue
          })
            .width('100%')
            .height(40)
            .fontSize(14)
            .backgroundColor('#f5f5f5')
            .borderRadius(8)
            .margin({ top: 6 })
            .onChange((value: string) => {
              this.newActionValue = value;
            })
        }

        // 底部按钮
        Row() {
          Button() {
            Text('确认添加')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#ffffff')
          }
          .layoutWeight(1)
          .height(42)
          .backgroundColor('#0099ff')
          .borderRadius(21)
          .enabled(this.newActionType !== '' &&
            (this.newActionType === 'scene' ? this.newActionTargetSceneId !== '' : this.newActionUnitId !== ''))
          .onClick(() => {
            this.confirmAddAction();
          })

          Button() {
            Text('取消')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor('#666')
          }
          .width(90)
          .height(42)
          .backgroundColor('#e9ecef')
          .borderRadius(21)
          .margin({ left: 10 })
          .onClick(() => {
            this.showActionPicker = false;
          })
        }
        .width('100%')
        .margin({ top: 12 })
      }
      .width('92%')
      .height('80%')
      .padding(16)
      .backgroundColor('#ffffff')
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }

  @Builder ActionTypeChip(type: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(FontWeight.Bold)
      .fontColor(this.newActionType === type ? '#ffffff' : '#666')
      .backgroundColor(this.newActionType === type ? '#fd7e14' : '#f0f0f0')
      .borderRadius(12)
      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
      .margin({ right: 6 })
      .onClick(() => {
        this.setNewActionType(type);
      })
  }

  // ==================== 触发历史弹窗 ====================

  @Builder HistoryOverlay() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#80000000')
        .onClick(() => {
          this.showHistory = false;
        })

      Column() {
        Row() {
          Text('📋 触发历史')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333')
            .layoutWeight(1)

          Text('清空')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor('#dc3545')
            .padding(4)
            .onClick(() => {
              this.clearHistory();
            })

          Text('✕')
            .fontSize(18)
            .fontColor('#999')
            .padding({ left: 12 })
            .onClick(() => {
              this.showHistory = false;
            })
        }
        .width('100%')
        .margin({ bottom: 10 })

        if (this.historyTotal > 0) {
          Text(`共 ${this.historyTotal} 条记录（最多保留200条）`)
            .fontSize(11)
            .fontColor('#999')
            .width('100%')
            .margin({ bottom: 6 })
        }

        if (this.isLoadingHistory) {
          Column() {
            LoadingProgress()
              .width(30)
              .height(30)
              .color('#0099ff')
            Text('加载中...')
              .fontSize(12)
              .fontColor('#999')
              .margin({ top: 6 })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.historyLogs.length === 0) {
          Column() {
            Text('暂无触发记录')
              .fontSize(13)
              .fontColor('#999')
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          Scroll() {
            Column() {
              ForEach(this.historyLogs, (log: TriggerLogEntry) => {
                Column() {
                  // 头部：场景名 + 来源 + 结果
                  Row() {
                    Text(log.sceneName ?? '未知场景')
                      .fontSize(14)
                      .fontWeight(FontWeight.Bold)
                      .fontColor('#333')
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })

                    Text(SceneUtil.getSourceLabel(log.source))
                      .fontSize(10)
                      .fontColor('#ffffff')
                      .backgroundColor('#17a2b8')
                      .borderRadius(4)
                      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                      .margin({ left: 6 })

                    Text(log.ok === true ? '✅' : '❌')
                      .fontSize(12)
                      .margin({ left: 6 })
                  }
                  .width('100%')

                  Text(SceneUtil.formatTime(log.triggeredAt))
                    .fontSize(11)
                    .fontColor('#999')
                    .margin({ top: 3 })

                  // 条件快照
                  if (log.conditionSnapshot && log.conditionSnapshot.length > 0) {
                    Column() {
                      ForEach(log.conditionSnapshot, (snapshot: TriggerLogSnapshot) => {
                        Text(this.getSnapshotText(snapshot))
                          .fontSize(11)
                          .fontColor(snapshot.satisfied === true ? '#28a745' : '#dc3545')
                          .margin({ top: 2 })
                      }, (snapshot: TriggerLogSnapshot, idx: number) => `${log.id ?? 'log'}-c-${idx}`)
                    }
                    .alignItems(HorizontalAlign.Start)
                    .width('100%')
                    .padding(8)
                    .backgroundColor('#f8f9fa')
                    .borderRadius(6)
                    .margin({ top: 6 })
                  }

                  // 动作结果
                  if (log.actionResults && log.actionResults.length > 0) {
                    Column() {
                      ForEach(log.actionResults, (result: SceneActionResult) => {
                        Text(`→ ${result.action ?? ''} ${result.unitId ?? result.value ?? ''} ${result.ok === true ? '✓' : '✗'}`)
                          .fontSize(11)
                          .fontColor(result.ok === true ? '#28a745' : '#dc3545')
                          .margin({ top: 2 })
                      }, (result: SceneActionResult, idx: number) => `${log.id ?? 'log'}-a-${idx}`)
                    }
                    .alignItems(HorizontalAlign.Start)
                    .width('100%')
                    .padding(8)
                    .backgroundColor('#fff8f0')
                    .borderRadius(6)
                    .margin({ top: 6 })
                  }
                }
                .width('100%')
                .padding(10)
                .backgroundColor('#fafbfc')
                .borderRadius(8)
                .margin({ top: 8 })
              }, (log: TriggerLogEntry) => `${log.id ?? ''}-${log.triggeredAt ?? ''}`)
            }
            .width('100%')
            .padding({ bottom: 10 })
          }
          .layoutWeight(1)
          .width('100%')
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('92%')
      .height('85%')
      .padding(16)
      .backgroundColor('#ffffff')
      .borderRadius(16)
    }
    .width('100%')
    .height('100%')
  }
}
