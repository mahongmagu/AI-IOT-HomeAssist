import router from '@ohos.router';
import hilog from '@ohos.hilog';
import promptAction from '@ohos.promptAction';
import { BusinessError } from '@kit.BasicServicesKit';
import { ApiCompatibilityUtil } from '../utils/ApiCompatibilityUtil';
import { ScreenAdaptUtil, BreakpointType } from '../utils/ScreenAdaptUtil';

import { ServerConfig } from '../model/ServerConfig';
import { VoiceInputUtil } from '../utils/VoiceInputUtil';
import { ApiService, ApiResponse, AuthConfigResponse } from '../services/ApiService';
import { WebSocketService, StateUpdateMessage } from '../services/WebSocketService';
import { IndexData } from '../model/IndexData';
import { DeviceGroup, DeviceUnit } from '../model/DeviceModel';
import { DeviceGroupDataSource } from '../utils/DataSource';
import { LoginStorage, LoginCredentials } from '../utils/LoginStorage';
import { DeviceIcons, IconItem } from '../config/DeviceIcons';

// 常量定义
const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'Index';

// 控制结果接口
interface ControlResult {
  success: boolean;
  unitId: string;
  error?: Error;
}

@Entry
@ComponentV2
struct Index {
  @Local indexData: IndexData = new IndexData();
  @Local isServerConfigured: boolean = ServerConfig.isConfigured();
  @Local gridColumns: number = 2; // 响应式列数
  @Local showMenu: boolean = false; // 控制菜单显示
  @Local showConfigDialog: boolean = false; // 控制配置对话框显示
  @Local isStartupLoading: boolean = true; // 启动探测 .env 自动认证期间显示加载态，避免闪现登录页
  // 配置界面 .env 自动认证探测状态：0=未探测 1=探测中 2=可自动认证 3=需手动输入凭据 4=无法连接服务器
  @Local configProbeStatus: number = 0;
  @Local configEnvUsername: string = ''; // 探测到的服务端 .env 认证用户名
  @Local showDeviceManagerDialog: boolean = false; // 控制设备管理对话框显示
  @Local showDeviceUnitDialog: boolean = false; // 控制设备单元管理对话框显示
  @Local showIconSelectorDialog: boolean = false; // 控制图标选择对话框显示
  @Local deviceManagerDialogWidth: string = '90%'; // 设备管理对话框宽度
  @Local deviceManagerDialogHeight: number = 500; // 设备管理对话框高度
  @Local deviceManagerUseTwoColumns: boolean = false; // 设备管理是否使用两列布局
  
  // 设备管理相关临时数据
  @Local newGroupName: string = '';
  @Local newGroupDisplayName: string = '';
  @Local newGroupLocation: string = '';
  @Local newGroupLowPower: boolean = false;
  @Local selectedGroupForEdit: DeviceGroup | null = null;
  @Local selectedGroupForUnit: DeviceGroup | null = null; // 用于设备单元管理对话框的设备组
  @Local newUnitName: string = '';
  @Local newUnitType: 'control' | 'state' | 'text' | 'data' = 'control';
  @Local newUnitStatus: string = ''; // 设备单元状态值
  @Local newUnitIcon: string = ''; // 设备单元图标
  // 手动/自动模式切换（V12）：仅 control 单元可勾选"支持手动/自动切换"
  @Local newUnitModeCapable: boolean = false;
  @Local newUnitModeManual: boolean = false;
  @Local selectedIconForEdit: IconItem | null = null; // 用于图标选择对话框的选中图标
  @Local deviceManagerTab: 'groups' | 'units' = 'groups';
  
  // 设备单元编辑相关数据
  @Local selectedUnitForEdit: DeviceUnit | null = null;
  @Local editUnitName: string = '';
  @Local editUnitType: 'control' | 'state' | 'text' | 'data' = 'control';
  @Local editUnitStatus: string = '';
  @Local editUnitValue: string = '';
  @Local editUnitIcon: string = ''; // 编辑设备单元时的图标
  // 手动/自动模式切换（V12，编辑单元用）：仅 control 单元可勾选
  @Local editUnitModeCapable: boolean = false;
  @Local editUnitModeManual: boolean = false;

  @Computed
  get serverDisplayAddress(): string {
    if (this.indexData.serverIp) {
      return `${this.indexData.serverIp}:${this.indexData.serverPort}`;
    }
    return ServerConfig.getServerAddress();
  }

  private deviceGroupsDataSource: DeviceGroupDataSource = new DeviceGroupDataSource([]);

  // 设备组拖动排序状态
  @Local dragGroupKey: string = ''; // 正在拖动的设备组名（空串表示未拖动）
  @Local dragGroupOffsetY: number = 0; // 被拖卡片的视觉偏移
  @Local isReorderDragging: boolean = false; // 拖动排序进行中：暂停配置轮询、禁用列表滚动
  private dragGroupAccumShift: number = 0; // 已累计交换的槽位数（用于视觉偏移补偿）
  private dragGroupOriginalOrder: string[] = []; // 拖动开始时的组名顺序
  private dragGroupPersisting: boolean = false; // 排序持久化请求进行中（防止重复提交）
  private readonly groupCardSlotHeight: number = 82; // 组卡片槽位高度估值（含底边距）
  private reorderDragStartAt: number = 0; // 最近一次拖拽开始时间戳（ms），用于回收被中断残留的拖拽状态
  // 设备管理弹窗右栏“设备单元列表”拖动排序状态
  @Local dragUnitMgrKey: string = '';
  @Local dragUnitMgrOffsetY: number = 0;
  private dragUnitMgrAccumShift: number = 0; // 已累计交换的槽位数（视觉偏移补偿）
  private dragUnitMgrOriginalOrder: string[] = []; // 拖动开始时的单元ID顺序
  private dragUnitMgrPersisting: boolean = false; // 排序持久化请求进行中（防止重复提交）
  private readonly unitMgrCardSlotHeight: number = 68; // 单元行槽位高度估值（含底边距）

  private ipInputController: TextInputController = new TextInputController();
  private portInputController: TextInputController = new TextInputController();
  private usernameInputController: TextInputController = new TextInputController();
  private passwordInputController: TextInputController = new TextInputController();
  private aiTextInputController: TextInputController = new TextInputController();
  private aiInputText: string = '';
  
  // 配置对话框临时数据
  private configServerIp: string = '';
  private configServerPort: string = '';
  private configUsername: string = '';
  private configPassword: string = '';
  private configProbeTimer: number | undefined = undefined; // 配置界面 .env 探测防抖定时器
  private configProbeSeq: number = 0; // 探测序号，用于丢弃地址再次修改后的过期响应
  
  private loginStorage: LoginStorage = LoginStorage.getInstance();
  
  // 断点变化监听器
  private breakpointListener: (breakpoint: BreakpointType) => void = (breakpoint: BreakpointType) => {
    this.gridColumns = ScreenAdaptUtil.getDeviceGroupColumns();
    this.updateDeviceManagerDialogLayout();
    hilog.info(LOG_DOMAIN, LOG_TAG, `Breakpoint changed to ${breakpoint}, columns updated to ${this.gridColumns}`);
  };

  private updateDeviceManagerDialogLayout(): void {
    const breakpoint = ScreenAdaptUtil.getInstance().getCurrentBreakpoint();
    switch (breakpoint) {
      case 'xs':
      case 'sm':
        this.deviceManagerDialogWidth = '90%';
        this.deviceManagerDialogHeight = 500;
        this.deviceManagerUseTwoColumns = false;
        break;
      case 'md':
        this.deviceManagerDialogWidth = '80%';
        this.deviceManagerDialogHeight = 550;
        this.deviceManagerUseTwoColumns = false;
        break;
      case 'lg':
        this.deviceManagerDialogWidth = '70%';
        this.deviceManagerDialogHeight = 600;
        this.deviceManagerUseTwoColumns = true;
        break;
      case 'xl':
        this.deviceManagerDialogWidth = '60%';
        this.deviceManagerDialogHeight = 650;
        this.deviceManagerUseTwoColumns = true;
        break;
      default:
        this.deviceManagerDialogWidth = '90%';
        this.deviceManagerDialogHeight = 500;
        this.deviceManagerUseTwoColumns = false;
        break;
    }
  }
  
  // Method to show toast using promptAction with compatibility check
  private showToastMessage(message: string): void {
    // 检查设备是否支持promptAction
    if (!ApiCompatibilityUtil.isPromptActionSupported()) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'PromptAction not supported on this device');
      return;
    }
    
    try {
      promptAction.showToast({
        message: message,
        duration: 1500
      });
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to show toast: %{public}s', [error instanceof Error ? error.message : String(error)]);
    }
  }

  aboutToAppear() {
    // 初始化屏幕适配列数
    this.gridColumns = ScreenAdaptUtil.getDeviceGroupColumns();
    // 初始化设备管理对话框布局
    this.updateDeviceManagerDialogLayout();
    hilog.info(LOG_DOMAIN, LOG_TAG, `Screen adapted: device type=${ScreenAdaptUtil.getDeviceType()}, columns=${this.gridColumns}`);
    
    // 注册断点变化监听器，实现响应式布局
    ScreenAdaptUtil.getInstance().addBreakpointListener(this.breakpointListener);
    
    // 初始化登录存储
    // 注意：这里需要获取UIAbility的context，暂时使用全局context
    // 在实际使用中，需要在EntryAbility中初始化LoginStorage
    this.isServerConfigured = ServerConfig.isConfigured();
    
    // 尝试自动登录
    this.tryAutoLogin();
  }

  // 当页面重新显示时（从后台/详情页返回），用服务端缓存状态刷新，避免配置初始值覆盖实时值
  onShow() {
    if (ServerConfig.isConfigured() && !this.indexData.showConfigPage) {
      // 1. 合并 /api/status 的服务端缓存状态（等效于 Android ON_RESUME 的 mergeDeviceStatus）
      this.mergeDeviceStatus();
      // 2. 若 WebSocket 未连接则重连（已连接时 connect 内部会跳过）
      WebSocketService.getInstance().connect();
    }
  }

  aboutToDisappear() {
    // 移除断点变化监听器
    ScreenAdaptUtil.getInstance().removeBreakpointListener(this.breakpointListener);

    // 停止配置轮询
    this.stopConfigPolling();

    // 清理配置探测防抖定时器
    if (this.configProbeTimer !== undefined) {
      clearTimeout(this.configProbeTimer);
      this.configProbeTimer = undefined;
    }

    // 注意：不再断开 WebSocket 连接（与 H5/Android 一致，后台保持连接）。
    // 页面销毁后连接由系统进程回收；切回前台时 onShow 会确保连接可用。
  }

  build() {
    Column() {
      // 基于响应式状态决定显示哪个页面
      if (this.isStartupLoading) {
        // 启动加载页 - 探测服务端 .env 凭据自动认证期间显示（与Android版isStartupLoading行为一致）
        Column() {
          LoadingProgress()
            .width(48)
            .height(48)
          Text('正在连接服务器...')
            .fontSize(14)
            .fontColor('#666')
            .margin({ top: 16 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else if (!this.isServerConfigured) {
        // 配置页面 - 首次启动时需要输入服务端IP地址或域名
        this.ConfigurationPage();
      } else {
        // 主页面
        this.MainPage();
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.White)
  }

  @Builder ConfigurationPage() {
    Column() {
      Image($r('app.media.icon'))
        .width(80)
        .height(80)
        .margin({ top: 80, bottom: 30 })

      Text('AI-IoT设备控制系统')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 50 })

      Column() {
        Text('登录')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .margin({ bottom: 20 })

        TextInput({
          controller: this.ipInputController,
          placeholder: '请输入服务端IP地址或域名'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('90%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.indexData.serverIp = value;
          this.scheduleAuthProbe(value, this.indexData.serverPort);
        })
        .margin({ bottom: 15 })

        TextInput({
          controller: this.portInputController,
          placeholder: '服务端口号 (默认3002)'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('90%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.indexData.serverPort = value;
          this.scheduleAuthProbe(this.indexData.serverIp, value);
        })
        .margin({ bottom: 15 })

        // 服务端 .env 认证配置探测提示
        this.AuthProbeHint()

        TextInput({
          controller: this.usernameInputController,
          placeholder: '请输入用户名'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('90%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.indexData.username = value;
        })
        .margin({ bottom: 15 })

        TextInput({
          controller: this.passwordInputController,
          placeholder: this.configProbeStatus === 2 ? '无需密码（服务端自动认证）' : '请输入密码'
        })
        .type(InputType.Password)
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('90%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.indexData.password = value;
        })
        .margin({ bottom: 15 })

        // 显示剩余尝试次数或锁定时间
        if (this.indexData.isAccountLocked) {
          Text(`账户已锁定，请${Math.floor(this.indexData.remainingLockTime / 60)}分${this.indexData.remainingLockTime % 60}秒后再试`)
            .fontSize(12)
            .fontColor('#dc3545')
            .margin({ bottom: 15 })
        } else if (this.indexData.remainingAttempts < 5) {
          Text(`剩余尝试次数: ${this.indexData.remainingAttempts}`)
            .fontSize(12)
            .fontColor('#dc3545')
            .margin({ bottom: 15 })
        }

        Button() {
          Text(this.indexData.isAccountLocked ? '账户已锁定' : '登录')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .width('100%')
            .height('100%')
        }
        .width('90%')
        .height(50)
        .backgroundColor(this.indexData.isAccountLocked ? '#999' : '#0066cc')
        .borderRadius(8)
        .enabled(!this.indexData.isAccountLocked)
        .onClick(() => {
          if (!this.indexData.isAccountLocked) {
            this.saveServerConfig();
          }
        })
      }
      .width('100%')
      .padding({ top: 20 })
      .backgroundColor('#f5f5f5')
      .margin({ left: 20, right: 20 })
      .borderRadius(12)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder MainPage() {
    Stack() {
      Column() {
        // 标题栏
        Row() {
          // 菜单图标
          Button() {
            Text('☰')
              .fontSize(20)
              .fontColor('#333')
          }
          .width(40)
          .height(40)
          .backgroundColor(Color.Transparent)
          .borderRadius(20)
          .onClick(() => {
            this.showMenu = !this.showMenu;
          })

          // 标题
          Text('AI智能控制助手')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#333')
            .layoutWeight(1)
            .textAlign(TextAlign.Center)

          // 右侧占位符，用于平衡布局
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
        .shadow({
          radius: 2,
          color: '#00000010',
          offsetX: 0,
          offsetY: 1
        })
        .justifyContent(FlexAlign.SpaceBetween)
        .alignItems(VerticalAlign.Center)

        // 下拉菜单
        if (this.showMenu) {
          Column() {
            Text('配置')
              .fontSize(16)
              .fontColor('#333')
              .width('100%')
              .padding({ top: 12, bottom: 12, left: 20, right: 20 })
              .backgroundColor('#ffffff')
              .onClick(() => {
                this.showMenu = false;
                this.openConfigDialog();
              })
            Divider()
              .strokeWidth(1)
              .color('#f0f0f0')
            Text('设备管理')
              .fontSize(16)
              .fontColor('#333')
              .width('100%')
              .padding({ top: 12, bottom: 12, left: 20, right: 20 })
              .backgroundColor('#ffffff')
              .onClick(() => {
                this.showMenu = false;
                this.showDeviceManagerDialog = true;
              })
            Divider()
              .strokeWidth(1)
              .color('#f0f0f0')
            Text('场景及自动化')
              .fontSize(16)
              .fontColor('#333')
              .width('100%')
              .padding({ top: 12, bottom: 12, left: 20, right: 20 })
              .backgroundColor('#ffffff')
              .onClick(() => {
                this.showMenu = false;
                if (!ApiCompatibilityUtil.isRouterSupported()) {
                  hilog.warn(LOG_DOMAIN, LOG_TAG, 'Router not supported on this device');
                  this.showToastMessage('当前设备不支持页面跳转');
                  return;
                }
                try {
                  router.pushUrl({
                    url: 'pages/SceneAutomation'
                  }, router.RouterMode.Single, (err) => {
                    if (err) {
                      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to navigate to SceneAutomation: %{public}s', [err.message]);
                      this.showToastMessage('页面跳转失败');
                    }
                  });
                } catch (error) {
                  hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to navigate to SceneAutomation: %{public}s', [(error as Error).message]);
                  this.showToastMessage('页面跳转失败');
                }
              })
          }
          .width(120)
          .backgroundColor('#ffffff')
          .border({
            width: 1,
            color: '#e0e0e0'
          })
          .borderRadius(8)
          .shadow({
            radius: 4,
            color: '#00000020',
            offsetX: 0,
            offsetY: 2
          })
          .position({ x: 16, y: 60 })
          .zIndex(100)
        }

        // 顶部状态栏
        Row() {
          Text(`服务器: ${this.serverDisplayAddress}`)
            .fontSize(12)
            .fontColor('#666')
          
          if (this.indexData.isConnected) {
            Text('● 已连接')
              .fontSize(12)
              .fontColor('#28a745')
              .margin({ left: 10 })
          } else {
            Text('○ 未连接')
              .fontSize(12)
              .fontColor('#dc3545')
              .margin({ left: 10 })
          }
        }
        .width('100%')
        .height(40)
        .padding({ left: 20, right: 20 })
        .justifyContent(FlexAlign.Start)
        .alignItems(VerticalAlign.Center)

        // 设备网格 - 支持折叠屏时根据屏幕宽度动态调整列数
        Scroll() {
          Grid() {
            LazyForEach(this.deviceGroupsDataSource, (item: DeviceGroup) => {
              GridItem() {
                this.DeviceCard(item)
              }
            }, (item: DeviceGroup) => `${item.id}-${item.displayName}-${item.location}-${item.isOffline}-${item.lowPower}-${item.units?.map(u => u.status).join(',')}`)
          }
          .columnsTemplate(ScreenAdaptUtil.generateColumnsTemplate(this.gridColumns))
          .padding({ top: 15, left: 15, right: 15 })
          .width('100%')
          .rowsGap(15)
          .columnsGap(15)
          // 长按拖拽排序：编辑模式下可拖拽内部 GridItem
          .editMode(true)
          .supportAnimation(true)
          .onItemDragStart((event: ItemDragInfo, itemIndex: number) => {
            const group: DeviceGroup | undefined = this.deviceGroupsDataSource.getData(itemIndex);
            if (!group) {
              return;
            }
            // 标记拖拽进行中：阻止配置轮询/状态更新在拖拽期间重建网格、打断拖拽
            this.isReorderDragging = true;
            this.reorderDragStartAt = Date.now();
            hilog.info(LOG_DOMAIN, LOG_TAG, 'Main grid drag start: index=%{public}d, group=%{public}s',
              [itemIndex, group.groupName]);
            return this.GroupDragPreview(group);
          })
          .onItemDrop((event: ItemDragInfo, itemIndex: number, insertIndex: number, isSuccess: boolean) => {
            this.isReorderDragging = false;
            this.handleGroupDrop(itemIndex, insertIndex, isSuccess);
          })
        }
        .width('100%')
        .height(0)
        .scrollBar(BarState.Off)
        .layoutWeight(1)

        // AI控制面板
        this.AiControlPanel()
        
        // 底部状态栏
        this.BottomStatusBar()
      }

      // 配置对话框 - 覆盖在页面上方
      if (this.showConfigDialog) {
        Column() {
          this.ConfigDialog()
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#00000050')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .zIndex(200)
      }

      // 设备管理对话框 - 覆盖在页面上方
      if (this.showDeviceManagerDialog) {
        Column() {
          this.DeviceManagerDialog()
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#00000050')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .zIndex(200)
      }

      if (this.showDeviceUnitDialog) {
        Column() {
          this.DeviceUnitManagerDialog()
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#00000050')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .zIndex(200)
      }

      if (this.showIconSelectorDialog) {
        Column() {
          this.IconSelectorDialog()
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#00000050')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .zIndex(210)
      }
    }
    .width('100%')
    .height('100%')
  }
  
  // 配置界面服务端 .env 认证配置探测提示（配置页与配置弹窗共用）
  @Builder AuthProbeHint() {
    if (this.configProbeStatus === 1) {
      Text('正在检测服务端认证配置...')
        .fontSize(12)
        .fontColor('#666')
        .margin({ bottom: 12 })
    } else if (this.configProbeStatus === 2) {
      Text('✓ 服务端已配置自动认证，无需输入密码，点击保存即可登录')
        .fontSize(12)
        .fontColor('#28a745')
        .margin({ bottom: 12 })
    } else if (this.configProbeStatus === 3) {
      Text('服务端未配置自动认证，请输入用户名和密码')
        .fontSize(12)
        .fontColor('#e67e22')
        .margin({ bottom: 12 })
    } else if (this.configProbeStatus === 4) {
      Text('无法连接服务器，请检查地址和端口')
        .fontSize(12)
        .fontColor('#dc3545')
        .margin({ bottom: 12 })
    }
  }

  @Builder ConfigDialog() {
    Column() {
      Text('配置')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 30 })

      Column() {
        TextInput({
          text: this.configServerIp,
          placeholder: '请输入服务端IP地址或域名'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.configServerIp = value;
          this.scheduleAuthProbe(value, this.configServerPort);
        })
        .margin({ bottom: 15 })

        TextInput({
          text: this.configServerPort,
          placeholder: '服务端口号 (默认3002)'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.configServerPort = value;
          this.scheduleAuthProbe(this.configServerIp, value);
        })
        .margin({ bottom: 15 })

        // 服务端 .env 认证配置探测提示
        this.AuthProbeHint()

        TextInput({
          text: this.configUsername,
          placeholder: '请输入用户名'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.configUsername = value;
        })
        .margin({ bottom: 15 })

        TextInput({
          text: this.configPassword,
          placeholder: this.configProbeStatus === 2 ? '无需密码（服务端自动认证）' : '请输入密码'
        })
        .type(InputType.Password)
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(50)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.configPassword = value;
        })
        .margin({ bottom: 20 })

        Row() {
          Button() {
            Text('取消')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .width('45%')
          .height(50)
          .backgroundColor('#999')
          .borderRadius(8)
          .onClick(() => {
            this.showConfigDialog = false;
          })
          .margin({ right: '5%' })

          Button() {
            Text('保存')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
          }
          .width('45%')
          .height(50)
          .backgroundColor('#0066cc')
          .borderRadius(8)
          .onClick(() => {
            this.saveConfig();
          })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
    }
    .width('85%')
    .padding({ top: 30, bottom: 30 })
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .shadow({
      radius: 8,
      color: '#00000030',
      offsetX: 0,
      offsetY: 4
    })
  }
  
  @Builder DeviceManagerDialog() {
    Column() {
      Row() {
        Text('设备管理')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .margin({ bottom: 20 })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Button() {
          Text('✕')
            .fontSize(18)
            .fontColor('#666')
        }
        .width(36)
        .height(36)
        .backgroundColor('#f5f5f5')
        .borderRadius(18)
        .onClick(() => {
          this.showDeviceManagerDialog = false;
          this.resetDeviceManagerForm();
        })
      }
      .width('100%')
      .padding({ right: 10 })

      // 内容区域 - 响应式布局（只保留设备组管理）
      if (this.deviceManagerUseTwoColumns) {
        Row() {
          this.DeviceGroupManagerTwoColumnLayout()
        }
        .width('100%')
        .height(this.deviceManagerDialogHeight)
      } else {
        Scroll() {
          Column() {
            this.DeviceGroupManagerContent()
          }
          .width('100%')
        }
        .width('100%')
        .height(this.deviceManagerDialogHeight)
        // 拖拽排序期间仅禁用触摸滚动；不改 scrollable（动态切换滚动方向会重置滚动位置，
        // 导致下滑后长按设备时列表跳回顶部、拖动手势组件被销毁）
        .enableScrollInteraction(!this.isReorderDragging)
        .scrollBar(BarState.Off)
      }
    }
    .width(this.deviceManagerDialogWidth)
    .constraintSize({ maxWidth: 800, maxHeight: 700 })
    .padding({ top: 20, bottom: 20, left: 20, right: 20 })
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .shadow({
      radius: 8,
      color: '#00000030',
      offsetX: 0,
      offsetY: 4
    })
  }

  @Builder IconSelectorDialog() {
    Column() {
      Row() {
        Text('选择图标')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Button() {
          Text('✕')
            .fontSize(18)
            .fontColor('#666')
        }
        .width(36)
        .height(36)
        .backgroundColor('#f5f5f5')
        .borderRadius(18)
        .onClick(() => {
          this.showIconSelectorDialog = false;
        })
      }
      .width('100%')
      .padding({ right: 10 })
      .margin({ bottom: 20 })

      Scroll() {
        Grid() {
          ForEach(DeviceIcons, (iconItem: IconItem) => {
            GridItem() {
              Column() {
                Text(iconItem.icon)
                  .fontSize(40)
                  .margin({ bottom: 8 })
                Text(iconItem.label)
                  .fontSize(12)
                  .fontColor('#666')
              }
              .width('100%')
              .height(70) // 固定高度，确保每行图标高度一致
              .justifyContent(FlexAlign.Center)
              .borderRadius(8)
              .backgroundColor((this.selectedUnitForEdit ? this.editUnitIcon : this.newUnitIcon) === iconItem.icon ? '#e6f7ff' : '#f5f5f5')
              .border({
                width: (this.selectedUnitForEdit ? this.editUnitIcon : this.newUnitIcon) === iconItem.icon ? 2 : 1,
                color: (this.selectedUnitForEdit ? this.editUnitIcon : this.newUnitIcon) === iconItem.icon ? '#0066cc' : '#e0e0e0'
              })
              .onClick(() => {
                if (this.selectedUnitForEdit) {
                  this.editUnitIcon = iconItem.icon;
                } else {
                  this.newUnitIcon = iconItem.icon;
                }
                this.showIconSelectorDialog = false;
              })
            }
          }, (iconItem: IconItem) => iconItem.key)
        }
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
        .rowsGap(15)
        .columnsGap(15)
        .width('100%')
      }
      .width('100%')
      .height(420) // 5行图标高度：70*5 + 15*4 = 350 + 60 = 410，留一些余量
      .scrollBar(BarState.Off)
    }
    .width('90%')
    .constraintSize({ maxWidth: 500, maxHeight: 580 }) // 调整对话框最大高度以容纳5行图标
    .padding(20)
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .shadow({
      radius: 8,
      color: '#00000030',
      offsetX: 0,
      offsetY: 4
    })
  }

  // 表单"支持手动/自动切换"配置区（添加单元表单，V12 modeCapable，仅 control 类型显示）
  // 勾选后服务端落库 modeCapable/modeManual 等字段，取消勾选则清除，避免残留脏字段
  @Builder NewUnitModeCapableSection() {
    if (this.newUnitType === 'control') {
      Column() {
        Row() {
          Text('支持手动/自动切换')
            .fontSize(14)
            .fontColor('#333')
          Blank()
          Toggle({ type: ToggleType.Switch, isOn: this.newUnitModeCapable })
            .selectedColor('#0066cc')
            .onChange((isOn: boolean) => {
              this.newUnitModeCapable = isOn;
              if (!isOn) {
                this.newUnitModeManual = false;
              }
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor('#f8f9fa')
        .borderRadius(8)
        .margin({ bottom: 10 })

        if (this.newUnitModeCapable) {
          Row() {
            Text('初始模式:')
              .fontSize(14)
              .fontColor('#666')
              .margin({ right: 10 })

            Button('自动')
              .fontSize(13)
              .fontColor(!this.newUnitModeManual ? '#ffffff' : '#666')
              .backgroundColor(!this.newUnitModeManual ? '#0066cc' : '#f5f5f5')
              .borderRadius(6)
              .height(34)
              .width(64)
              .onClick(() => {
                this.newUnitModeManual = false;
              })
              .margin({ right: 8 })

            Button('手动')
              .fontSize(13)
              .fontColor(this.newUnitModeManual ? '#ffffff' : '#666')
              .backgroundColor(this.newUnitModeManual ? '#0066cc' : '#f5f5f5')
              .borderRadius(6)
              .height(34)
              .width(64)
              .onClick(() => {
                this.newUnitModeManual = true;
              })
          }
          .width('100%')
          .margin({ bottom: 20 })
        }
      }
      .width('100%')
    }
  }

  // 表单"支持手动/自动切换"配置区（编辑单元表单，V12 modeCapable，仅 control 类型显示）
  @Builder EditUnitModeCapableSection() {
    if (this.editUnitType === 'control') {
      Column() {
        Row() {
          Text('支持手动/自动切换')
            .fontSize(14)
            .fontColor('#333')
          Blank()
          Toggle({ type: ToggleType.Switch, isOn: this.editUnitModeCapable })
            .selectedColor('#0066cc')
            .onChange((isOn: boolean) => {
              this.editUnitModeCapable = isOn;
              if (!isOn) {
                this.editUnitModeManual = false;
              }
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor('#f8f9fa')
        .borderRadius(8)
        .margin({ bottom: 10 })

        if (this.editUnitModeCapable) {
          Row() {
            Text('初始模式:')
              .fontSize(14)
              .fontColor('#666')
              .margin({ right: 10 })

            Button('自动')
              .fontSize(13)
              .fontColor(!this.editUnitModeManual ? '#ffffff' : '#666')
              .backgroundColor(!this.editUnitModeManual ? '#0066cc' : '#f5f5f5')
              .borderRadius(6)
              .height(34)
              .width(64)
              .onClick(() => {
                this.editUnitModeManual = false;
              })
              .margin({ right: 8 })

            Button('手动')
              .fontSize(13)
              .fontColor(this.editUnitModeManual ? '#ffffff' : '#666')
              .backgroundColor(this.editUnitModeManual ? '#0066cc' : '#f5f5f5')
              .borderRadius(6)
              .height(34)
              .width(64)
              .onClick(() => {
                this.editUnitModeManual = true;
              })
          }
          .width('100%')
          .margin({ bottom: 15 })
        }
      }
      .width('100%')
    }
  }

  @Builder DeviceUnitManagerDialog() {
    Column() {
      Row() {
        Text(`添加设备单元 - ${this.selectedGroupForUnit?.displayName || this.selectedGroupForUnit?.groupName || ''}`)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .margin({ bottom: 20 })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Button() {
          Text('✕')
            .fontSize(18)
            .fontColor('#666')
        }
        .width(36)
        .height(36)
        .backgroundColor('#f5f5f5')
        .borderRadius(18)
        .onClick(() => {
          this.showDeviceUnitDialog = false;
          this.selectedGroupForUnit = null;
          this.newUnitName = '';
          this.newUnitType = 'control';
          this.newUnitStatus = '';
          this.newUnitIcon = '';
          this.newUnitModeCapable = false;
          this.newUnitModeManual = false;
        })
      }
      .width('100%')
      .padding({ right: 10 })

      Scroll() {
        Column() {
          // 设备单元名称输入
          Text('设备单元名称')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 10 })

          TextInput({
            text: this.newUnitName,
            placeholder: '请输入设备单元名称（英文）'
          })
          .placeholderColor('#999')
          .padding({ left: 15, right: 15 })
          .height(45)
          .width('100%')
          .backgroundColor('#f5f5f5')
          .borderRadius(8)
          .onChange((value: string) => {
            this.newUnitName = value;
          })
          .margin({ bottom: 20 })

          // 设备单元类型选择
          Text('设备单元类型')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 10 })

          Row() {
            Button('控制')
              .fontSize(14)
              .fontColor(this.newUnitType === 'control' ? '#ffffff' : '#666')
              .backgroundColor(this.newUnitType === 'control' ? '#0066cc' : '#f5f5f5')
              .borderRadius(8)
              .height(40)
              .layoutWeight(1)
              .onClick(() => {
                this.newUnitType = 'control';
                this.newUnitStatus = '';
              })
              .margin({ right: 10 })

            Button('状态')
              .fontSize(14)
              .fontColor(this.newUnitType === 'state' ? '#ffffff' : '#666')
              .backgroundColor(this.newUnitType === 'state' ? '#0066cc' : '#f5f5f5')
              .borderRadius(8)
              .height(40)
              .layoutWeight(1)
              .onClick(() => {
                this.newUnitType = 'state';
                this.newUnitStatus = '';
              })
              .margin({ right: 10 })

            Button('文本')
              .fontSize(14)
              .fontColor(this.newUnitType === 'text' ? '#ffffff' : '#666')
              .backgroundColor(this.newUnitType === 'text' ? '#0066cc' : '#f5f5f5')
              .borderRadius(8)
              .height(40)
              .layoutWeight(1)
              .onClick(() => {
                this.newUnitType = 'text';
                this.newUnitStatus = '';
              })
              .margin({ right: 10 })

            Button('数据')
              .fontSize(14)
              .fontColor(this.newUnitType === 'data' ? '#ffffff' : '#666')
              .backgroundColor(this.newUnitType === 'data' ? '#0066cc' : '#f5f5f5')
              .borderRadius(8)
              .height(40)
              .layoutWeight(1)
              .onClick(() => {
                this.newUnitType = 'data';
                this.newUnitStatus = '';
              })
          }
          .width('100%')
          .margin({ bottom: 20 })

          // 设备单元状态值输入
          Text('设备单元状态值')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 10 })

          // 根据类型显示不同的输入方式
          if (this.newUnitType === 'control') {
            Row() {
              Button('ON')
                .fontSize(14)
                .fontColor(this.newUnitStatus === 'ON' ? '#ffffff' : '#666')
                .backgroundColor(this.newUnitStatus === 'ON' ? '#0066cc' : '#f5f5f5')
                .borderRadius(8)
                .height(40)
                .layoutWeight(1)
                .onClick(() => {
                  this.newUnitStatus = 'ON';
                })
                .margin({ right: 10 })

              Button('OFF')
                .fontSize(14)
                .fontColor(this.newUnitStatus === 'OFF' ? '#ffffff' : '#666')
                .backgroundColor(this.newUnitStatus === 'OFF' ? '#0066cc' : '#f5f5f5')
                .borderRadius(8)
                .height(40)
                .layoutWeight(1)
                .onClick(() => {
                  this.newUnitStatus = 'OFF';
                })
            }
            .width('100%')
            .margin({ bottom: 20 })
          } else if (this.newUnitType === 'state' || this.newUnitType === 'text') {
            TextInput({
              text: this.newUnitStatus,
              placeholder: '请输入文本或数字'
            })
            .placeholderColor('#999')
            .padding({ left: 15, right: 15 })
            .height(45)
            .width('100%')
            .backgroundColor('#f5f5f5')
            .borderRadius(8)
            .onChange((value: string) => {
              this.newUnitStatus = value;
            })
            .margin({ bottom: 20 })
          } else if (this.newUnitType === 'data') {
            TextInput({
              text: this.newUnitStatus,
              placeholder: '请输入数字'
            })
            .placeholderColor('#999')
            .padding({ left: 15, right: 15 })
            .height(45)
            .width('100%')
            .backgroundColor('#f5f5f5')
            .borderRadius(8)
            .inputFilter('[0-9.-]', (e: string) => {
              hilog.warn(LOG_DOMAIN, LOG_TAG, 'Invalid input: %{public}s', [e]);
            })
            .onChange((value: string) => {
              this.newUnitStatus = value;
            })
            .margin({ bottom: 20 })
          }

          // 手动/自动模式切换（V12）：仅 control 类型显示
          this.NewUnitModeCapableSection()

          // 设备单元图标
          Text('设备单元图标')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 10 })

          Row() {
            // 显示当前选中的图标
            if (this.newUnitIcon) {
              Text(this.newUnitIcon)
                .fontSize(32)
                .margin({ right: 10 })
            }

            Button(this.newUnitIcon ? '更换图标' : '选择图标')
              .fontSize(14)
              .fontColor('#ffffff')
              .backgroundColor('#0066cc')
              .borderRadius(8)
              .height(40)
              .layoutWeight(1)
              .onClick(() => {
                this.showIconSelectorDialog = true;
              })
          }
          .width('100%')
          .margin({ bottom: 30 })

          // 按钮区域
          Row() {
            Button() {
              Text('添加')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor('#ffffff')
            }
            .width('45%')
            .height(45)
            .backgroundColor('#0066cc')
            .borderRadius(8)
            .onClick(() => {
              this.addDeviceUnitInDialog();
            })

            Blank().width('10%')

            Button() {
              Text('退出')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor('#ffffff')
            }
            .width('45%')
            .height(45)
            .backgroundColor('#999999')
            .borderRadius(8)
            .onClick(() => {
              this.showDeviceUnitDialog = false;
              this.selectedGroupForUnit = null;
              this.newUnitName = '';
              this.newUnitType = 'control';
              this.newUnitStatus = '';
              this.newUnitIcon = '';
            })
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 20, right: 20 })
      }
      .width('100%')
      .height(500)
      .scrollBar(BarState.Off)
    }
    .width('90%')
    .constraintSize({ maxWidth: 500, maxHeight: 650 })
    .padding({ top: 20, bottom: 20, left: 20, right: 20 })
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .shadow({
      radius: 8,
      color: '#00000030',
      offsetX: 0,
      offsetY: 4
    })
  }

  @Builder DeviceGroupManagerTwoColumnLayout() {
    Column() {
      // 只在非编辑模式下显示添加设备组表单
      if (!this.selectedGroupForEdit) {
        Text('添加设备组')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .margin({ bottom: 15 })

        TextInput({
          text: this.newGroupName,
          placeholder: '设备组名称（英文）'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(45)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.newGroupName = value;
        })
        .margin({ bottom: 10 })

        TextInput({
          text: this.newGroupDisplayName,
          placeholder: '显示名称（中文）'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(45)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.newGroupDisplayName = value;
        })
        .margin({ bottom: 10 })

        TextInput({
          text: this.newGroupLocation,
          placeholder: '位置（可选）'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(45)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.newGroupLocation = value;
        })
        .margin({ bottom: 10 })

        // 低功耗设备勾选
        Row() {
          Checkbox()
            .select(this.newGroupLowPower)
            .onChange((checked: boolean) => {
              this.newGroupLowPower = checked;
            })
            .margin({ right: 8 })
          Text('低功耗设备')
            .fontSize(13)
            .fontColor('#666')
        }
        .width('100%')
        .margin({ bottom: 15 })

        Button() {
          Text('添加')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#ffffff')
        }
        .width('100%')
        .height(45)
        .backgroundColor('#0066cc')
        .borderRadius(8)
        .onClick(() => {
          this.createNewDeviceGroup();
        })
        .margin({ bottom: 20 })
      }

      if (this.selectedGroupForEdit) {
        Divider()
          .strokeWidth(1)
          .color('#f0f0f0')
          .margin({ bottom: 15 })

        Text('编辑设备组')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .margin({ bottom: 15 })

        TextInput({
          text: this.newGroupName,
          placeholder: '设备组名称（英文）'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(45)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.newGroupName = value;
        })
        .margin({ bottom: 10 })

        TextInput({
          text: this.newGroupDisplayName,
          placeholder: '显示名称（中文）'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(45)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.newGroupDisplayName = value;
        })
        .margin({ bottom: 10 })

        TextInput({
          text: this.newGroupLocation,
          placeholder: '位置（可选）'
        })
        .placeholderColor('#999')
        .padding({ left: 15, right: 15 })
        .height(45)
        .width('100%')
        .backgroundColor('#f5f5f5')
        .borderRadius(8)
        .onChange((value: string) => {
          this.newGroupLocation = value;
        })
        .margin({ bottom: 10 })

        // 低功耗设备勾选
        Row() {
          Checkbox()
            .select(this.newGroupLowPower)
            .onChange((checked: boolean) => {
              this.newGroupLowPower = checked;
            })
            .margin({ right: 8 })
          Text('低功耗设备')
            .fontSize(13)
            .fontColor('#666')
        }
        .width('100%')
        .margin({ bottom: 15 })

        Button() {
          Text('保存修改')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#ffffff')
        }
        .width('100%')
        .height(40)
        .backgroundColor('#28a745')
        .borderRadius(8)
        .onClick(() => {
          this.updateDeviceGroup();
        })
        .margin({ bottom: 10 })

        Button() {
          Text('取消编辑')
            .fontSize(14)
            .fontColor('#666')
        }
        .width('100%')
        .height(40)
        .backgroundColor('#f0f0f0')
        .borderRadius(8)
        .onClick(() => {
          this.selectedGroupForEdit = null;
          this.newGroupName = '';
          this.newGroupDisplayName = '';
          this.newGroupLocation = '';
          this.newGroupLowPower = false;
        })
      }
    }
    .width('45%')
    .alignItems(HorizontalAlign.Start)

    Divider()
      .vertical(true)
      .strokeWidth(1)
      .color('#e0e0e0')
      .margin({ left: 10, right: 10 })

    Column() {
      Text('设备组列表')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 15 })

      Scroll() {
        Column() {
          if (this.indexData.deviceGroups.length === 0) {
            Text('暂无设备组')
              .fontSize(14)
              .fontColor('#999')
              .margin({ top: 20 })
          } else {
            LazyForEach(this.deviceGroupsDataSource, (item: DeviceGroup) => {
              Row() {
                Column() {
                  Text(item.displayName || item.groupName)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                  if (item.location) {
                    Text(`📍 ${item.location}`)
                      .fontSize(12)
                      .fontColor('#666')
                  }
                  Text(`单元数: ${this.getVisibleUnitCount(item.units)}`)
                    .fontSize(12)
                    .fontColor('#666')
                  if (item.lowPower === true) {
                    Text('🔋 低功耗设备')
                      .fontSize(12)
                      .fontColor('#e67700')
                      .margin({ top: 2 })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Row() {
                  Button() {
                    Text('编辑')
                      .fontSize(12)
                      .fontColor('#0066cc')
                  }
                  .width(50)
                  .height(30)
                  .backgroundColor('#f0f0f0')
                  .borderRadius(4)
                  .onClick(() => {
                    this.selectedGroupForEdit = item;
                    this.newGroupName = item.groupName;
                    this.newGroupDisplayName = item.displayName || '';
                    this.newGroupLocation = item.location || '';
                    this.newGroupLowPower = item.lowPower === true;
                  })
                  .margin({ right: 5 })

                  Button() {
                    Text('删除')
                      .fontSize(12)
                      .fontColor('#dc3545')
                  }
                  .width(50)
                  .height(30)
                  .backgroundColor('#f0f0f0')
                  .borderRadius(4)
                  .onClick(() => {
                    this.deleteDeviceGroup(item.groupName);
                  })
                }
              }
              .width('100%')
              .padding({ top: 10, bottom: 10, left: 10, right: 10 })
              .backgroundColor(this.selectedGroupForEdit?.groupName === item.groupName ? '#e3f2fd' : '#f8f9fa')
              .borderRadius(8)
              .margin({ bottom: 10 })
              .translate({ y: this.dragGroupKey === item.groupName ? this.dragGroupOffsetY : 0 })
              .scale(this.dragGroupKey === item.groupName ? { x: 1.03, y: 1.03 } : { x: 1, y: 1 })
              .zIndex(this.dragGroupKey === item.groupName ? 10 : 0)
              .gesture(GestureGroup(GestureMode.Sequence,
                LongPressGesture({ duration: 300 })
                  .onAction(() => {
                    this.startGroupDrag(item.groupName);
                  })
                  .onActionEnd(() => {
                    this.endGroupDrag(item.groupName);
                  }),
                PanGesture({ direction: PanDirection.Vertical, distance: 5 })
                  .onActionUpdate((event: GestureEvent) => {
                    this.handleGroupDragUpdate(item.groupName, event.offsetY);
                  })
                  .onActionEnd(() => {
                    this.endGroupDrag(item.groupName);
                  })
              ))
            }, (item: DeviceGroup) => `${item.id}-${item.displayName}-${item.location}-${item.lowPower === true}`)
          }
        }
        .width('100%')
      }
      .width('100%')
      .layoutWeight(1)
      // 拖拽排序期间仅禁用触摸滚动；不改 scrollable（动态切换滚动方向会重置滚动位置，
      // 导致下滑后长按设备时列表跳回顶部、拖动手势组件被销毁）
      .enableScrollInteraction(!this.isReorderDragging)
      .scrollBar(BarState.Auto)
    }
    .width('45%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder DeviceUnitManagerTwoColumnLayout() {
    Column() {
      if (this.indexData.deviceGroups.length === 0) {
        Text('请先创建设备组')
          .fontSize(14)
          .fontColor('#999')
          .margin({ top: 50 })
      } else {
        Text('选择设备组')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .margin({ bottom: 10 })

        Scroll() {
          Column() {
            LazyForEach(this.deviceGroupsDataSource, (item: DeviceGroup) => {
              Row() {
                Text(item.displayName || item.groupName)
                  .fontSize(14)
                  .layoutWeight(1)
                Text(`(${this.getVisibleUnitCount(item.units)}个单元)`)
                  .fontSize(12)
                  .fontColor('#666')
              }
              .width('100%')
              .padding({ top: 12, bottom: 12, left: 15 })
              .backgroundColor(this.selectedGroupForEdit?.groupName === item.groupName ? '#e3f2fd' : '#f8f9fa')
              .borderRadius(8)
              .onClick(() => {
                this.selectedGroupForEdit = item;
              })
              .margin({ bottom: 8 })
            }, (item: DeviceGroup) => `${item.id}-${item.displayName}-${item.location}`)
          }
          .width('100%')
        }
        .width('100%')
        .height(180)
        .scrollBar(BarState.Auto)
        .margin({ bottom: 20 })

        if (this.selectedGroupForEdit) {
          Text(`添加单元 - ${this.selectedGroupForEdit.displayName}`)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 15 })

          TextInput({
            text: this.newUnitName,
            placeholder: '设备单元名称'
          })
          .placeholderColor('#999')
          .padding({ left: 15, right: 15 })
          .height(45)
          .width('100%')
          .backgroundColor('#f5f5f5')
          .borderRadius(8)
          .onChange((value: string) => {
            this.newUnitName = value;
          })
          .margin({ bottom: 10 })

          Row() {
            Text('类型:')
              .fontSize(14)
              .fontColor('#666')
              .margin({ right: 10 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(['control', 'state', 'text', 'data'], (type: string) => {
                Button() {
                  Text(type)
                    .fontSize(12)
                    .fontColor(this.newUnitType === type ? '#ffffff' : '#666')
                }
                .width(60)
                .height(32)
                .backgroundColor(this.newUnitType === type ? '#0066cc' : '#f0f0f0')
                .borderRadius(4)
                .onClick(() => {
                  this.newUnitType = type as 'control' | 'state' | 'text' | 'data';
                })
                .margin({ right: 8 })
              }, (type: string) => type)
            }
            .layoutWeight(1)
          }
          .width('100%')
          .margin({ bottom: 15 })

          Button() {
            Text('添加单元')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor('#ffffff')
          }
          .width('100%')
          .height(45)
          .backgroundColor('#0066cc')
          .borderRadius(8)
          .onClick(() => {
            this.addDeviceUnit();
          })
        }
      }
    }
    .width('45%')
    .alignItems(HorizontalAlign.Start)

    Divider()
      .vertical(true)
      .strokeWidth(1)
      .color('#e0e0e0')
      .margin({ left: 10, right: 10 })

    Column() {
      if (this.selectedGroupForEdit) {
        Text('设备单元列表')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .margin({ bottom: 15 })

        Scroll() {
          Column() {
            if (this.getManageableUnits(this.selectedGroupForEdit.units).length === 0) {
              Text('暂无设备单元')
                .fontSize(14)
                .fontColor('#999')
                .margin({ top: 20 })
            } else {
              ForEach(this.getManageableUnits(this.selectedGroupForEdit.units), (unit: DeviceUnit) => {
                Column() {
                  Row() {
                    Column() {
                      Text(unit.name)
                        .fontSize(14)
                        .fontWeight(FontWeight.Medium)
                      Text(`类型: ${unit.type} | 状态: ${unit.status}`)
                        .fontSize(12)
                        .fontColor('#666')
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Row() {
                      Button() {
                        Text('编辑')
                          .fontSize(12)
                          .fontColor('#0066cc')
                      }
                      .width(50)
                      .height(30)
                      .backgroundColor('#f0f0f0')
                      .borderRadius(4)
                      .onClick(() => {
                        this.selectedUnitForEdit = unit;
                        this.editUnitName = unit.name;
                        this.editUnitType = this.toBusinessUnitType(unit.type);
                        this.editUnitStatus = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
                        this.editUnitValue = '';
                        this.editUnitIcon = unit.customIcon || ''; // 初始化图标
                      })
                      .margin({ right: 5 })

                      Button() {
                        Text('删除')
                          .fontSize(12)
                          .fontColor('#dc3545')
                      }
                      .width(50)
                      .height(30)
                      .backgroundColor('#f0f0f0')
                      .borderRadius(4)
                      .onClick(() => {
                        this.deleteDeviceUnit(this.selectedGroupForEdit!.groupName, unit.id);
                      })
                    }
                  }
                  .width('100%')
                  .padding({ top: 10, bottom: 10, left: 10, right: 10 })
                  .backgroundColor('#f8f9fa')
                  .borderRadius(8)
                  .margin({ bottom: 10 })
                  .translate({ y: this.dragUnitMgrKey === unit.id ? this.dragUnitMgrOffsetY : 0 })
                  .scale(this.dragUnitMgrKey === unit.id ? { x: 1.03, y: 1.03 } : { x: 1, y: 1 })
                  .zIndex(this.dragUnitMgrKey === unit.id ? 10 : 0)
                  .gesture(GestureGroup(GestureMode.Sequence,
                    LongPressGesture({ duration: 300 })
                      .onAction(() => {
                        this.startUnitMgrDrag(unit.id);
                      })
                      .onActionEnd(() => {
                        this.endUnitMgrDrag(unit.id);
                      }),
                    PanGesture({ direction: PanDirection.Vertical, distance: 5 })
                      .onActionUpdate((event: GestureEvent) => {
                        this.handleUnitMgrDragUpdate(unit.id, event.offsetY);
                      })
                      .onActionEnd(() => {
                        this.endUnitMgrDrag(unit.id);
                      })
                  ))

                  if (this.selectedUnitForEdit && this.selectedUnitForEdit.id === unit.id) {
                    Column() {
                      Text(`编辑: ${unit.name}`)
                        .fontSize(14)
                        .fontWeight(FontWeight.Medium)
                        .margin({ bottom: 10 })

                      TextInput({
                        text: this.editUnitName,
                        placeholder: '设备单元名称'
                      })
                      .placeholderColor('#999')
                      .padding({ left: 10, right: 10 })
                      .height(38)
                      .width('100%')
                      .backgroundColor('#ffffff')
                      .borderRadius(6)
                      .onChange((value: string) => {
                        this.editUnitName = value;
                      })
                      .margin({ bottom: 8 })

                      Flex({ wrap: FlexWrap.Wrap }) {
                        ForEach(['control', 'state', 'text', 'data'], (type: string) => {
                          Button() {
                            Text(type)
                              .fontSize(11)
                              .fontColor(this.editUnitType === type ? '#ffffff' : '#666')
                          }
                          .width(55)
                          .height(28)
                          .backgroundColor(this.editUnitType === type ? '#0066cc' : '#f0f0f0')
                          .borderRadius(4)
                          .onClick(() => {
                            this.editUnitType = type as 'control' | 'state' | 'text' | 'data';
                          })
                          .margin({ right: 6 })
                        }, (type: string) => type)
                      }
                      .width('100%')
                      .margin({ bottom: 8 })

                      TextInput({
                        text: this.editUnitStatus,
                        placeholder: '状态/数值'
                      })
                      .placeholderColor('#999')
                      .padding({ left: 10, right: 10 })
                      .height(38)
                      .width('100%')
                      .backgroundColor('#ffffff')
                      .borderRadius(6)
                      .onChange((value: string) => {
                        this.editUnitStatus = value;
                      })
                      .margin({ bottom: 10 })

                      Row() {
                        Button() {
                          Text('取消')
                            .fontSize(12)
                            .fontColor('#666')
                        }
                        .width('48%')
                        .height(36)
                        .backgroundColor('#f0f0f0')
                        .borderRadius(6)
                        .onClick(() => {
                          this.selectedUnitForEdit = null;
                          this.editUnitName = '';
                          this.editUnitType = 'control';
                          this.editUnitStatus = '';
                        })
                        .margin({ right: '4%' })

                        Button() {
                          Text('保存')
                            .fontSize(12)
                            .fontWeight(FontWeight.Medium)
                            .fontColor('#ffffff')
                        }
                        .width('48%')
                        .height(36)
                        .backgroundColor('#28a745')
                        .borderRadius(6)
                        .onClick(() => {
                          this.updateDeviceUnit();
                        })
                      }
                      .width('100%')
                    }
                    .width('100%')
                    .padding(12)
                    .backgroundColor('#e3f2fd')
                    .borderRadius(8)
                    .margin({ bottom: 10 })
                  }
                }
                .width('100%')
              }, (unit: DeviceUnit) => unit.id)
            }
          }
          .width('100%')
        }
        .width('100%')
        .layoutWeight(1)
        // 拖拽排序期间仅禁用触摸滚动（不改 scrollable，避免滚动位置被重置）
        .enableScrollInteraction(!this.isReorderDragging)
        .scrollBar(BarState.Auto)
      } else {
        Column() {
          Text('请选择设备组')
            .fontSize(14)
            .fontColor('#999')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('45%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder DeviceGroupManagerContent() {
    Column() {
      // 添加/编辑设备组表单
      Text(this.selectedGroupForEdit ? '编辑设备组' : '添加设备组')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 15 })

      TextInput({
        text: this.newGroupName,
        placeholder: '设备组名称（英文）'
      })
      .placeholderColor('#999')
      .padding({ left: 15, right: 15 })
      .height(45)
      .width('100%')
      .backgroundColor('#f5f5f5')
      .borderRadius(8)
      .onChange((value: string) => {
        this.newGroupName = value;
      })
      .margin({ bottom: 10 })

      TextInput({
        text: this.newGroupDisplayName,
        placeholder: '显示名称（中文）'
      })
      .placeholderColor('#999')
      .padding({ left: 15, right: 15 })
      .height(45)
      .width('100%')
      .backgroundColor('#f5f5f5')
      .borderRadius(8)
      .onChange((value: string) => {
        this.newGroupDisplayName = value;
      })
      .margin({ bottom: 10 })

      TextInput({
        text: this.newGroupLocation,
        placeholder: '位置（可选）'
      })
      .placeholderColor('#999')
      .padding({ left: 15, right: 15 })
      .height(45)
      .width('100%')
      .backgroundColor('#f5f5f5')
      .borderRadius(8)
      .onChange((value: string) => {
        this.newGroupLocation = value;
      })
      .margin({ bottom: 10 })

      // 低功耗设备勾选
      Row() {
        Checkbox()
          .select(this.newGroupLowPower)
          .onChange((checked: boolean) => {
            this.newGroupLowPower = checked;
          })
          .margin({ right: 8 })
        Text('低功耗设备（DeepSleep，控制指令使用retained发布）')
          .fontSize(13)
          .fontColor('#666')
      }
      .width('100%')
      .margin({ bottom: 15 })

      // 根据编辑模式显示不同的按钮
      if (this.selectedGroupForEdit) {
        Row() {
          Button() {
            Text('保存修改')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor('#ffffff')
          }
          .width('48%')
          .height(45)
          .backgroundColor('#0066cc')
          .borderRadius(8)
          .onClick(() => {
            this.updateDeviceGroup();
          })

          Button() {
            Text('取消')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor('#666')
          }
          .width('48%')
          .height(45)
          .backgroundColor('#f5f5f5')
          .borderRadius(8)
          .onClick(() => {
            this.selectedGroupForEdit = null;
            this.newGroupName = '';
            this.newGroupDisplayName = '';
            this.newGroupLocation = '';
            this.newGroupLowPower = false;
          })
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .margin({ bottom: 20 })
      } else {
        Button() {
          Text('添加')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#ffffff')
        }
        .width('100%')
        .height(45)
        .backgroundColor('#0066cc')
        .borderRadius(8)
        .onClick(() => {
          this.createNewDeviceGroup();
        })
        .margin({ bottom: 20 })
      }

      Divider()
        .strokeWidth(1)
        .color('#f0f0f0')
        .margin({ bottom: 15 })

      // 设备组列表
      Text('设备组列表')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 15 })

      if (this.indexData.deviceGroups.length === 0) {
        Text('暂无设备组')
          .fontSize(14)
          .fontColor('#999')
          .margin({ top: 20 })
      } else {
        Column() {
          LazyForEach(this.deviceGroupsDataSource, (item: DeviceGroup) => {
            Row() {
              Column() {
                Text(item.displayName || item.groupName)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                if (item.location) {
                  Text(`📍 ${item.location}`)
                    .fontSize(12)
                    .fontColor('#666')
                }
                Text(`单元数: ${this.getVisibleUnitCount(item.units)}`)
                  .fontSize(12)
                  .fontColor('#666')
                if (item.lowPower === true) {
                  Text('🔋 低功耗设备')
                    .fontSize(12)
                    .fontColor('#e67700')
                    .margin({ top: 2 })
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Row() {
                Button() {
                  Text('编辑')
                    .fontSize(12)
                    .fontColor('#0066cc')
                }
                .width(50)
                .height(30)
                .backgroundColor('#f0f0f0')
                .borderRadius(4)
                .onClick(() => {
                  this.selectedGroupForEdit = item;
                  this.newGroupName = item.groupName;
                  this.newGroupDisplayName = item.displayName || '';
                  this.newGroupLocation = item.location || '';
                  this.newGroupLowPower = item.lowPower === true;
                })
                .margin({ right: 5 })

                Button() {
                  Text('删除')
                    .fontSize(12)
                    .fontColor('#dc3545')
                }
                .width(50)
                .height(30)
                .backgroundColor('#f0f0f0')
                .borderRadius(4)
                .onClick(() => {
                  this.deleteDeviceGroup(item.groupName);
                })
              }
            }
            .width('100%')
            .padding({ top: 10, bottom: 10, left: 10, right: 10 })
            .backgroundColor('#f8f9fa')
            .borderRadius(8)
            .margin({ bottom: 10 })
            .translate({ y: this.dragGroupKey === item.groupName ? this.dragGroupOffsetY : 0 })
            .scale(this.dragGroupKey === item.groupName ? { x: 1.03, y: 1.03 } : { x: 1, y: 1 })
            .zIndex(this.dragGroupKey === item.groupName ? 10 : 0)
            .gesture(GestureGroup(GestureMode.Sequence,
              LongPressGesture({ duration: 300 })
                .onAction(() => {
                  this.startGroupDrag(item.groupName);
                })
                .onActionEnd(() => {
                  this.endGroupDrag(item.groupName);
                }),
              PanGesture({ direction: PanDirection.Vertical, distance: 5 })
                .onActionUpdate((event: GestureEvent) => {
                  this.handleGroupDragUpdate(item.groupName, event.offsetY);
                })
                .onActionEnd(() => {
                  this.endGroupDrag(item.groupName);
                })
            ))
          }, (item: DeviceGroup) => `${item.id}-${item.lowPower === true}`)
        }
        .width('100%')
      }
    }
    .width('100%')
  }

  @Builder DeviceUnitManagerContent() {
    Column() {
      if (this.indexData.deviceGroups.length === 0) {
        Text('请先创建设备组')
          .fontSize(14)
          .fontColor('#999')
          .margin({ top: 50 })
      } else {
        // 选择设备组
        Text('选择设备组')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .margin({ bottom: 10 })

        Column() {
          LazyForEach(this.deviceGroupsDataSource, (item: DeviceGroup) => {
            Row() {
              Text(item.displayName || item.groupName)
                .fontSize(14)
                .layoutWeight(1)
              Text(`(${this.getVisibleUnitCount(item.units)}个单元)`)
                .fontSize(12)
                .fontColor('#666')
            }
            .width('100%')
            .padding({ top: 12, bottom: 12, left: 15 })
            .backgroundColor(this.selectedGroupForEdit?.groupName === item.groupName ? '#e3f2fd' : '#f8f9fa')
            .borderRadius(8)
            .onClick(() => {
              this.selectedGroupForEdit = item;
            })
            .margin({ bottom: 8 })
          }, (item: DeviceGroup) => item.id)
        }
        .width('100%')
        .margin({ bottom: 20 })

        if (this.selectedGroupForEdit) {
          // 添加设备单元表单
          Text(`添加设备单元 - ${this.selectedGroupForEdit.displayName}`)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 15 })

          TextInput({
            text: this.newUnitName,
            placeholder: '设备单元名称'
          })
          .placeholderColor('#999')
          .padding({ left: 15, right: 15 })
          .height(45)
          .width('100%')
          .backgroundColor('#f5f5f5')
          .borderRadius(8)
          .onChange((value: string) => {
            this.newUnitName = value;
          })
          .margin({ bottom: 10 })

          Row() {
            Text('类型:')
              .fontSize(14)
              .fontColor('#666')
              .margin({ right: 10 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(['control', 'state', 'text', 'data'], (type: string) => {
                Button() {
                  Text(type)
                    .fontSize(12)
                    .fontColor(this.newUnitType === type ? '#ffffff' : '#666')
                }
                .width(60)
                .height(32)
                .backgroundColor(this.newUnitType === type ? '#0066cc' : '#f0f0f0')
                .borderRadius(4)
                .onClick(() => {
                  this.newUnitType = type as 'control' | 'state' | 'text' | 'data';
                })
                .margin({ right: 8 })
              }, (type: string) => type)
            }
            .layoutWeight(1)
          }
          .width('100%')
          .margin({ bottom: 15 })

          // 手动/自动模式切换（V12）：仅 control 类型显示
          this.NewUnitModeCapableSection()

          Button() {
            Text('添加')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor('#ffffff')
          }
          .width('100%')
          .height(45)
          .backgroundColor('#0066cc')
          .borderRadius(8)
          .onClick(() => {
            this.addDeviceUnit();
          })
          .margin({ bottom: 20 })

          Divider()
            .strokeWidth(1)
            .color('#f0f0f0')
            .margin({ bottom: 15 })

          // 设备单元列表
          Text('设备单元列表')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .margin({ bottom: 15 })

          if (this.getManageableUnits(this.selectedGroupForEdit.units).length === 0) {
            Text('暂无设备单元')
              .fontSize(14)
              .fontColor('#999')
              .margin({ top: 20 })
          } else {
            Column() {
              ForEach(this.getManageableUnits(this.selectedGroupForEdit.units), (unit: DeviceUnit) => {
                Row() {
                  Column() {
                    Text(unit.name)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                    Text(`类型: ${unit.type} | 状态: ${unit.status}`)
                      .fontSize(12)
                      .fontColor('#666')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Row() {
                    Button() {
                      Text('编辑')
                        .fontSize(12)
                        .fontColor('#0066cc')
                    }
                    .width(50)
                    .height(30)
                    .backgroundColor('#f0f0f0')
                    .borderRadius(4)
                    .onClick(() => {
                      this.selectedUnitForEdit = unit;
                      this.editUnitName = unit.name;
                      this.editUnitType = this.toBusinessUnitType(unit.type);
                      this.editUnitStatus = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
                      this.editUnitValue = '';
                      this.editUnitIcon = unit.customIcon || ''; // 初始化图标
                      // 预填手动/自动模式切换持久标志（V12 modeCapable）
                      this.editUnitModeCapable = unit.modeCapable;
                      this.editUnitModeManual = unit.modeManual;
                    })
                    .margin({ right: 5 })

                    Button() {
                      Text('删除')
                        .fontSize(12)
                        .fontColor('#dc3545')
                    }
                    .width(50)
                    .height(30)
                    .backgroundColor('#f0f0f0')
                    .borderRadius(4)
                    .onClick(() => {
                      this.deleteDeviceUnit(this.selectedGroupForEdit!.groupName, unit.id);
                    })
                  }
                }
                .width('100%')
                .padding({ top: 10, bottom: 10, left: 10, right: 10 })
                .backgroundColor('#f8f9fa')
                .borderRadius(8)
                .margin({ bottom: 10 })
                .translate({ y: this.dragUnitMgrKey === unit.id ? this.dragUnitMgrOffsetY : 0 })
                .scale(this.dragUnitMgrKey === unit.id ? { x: 1.03, y: 1.03 } : { x: 1, y: 1 })
                .zIndex(this.dragUnitMgrKey === unit.id ? 10 : 0)
                .gesture(GestureGroup(GestureMode.Sequence,
                  LongPressGesture({ duration: 300 })
                    .onAction(() => {
                      this.startUnitMgrDrag(unit.id);
                    })
                    .onActionEnd(() => {
                      this.endUnitMgrDrag(unit.id);
                    }),
                  PanGesture({ direction: PanDirection.Vertical, distance: 5 })
                    .onActionUpdate((event: GestureEvent) => {
                      this.handleUnitMgrDragUpdate(unit.id, event.offsetY);
                    })
                    .onActionEnd(() => {
                      this.endUnitMgrDrag(unit.id);
                    })
                ))
              }, (unit: DeviceUnit) => unit.id)
            }
            .width('100%')
          }

          // 编辑设备单元表单
          if (this.selectedUnitForEdit) {
            Divider()
              .strokeWidth(1)
              .color('#f0f0f0')
              .margin({ top: 20, bottom: 15 })

            Text(`编辑设备单元 - ${this.selectedUnitForEdit.name}`)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .margin({ bottom: 15 })

            TextInput({
              text: this.editUnitName,
              placeholder: '设备单元名称'
            })
            .placeholderColor('#999')
            .padding({ left: 15, right: 15 })
            .height(45)
            .width('100%')
            .backgroundColor('#f5f5f5')
            .borderRadius(8)
            .onChange((value: string) => {
              this.editUnitName = value;
            })
            .margin({ bottom: 10 })

            Row() {
              Text('类型:')
                .fontSize(14)
                .fontColor('#666')
                .margin({ right: 10 })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(['control', 'state', 'text', 'data'], (type: string) => {
                  Button() {
                    Text(type)
                      .fontSize(12)
                      .fontColor(this.editUnitType === type ? '#ffffff' : '#666')
                  }
                  .width(60)
                  .height(32)
                  .backgroundColor(this.editUnitType === type ? '#0066cc' : '#f0f0f0')
                  .borderRadius(4)
                  .onClick(() => {
                    this.editUnitType = type as 'control' | 'state' | 'text' | 'data';
                  })
                  .margin({ right: 8 })
                }, (type: string) => type)
              }
              .layoutWeight(1)
            }
            .width('100%')
            .margin({ bottom: 10 })

            TextInput({
              text: this.editUnitStatus,
              placeholder: '状态/数值'
            })
            .placeholderColor('#999')
            .padding({ left: 15, right: 15 })
            .height(45)
            .width('100%')
            .backgroundColor('#f5f5f5')
            .borderRadius(8)
            .onChange((value: string) => {
              this.editUnitStatus = value;
            })
            .margin({ bottom: 15 })

            // 手动/自动模式切换（V12）：仅 control 类型显示
            this.EditUnitModeCapableSection()

            // 图标选择
            Text('设备单元图标')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .margin({ bottom: 10 })

            Row() {
              // 显示当前选中的图标
              if (this.editUnitIcon) {
                Text(this.editUnitIcon)
                  .fontSize(32)
                  .margin({ right: 10 })
              }

              Button(this.editUnitIcon ? '更换图标' : '选择图标')
                .fontSize(14)
                .fontColor('#ffffff')
                .backgroundColor('#0066cc')
                .borderRadius(8)
                .height(40)
                .layoutWeight(1)
                .onClick(() => {
                  this.showIconSelectorDialog = true;
                })
            }
            .width('100%')
            .margin({ bottom: 15 })

            Row() {
              Button() {
                Text('取消')
                  .fontSize(14)
                  .fontColor('#666')
              }
              .width('45%')
              .height(40)
              .backgroundColor('#f0f0f0')
              .borderRadius(8)
              .onClick(() => {
                this.selectedUnitForEdit = null;
                this.editUnitName = '';
                this.editUnitType = 'control';
                this.editUnitStatus = '';
                this.editUnitModeCapable = false;
                this.editUnitModeManual = false;
              })
              .margin({ right: '5%' })

              Button() {
                Text('保存')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#ffffff')
              }
              .width('45%')
              .height(40)
              .backgroundColor('#0066cc')
              .borderRadius(8)
              .onClick(() => {
                this.updateDeviceUnit();
              })
            }
            .width('100%')
          }
        }
      }
    }
    .width('100%')
  }

  private resetDeviceManagerForm(): void {
    this.newGroupName = '';
    this.newGroupDisplayName = '';
    this.newGroupLocation = '';
    this.newGroupLowPower = false;
    this.selectedGroupForEdit = null;
    this.newUnitName = '';
    this.newUnitType = 'control';
    this.selectedUnitForEdit = null;
    this.editUnitName = '';
    this.editUnitType = 'control';
    this.editUnitStatus = '';
    this.editUnitValue = '';
    this.newUnitModeCapable = false;
    this.newUnitModeManual = false;
    this.editUnitModeCapable = false;
    this.editUnitModeManual = false;
  }

  private async createNewDeviceGroup(): Promise<void> {
    if (!this.newGroupName.trim()) {
      this.showToastMessage('请输入设备组名称');
      return;
    }
    if (!this.newGroupDisplayName.trim()) {
      this.showToastMessage('请输入显示名称');
      return;
    }

    try {
      const response = await ApiService.getInstance().createDeviceGroup(
        this.newGroupName.trim(),
        this.newGroupDisplayName.trim(),
        this.newGroupLocation.trim(),
        [],
        this.newGroupLowPower
      );

      if (response.success) {
        this.showToastMessage('创建设备组成功，请添加设备单元');
        // 构造设备组对象
        const newGroup = new DeviceGroup();
        newGroup.groupName = this.newGroupName.trim();
        newGroup.displayName = this.newGroupDisplayName.trim();
        newGroup.location = this.newGroupLocation.trim();
        newGroup.lowPower = this.newGroupLowPower;
        newGroup.units = [];
        newGroup.id = '';
        newGroup.name = this.newGroupName.trim();
        newGroup.icon = '';
        newGroup.hasControlUnit = false;
        newGroup.isOffline = false;
        // 清空设备组表单字段
        this.newGroupName = '';
        this.newGroupDisplayName = '';
        this.newGroupLocation = '';
        this.newGroupLowPower = false;
        // 关闭设备管理对话框
        this.showDeviceManagerDialog = false;
        // 设置要添加设备单元的设备组
        this.selectedGroupForUnit = newGroup;
        // 打开设备单元管理对话框
        this.showDeviceUnitDialog = true;
        // 重新加载设备组列表
        this.loadDeviceGroups();
      } else {
        this.showToastMessage(response.message || '创建设备组失败');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to create device group: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('创建设备组失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  private async updateDeviceGroup(): Promise<void> {
    if (!this.selectedGroupForEdit) {
      this.showToastMessage('请选择要编辑的设备组');
      return;
    }
    if (!this.newGroupName.trim()) {
      this.showToastMessage('请输入设备组名称');
      return;
    }

    // 保存原始数据，用于失败时回滚
    const originalDisplayName = this.selectedGroupForEdit.displayName;
    const originalLocation = this.selectedGroupForEdit.location;
    const originalLowPower = this.selectedGroupForEdit.lowPower;

    // 1. 先本地更新状态（立即触发UI更新）
    const newDisplayName = this.newGroupDisplayName.trim();
    const newLocation = this.newGroupLocation.trim();
    
    // 直接修改 @Trace 属性，立即触发UI更新
    this.selectedGroupForEdit.displayName = newDisplayName;
    this.selectedGroupForEdit.location = newLocation;
    this.selectedGroupForEdit.lowPower = this.newGroupLowPower;
    
    // 找到设备组在数组中的索引并更新数据源
    const groupIndex = this.indexData.deviceGroups.findIndex(
      (group: DeviceGroup) => group.groupName === this.selectedGroupForEdit!.groupName
    );
    
    if (groupIndex !== -1) {
      // 更新数组中的设备组对象
      this.indexData.deviceGroups[groupIndex].displayName = newDisplayName;
      this.indexData.deviceGroups[groupIndex].location = newLocation;
      this.indexData.deviceGroups[groupIndex].lowPower = this.newGroupLowPower;
      
      // 通知数据源更新，立即刷新UI
      this.deviceGroupsDataSource.updateItem(groupIndex, this.indexData.deviceGroups[groupIndex]);
    }

    // 2. 然后发送API请求（异步执行）
    try {
      const response = await ApiService.getInstance().updateDeviceGroup(
        this.selectedGroupForEdit.groupName,
        newDisplayName,
        newLocation,
        this.selectedGroupForEdit.units || [],
        this.newGroupName.trim(),
        this.newGroupLowPower
      );

      if (response.success) {
        this.showToastMessage('更新设备组成功');
        this.resetDeviceManagerForm();
        // 不需要重新加载所有数据，因为本地已经更新了
      } else {
        // 3. 如果API失败，回滚状态
        this.selectedGroupForEdit.displayName = originalDisplayName;
        this.selectedGroupForEdit.location = originalLocation;
        this.selectedGroupForEdit.lowPower = originalLowPower;
        
        if (groupIndex !== -1) {
          this.indexData.deviceGroups[groupIndex].displayName = originalDisplayName;
          this.indexData.deviceGroups[groupIndex].location = originalLocation;
          this.indexData.deviceGroups[groupIndex].lowPower = originalLowPower;
          this.deviceGroupsDataSource.updateItem(groupIndex, this.indexData.deviceGroups[groupIndex]);
        }
        
        this.showToastMessage(response.message || '更新设备组失败');
      }
    } catch (error) {
      // 3. 如果API失败，回滚状态
      this.selectedGroupForEdit.displayName = originalDisplayName;
      this.selectedGroupForEdit.location = originalLocation;
      this.selectedGroupForEdit.lowPower = originalLowPower;
      
      if (groupIndex !== -1) {
        this.indexData.deviceGroups[groupIndex].displayName = originalDisplayName;
        this.indexData.deviceGroups[groupIndex].location = originalLocation;
        this.indexData.deviceGroups[groupIndex].lowPower = originalLowPower;
        this.deviceGroupsDataSource.updateItem(groupIndex, this.indexData.deviceGroups[groupIndex]);
      }
      
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to update device group: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('更新设备组失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  private async deleteDeviceGroup(groupName: string): Promise<void> {
    try {
      const response = await ApiService.getInstance().deleteDeviceGroup(groupName);

      if (response.success) {
        this.showToastMessage('删除设备组成功');
        this.loadDeviceGroups();
      } else {
        this.showToastMessage(response.message || '删除设备组失败');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to delete device group: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('删除设备组失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  private async addDeviceUnit(): Promise<void> {
    if (!this.selectedGroupForEdit) {
      this.showToastMessage('请选择设备组');
      return;
    }
    if (!this.newUnitName.trim()) {
      this.showToastMessage('请输入设备单元名称');
      return;
    }

    try {
      // 手动/自动模式切换（V12）：仅 control 单元支持
      const modeCapable = this.newUnitType === 'control' && this.newUnitModeCapable;
      const response = await ApiService.getInstance().addDeviceUnit(
        this.selectedGroupForEdit.groupName,
        this.newUnitName.trim(),
        this.newUnitType,
        this.newUnitStatus || 'OFF',
        this.newUnitIcon,
        modeCapable,
        modeCapable && this.newUnitModeManual
      );

      if (response.success) {
        this.showToastMessage('添加设备单元成功');
        this.newUnitName = '';
        this.newUnitIcon = '';
        this.newUnitModeCapable = false;
        this.newUnitModeManual = false;
        this.loadDeviceGroups();
      } else {
        this.showToastMessage(response.message || '添加设备单元失败');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to add device unit: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('添加设备单元失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  // 在设备单元管理对话框中添加设备单元
  private async addDeviceUnitInDialog(): Promise<void> {
    if (!this.selectedGroupForUnit) {
      this.showToastMessage('设备组信息错误');
      return;
    }
    if (!this.newUnitName.trim()) {
      this.showToastMessage('请输入设备单元名称');
      return;
    }

    try {
      // 手动/自动模式切换（V12）：仅 control 单元支持
      const modeCapable = this.newUnitType === 'control' && this.newUnitModeCapable;
      const response = await ApiService.getInstance().addDeviceUnit(
        this.selectedGroupForUnit.groupName,
        this.newUnitName.trim(),
        this.newUnitType,
        this.newUnitStatus || 'OFF',
        this.newUnitIcon,
        modeCapable,
        modeCapable && this.newUnitModeManual
      );

      if (response.success) {
        this.showToastMessage('添加设备单元成功');
        // 清空表单，但不关闭对话框，以便继续添加
        this.newUnitName = '';
        this.newUnitType = 'control';
        this.newUnitStatus = '';
        this.newUnitIcon = '';
        this.newUnitModeCapable = false;
        this.newUnitModeManual = false;
        // 重新加载设备组列表
        this.loadDeviceGroups();
      } else {
        this.showToastMessage(response.message || '添加设备单元失败');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to add device unit: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('添加设备单元失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  // 获取设备单元类型的显示名称
  private getUnitTypeDisplayName(type: 'control' | 'state' | 'text' | 'data'): string {
    switch (type) {
      case 'control':
        return '控制';
      case 'state':
        return '状态';
      case 'text':
        return '文本';
      case 'data':
        return '数据';
      default:
        return type;
    }
  }

  private async deleteDeviceUnit(groupName: string, unitId: string): Promise<void> {
    try {
      const response = await ApiService.getInstance().deleteDeviceUnit(groupName, unitId);

      if (response.success) {
        this.showToastMessage('删除设备单元成功');
        this.loadDeviceGroups();
      } else {
        this.showToastMessage(response.message || '删除设备单元失败');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to delete device unit: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('删除设备单元失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  private async updateDeviceUnit(): Promise<void> {
    if (!this.selectedUnitForEdit) {
      this.showToastMessage('请选择要编辑的设备单元');
      return;
    }
    if (!this.selectedGroupForEdit) {
      this.showToastMessage('请选择设备组');
      return;
    }
    if (!this.editUnitName.trim()) {
      this.showToastMessage('请输入设备单元名称');
      return;
    }

    try {
      // 手动/自动模式切换（V12）：仅 control 单元支持；false 时服务端清除既有模式字段
      const modeCapable = this.editUnitType === 'control' && this.editUnitModeCapable;
      const response = await ApiService.getInstance().updateDeviceUnit(
        this.selectedGroupForEdit.groupName,
        this.selectedUnitForEdit.id,
        this.editUnitName.trim(),
        this.editUnitType,
        this.editUnitStatus || 'OFF',
        this.editUnitIcon, // 传递图标参数
        modeCapable,
        modeCapable && this.editUnitModeManual
      );

      if (response.success) {
        this.showToastMessage('更新设备单元成功');
        this.selectedUnitForEdit = null;
        this.editUnitName = '';
        this.editUnitType = 'control';
        this.editUnitStatus = '';
        this.editUnitIcon = ''; // 清空图标
        this.editUnitModeCapable = false;
        this.editUnitModeManual = false;
        this.loadDeviceGroups();
      } else {
        this.showToastMessage(response.message || '更新设备单元失败');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to update device unit: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('更新设备单元失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }
  
  @Builder BottomStatusBar() {
    Row() {
      // 设备组数
      Row() {
        Text('设备组数:')
          .fontSize(11)
          .fontColor('#666')
          .margin({ right: 4 })
        Text(`${this.indexData.totalGroups}`)
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor('#333')
      }
      .alignItems(VerticalAlign.Center)
      
      // 在线设备
      Row() {
        Text('在线设备:')
          .fontSize(11)
          .fontColor('#666')
          .margin({ right: 4, left: 10 })
        Text(`${this.indexData.onlineDevices}`)
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor('#333')
      }
      .alignItems(VerticalAlign.Center)
      
      // 控制连接状态
      Row() {
        Text('控制连接:')
          .fontSize(11)
          .fontColor('#666')
          .margin({ right: 4, left: 10 })
        if (this.indexData.isConnected) {
          Text('已连接')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#28a745')
        } else {
          Text('未连接')
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#dc3545')
        }
      }
      .alignItems(VerticalAlign.Center)
      
      // 添加占位元素以推动其他内容靠左
      Text('')
        .layoutWeight(1)
    }
    .width('100%')
    .height(30)
    .padding({ left: 20, right: 20 })
    .backgroundColor('#f8f9fa')
    .justifyContent(FlexAlign.Start)
    .alignItems(VerticalAlign.Center)
  }



  @Builder DeviceCard(group: DeviceGroup) {
    Column() {
      Column() {
        this.DeviceIconAndPowerButton(group)
        this.DeviceInfoSection(group)
      }
    }
    .width('100%')
    //.height(140)
    .margin({ bottom: 15 })
    .backgroundColor('#f5f5f5')
    .borderRadius(16)
    .shadow({
      radius: 4,
      color: '#00000020',
      offsetX: 0,
      offsetY: 2
    })
    .onClick(() => {
      // 检查设备是否支持路由功能
      if (!ApiCompatibilityUtil.isRouterSupported()) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Router not supported on this device');
        this.showToastMessage('当前设备不支持页面跳转');
        return;
      }
      
      try {
        // 使用最新的导航API替代已弃用的pushUrl
        router.pushUrl({
          url: 'pages/DeviceDetail',
          params: { groupName: group.groupName }
        }, router.RouterMode.Single, (err) => {
          if (err) {
            hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to navigate to DeviceDetail: %{public}s', [err.message]);
            this.showToastMessage('页面跳转失败');
          }
        });
      } catch (error) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to navigate to DeviceDetail: %{public}s', [(error as Error).message]);
        this.showToastMessage('页面跳转失败');
      }
    })
  }
  
  // ===== 主页面设备卡片长按拖拽排序 =====

  // 拖拽预览卡片（拖拽过程中跟随手指显示）
  @Builder GroupDragPreview(group: DeviceGroup) {
    Column({ space: 6 }) {
      Text(group.icon || '🏠')
        .fontSize(32)
      Text(group.displayName || group.groupName)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor('#333')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width(120)
    .padding({ top: 12, bottom: 12, left: 10, right: 10 })
    .backgroundColor('#ffffff')
    .borderRadius(16)
    .shadow({
      radius: 12,
      color: '#00000040',
      offsetX: 0,
      offsetY: 4
    })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  // 主网格拖拽释放：重排设备组顺序并持久化到服务端
  private handleGroupDrop(itemIndex: number, insertIndex: number, isSuccess: boolean): void {
    const groups: DeviceGroup[] = this.indexData.deviceGroups;
    if (!isSuccess || itemIndex < 0 || itemIndex >= groups.length
      || insertIndex < 0 || insertIndex >= groups.length || itemIndex === insertIndex) {
      return;
    }
    const newGroups: DeviceGroup[] = [...groups];
    const moved: DeviceGroup = newGroups.splice(itemIndex, 1)[0];
    newGroups.splice(insertIndex, 0, moved);
    this.indexData.deviceGroups = newGroups;
    this.deviceGroupsDataSource.updateData([...newGroups]);
    this.updateDeviceStats();
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Main grid group reordered: %{public}d -> %{public}d',
      [itemIndex, insertIndex]);
    this.persistGroupOrder();
  }

  // 拖拽结束后将当前设备组顺序持久化到服务端 devices.json
  private async persistGroupOrder(): Promise<void> {
    try {
      const order: string[] = this.indexData.deviceGroups.map((group: DeviceGroup): string => group.groupName);
      if (order.length < 2 || order.some((name: string): boolean => !name || name.trim() === '')) {
        return;
      }
      const result: ApiResponse = await ApiService.getInstance().reorderDeviceGroups(order);
      if (!result.success) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Persist group order failed: %{public}s', [result.message || '']);
        this.showToastMessage(`保存设备排序失败: ${result.message || ''}`);
      } else {
        this.showToastMessage('设备组排序已保存');
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Persist group order error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('保存设备排序失败');
    }
  }

  @Builder DeviceIconAndPowerButton(group: DeviceGroup) {
    // 设备图标、电源按钮和低功耗标识
    Stack({ alignContent: Alignment.TopEnd }) {
      Text(group.icon)
        .fontSize(32)
        .width('100%')
        .height('100%')
        .textAlign(TextAlign.Center)
        .align(Alignment.Center)

      if (group.hasControlUnit && !group.isOffline) {
        Button() {
          Text('🔘')
            .fontSize(24)
        }
        .width(36)
        .height(36)
        .backgroundColor('#f5f5f5')
        .borderRadius(18)
        .position({ x: 12, y: 12 })
        .zIndex(10)
        .onClick(() => {
          this.toggleAllUnits(group.groupName);
        })
      }

      // 低功耗设备组：右上角显示"低功耗"标识
      if (group.lowPower === true) {
        Text('🌱 低功耗')
          .fontSize(9)
          .fontWeight(FontWeight.Bold)
          .fontColor('#ffffff')
          .backgroundColor('#20c997d0')
          .borderRadius(9)
          .border({ width: 1, color: '#ffffff60' })
          .padding({ left: 6, right: 6, top: 3, bottom: 3 })
          .margin({ top: 8, right: 8 })
          .zIndex(10)
      }
    }
    .width('100%')
    .height(80)
    .backgroundColor(this.getGroupStatusColor(group))
    .borderRadius(16)
  }
  
  @Builder DeviceInfoSection(group: DeviceGroup) {
    // 设备信息：第一行为名称/位置/离线标识，state 单元值各自整行折行显示在下方
    Column() {
      Row() {
        Row() {
          Text(group.displayName || group.groupName)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)

          if (group.location) {
            Text(`📍 ${group.location}`)
              .fontSize(11)
              .fontColor('#666')
              .margin({ left: 6 })
          }
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Start)

        if (group.isOffline) {
          Text('⚠️ 离线')
            .fontSize(10)
            .fontColor('#dc3545')
        }
      }
      .width('100%')

      // state 单元值折行显示，卡片高度自适应文字长度
      if (!group.isOffline) {
        ForEach(group.units?.filter(u => u.type === 'state') || [], (unit: DeviceUnit) => {
          Text(`${unit.name}: ${this.getStateUnitStatusText(unit)}`)
            .fontSize(10)
            .fontColor('#28a745')
            .fontWeight(FontWeight.Bold)
            .margin({ top: 2 })
        }, (unit: DeviceUnit) => unit.id)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 10, bottom: 10, left: 10 })
  }

  @Builder AiControlPanel() {
    Column() {
      this.AiControlTitle()
      this.AiInputRow()
      this.AiResultDisplay()
    }
    .width('100%')
    .padding({ top: 20, left: 15, right: 15 })
    .backgroundColor('#f5f5f5')
    .margin({ top: 10 })
    .borderRadius(12)
  }
  
  @Builder AiControlTitle() {
    Text('🤖 AI语音文字控制')
      .fontSize(16)
      .fontWeight(FontWeight.Bold)
      .margin({ bottom: 15 })
  }
  
  @Builder AiInputRow() {
    Row() {
      TextInput({
        controller: this.aiTextInputController,
        placeholder: '请输入指令：打开扫地机/关闭风扇...'
      })
      .placeholderColor('#999')
      .padding({ left: 15, right: 15 })
      .height(50)
      .layoutWeight(1)
      .backgroundColor('#ffffff')
      .borderRadius(25)
      .onChange((value: string) => {
        this.indexData.aiInputText = value;
      })

      Button() {
        Text('🎤')
          .fontSize(20)
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .borderWidth(2)
      .borderColor('#6c757d')
      .borderRadius(22)
      .shadow({
        radius: 4,
        color: '#6c757d40',
        offsetX: 0,
        offsetY: 2
      })
      .onClick(() => {
        this.startVoiceInput();
      })
      .margin({ left: 8 })

      Button() {
        Text('发送')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
      }
      .width(60)
      .height(44)
      .backgroundColor('#28a745')
      .borderRadius(22)
      .linearGradient({
        angle: 90,
        colors: [['#4CAF50', 0.0], ['#2E7D32', 1.0]]
      })
      .shadow({
        radius: 6,
        color: '#2E7D3240',
        offsetX: 0,
        offsetY: 3
      })
      .onClick(() => {
        this.sendAiCommand();
      })
      .margin({ left: 8 })
    }
    .width('100%')
    .margin({ bottom: 15 })
  }
  
  @Builder AiResultDisplay() {
    if (this.indexData.aiResult) {
      Text(this.indexData.aiResult)
        .fontSize(14)
        .margin({ top: 5 })
        .padding({ left: 15, right: 15, top: 10, bottom: 10 })
        .backgroundColor('#f8f9fa')
        .borderRadius(8)
        .width('100%')
        .maxLines(5)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }

  // 配置界面输入服务器地址/端口后，防抖探测服务端 .env 认证配置
  private scheduleAuthProbe(serverIp: string, serverPort: string): void {
    if (this.configProbeTimer !== undefined) {
      clearTimeout(this.configProbeTimer);
      this.configProbeTimer = undefined;
    }
    const trimmedIp = serverIp?.trim();
    if (!trimmedIp) {
      this.configProbeStatus = 0;
      this.configEnvUsername = '';
      return;
    }
    this.configProbeStatus = 1;
    const portStr = serverPort?.trim() || '3002';
    const port = parseInt(portStr);
    if (isNaN(port) || port < 1 || port > 65535) {
      return; // 端口尚未输入完整，等待后续输入
    }
    this.configProbeTimer = setTimeout(() => {
      this.configProbeTimer = undefined;
      this.probeServerAuth(trimmedIp, port);
    }, 600);
  }

  // 探测指定服务器的 .env 凭据配置：
  // .env 有凭据且验证通过 → 自动填入认证信息；服务端可达但无凭据 → 提示手动输入；不可达 → 提示检查地址
  private async probeServerAuth(serverIp: string, serverPort: number): Promise<void> {
    const seq: number = ++this.configProbeSeq;
    try {
      const result: AuthConfigResponse = await ApiService.getInstance().probeAuthConfig(serverIp, serverPort);
      if (seq !== this.configProbeSeq) {
        return; // 地址已再次修改，丢弃过期响应
      }
      if (result.autoAuthSuccess && result.token) {
        this.configProbeStatus = 2;
        this.configEnvUsername = result.username || '';
        // 自动填入服务端 .env 认证用户名（配置页与配置弹窗共用探测状态）
        this.indexData.username = this.configEnvUsername;
        this.configUsername = this.configEnvUsername;
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Config probe: server env auto-auth available, username=%{public}s',
          [this.configEnvUsername]);
      } else if (result.code === 200) {
        // 服务端可达但 .env 无凭据或验证未通过，需手动输入账号密码
        this.configProbeStatus = 3;
        this.configEnvUsername = '';
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Config probe: server reachable, manual credentials required');
      } else {
        this.configProbeStatus = 4;
        this.configEnvUsername = '';
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Config probe: server unreachable, code=%{public}d', [result.code || 0]);
      }
    } catch (error) {
      if (seq === this.configProbeSeq) {
        this.configProbeStatus = 4;
        this.configEnvUsername = '';
      }
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Config probe error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
    }
  }

  // 配置保存后走服务端 .env 凭据自动认证并连接（无需本地账号密码）
  private async loginWithAutoAuth(): Promise<void> {
    try {
      const autoAuthResult: AuthConfigResponse = await ApiService.getInstance().checkAuthConfig();
      if (autoAuthResult.autoAuthSuccess && autoAuthResult.token) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Auto auth after config save succeeded');
        this.indexData.username = autoAuthResult.username || this.indexData.username;
        this.isServerConfigured = true;

        // 保存凭据（自动认证路径密码留空），下次启动优先 .env 自动认证
        const credentials: LoginCredentials = {
          serverAddress: this.indexData.serverIp.trim(),
          serverPort: parseInt(this.indexData.serverPort || '3002'),
          username: this.indexData.username,
          password: this.indexData.password
        };
        await this.loginStorage.saveCredentials(credentials);
        this.connectToServer();
        this.showToastMessage('自动登录成功');
        return;
      }
      // 自动认证失败（探测结果过期或服务端 .env 已变更），回退账号密码登录
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Auto auth after config save failed, code=%{public}d',
        [autoAuthResult.code || 0]);
      if (!this.indexData.username || !this.indexData.password) {
        this.showToastMessage('自动认证失败，请输入用户名和密码');
        return;
      }
      this.performLogin();
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Auto auth after config save error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('自动认证失败，请输入用户名和密码');
    }
  }

  private saveServerConfig() {
    // 添加调试日志
    hilog.info(LOG_DOMAIN, LOG_TAG, 'saveServerConfig called with serverIp: %{public}s, serverPort: %{public}s, username: %{public}s', 
      [this.indexData.serverIp, this.indexData.serverPort, this.indexData.username]);
    
    // 检查服务器地址是否为空或只包含空格
    const trimmedServerIp = this.indexData.serverIp?.trim();
    if (!trimmedServerIp) {
      this.showToastMessage('请输入服务端IP地址或域名');
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Server IP is empty or contains only whitespace');
      return;
    }
    
    // 验证服务器地址格式
    // 允许IP地址（如192.168.1.1）、域名（如example.com）或localhost
    const serverAddressRegex = /^([a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$|^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$|^localhost$|^[a-zA-Z0-9\-]+$/;
    
    if (!serverAddressRegex.test(trimmedServerIp)) {
      this.showToastMessage('服务器地址格式不正确，请输入有效的IP地址或域名');
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Server IP format invalid: %{public}s', [trimmedServerIp]);
      return;
    }
    
    // 验证端口号
    const portStr = this.indexData.serverPort || '3002';
    const port = parseInt(portStr);
    if (isNaN(port) || port < 1 || port > 65535) {
      this.showToastMessage('端口号必须在1-65535之间');
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Port number invalid: %{public}s', [portStr]);
      return;
    }
    
    // .env 自动认证可用时无需账号密码；否则必须输入
    if (this.configProbeStatus !== 2) {
      if (!this.indexData.username || !this.indexData.password) {
        this.showToastMessage('请输入用户名和密码');
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Username or password is empty');
        return;
      }
    }
    
    try {
      // 使用trim后的地址
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Setting server address: %{public}s:%{public}d', [trimmedServerIp, port]);
      
      ServerConfig.setServerAddress(trimmedServerIp, port);
      // 同时设置WebSocket配置，使用固定的8090端口（根据后端配置）
      ServerConfig.setWebSocketConfig(8090, '/');
      
      // 记录设置后的URL
      const apiBaseUrl = ServerConfig.getApiBaseUrl();
      hilog.info(LOG_DOMAIN, LOG_TAG, 'API Base URL set to: %{public}s', [apiBaseUrl]);
      hilog.info(LOG_DOMAIN, LOG_TAG, 'ServerConfig.isConfigured() = %{public}s', [ServerConfig.isConfigured().toString()]);
      
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to set server address: %{public}s', [(error as Error).message]);
      this.showToastMessage('保存服务器配置失败: ' + (error as Error).message);
      return;
    }
    
    // .env 有凭据：直接服务端自动认证；否则走账号密码登录
    if (this.configProbeStatus === 2) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Calling auto auth login after server config');
      this.loginWithAutoAuth();
      return;
    }

    // 执行登录
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Calling performLogin after successful server config');
    this.performLogin();
  }

  /**
   * 尝试自动登录
   */
  private async tryAutoLogin(): Promise<void> {
    try {
      // 检查是否有保存的凭据
      const credentials = await this.loginStorage.loadCredentials();
      
      if (credentials) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Found saved credentials, attempting auto-login');
        this.indexData.isAutoLogin = true;
        
        // 填充表单数据
        this.indexData.serverIp = credentials.serverAddress;
        this.indexData.serverPort = credentials.serverPort.toString();
        this.indexData.username = credentials.username;
        this.indexData.password = credentials.password;
        
        // 设置服务器配置
        ServerConfig.setServerAddress(credentials.serverAddress, credentials.serverPort);
        ServerConfig.setWebSocketConfig(8090, '/');

        // 步骤1：检测服务端 .env 凭据自动认证（公开路由，成功则无需本地账号密码登录）
        const autoAuthResult: AuthConfigResponse = await ApiService.getInstance().checkAuthConfig();
        if (autoAuthResult.autoAuthSuccess && autoAuthResult.token) {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Auto auth via server env credentials succeeded');
          this.indexData.username = autoAuthResult.username || credentials.username;
          this.isServerConfigured = true;
          this.connectToServer();
          this.showToastMessage('自动登录成功');
          return;
        }

        // 步骤2：使用本地保存的凭据登录
        const loginOk: boolean = await this.performLogin();
        if (loginOk) {
          return;
        }

        // 步骤3：本地凭据登录失败（保存的服务器地址可能已失效），回退默认服务器 .env 凭据自动认证
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Saved credentials login failed, falling back to default server auto auth');
        const fallbackAuthed: boolean = await this.tryDefaultServerAutoAuth();
        if (fallbackAuthed) {
          return;
        }
      } else {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'No saved credentials found, trying default server auto auth');
        // 步骤1：使用内置默认服务器地址检测 .env 凭据自动认证（全新安装场景）
        const autoAuthed: boolean = await this.tryDefaultServerAutoAuth();
        if (autoAuthed) {
          return;
        }
        // 步骤2：显示登录页
        await this.checkLockStatus();
      }
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Auto-login failed: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
    } finally {
      // 无论自动认证成功（进入主页）还是失败（显示登录页），都结束启动加载态
      this.isStartupLoading = false;
    }
  }

  /**
   * 使用内置默认服务器地址尝试 .env 凭据自动认证（全新安装、无本地数据场景）
   * 成功则直接进入系统；失败则回滚服务器配置，由用户在登录页手动配置
   */
  private async tryDefaultServerAutoAuth(): Promise<boolean> {
    try {
      ServerConfig.setServerAddress(ServerConfig.DEFAULT_SERVER_ADDRESS, ServerConfig.DEFAULT_SERVER_PORT);
      ServerConfig.setWebSocketConfig(8090, '/');
      const autoAuthResult: AuthConfigResponse = await ApiService.getInstance().checkAuthConfig();
      if (autoAuthResult.autoAuthSuccess && autoAuthResult.token) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Auto auth via default server env credentials succeeded');
        this.indexData.serverIp = ServerConfig.DEFAULT_SERVER_ADDRESS;
        this.indexData.serverPort = ServerConfig.DEFAULT_SERVER_PORT.toString();
        this.indexData.username = autoAuthResult.username || '';
        this.indexData.isAutoLogin = true;
        this.isServerConfigured = true;

        // 若之前保存过凭据（服务器地址已失效的场景），将凭据修正为当前可用的默认服务器，
        // 保留原用户名密码，避免下次启动再次对失效地址超时后才回退
        const oldCredentials: LoginCredentials | null = await this.loginStorage.loadCredentials();
        if (oldCredentials) {
          const updatedCredentials: LoginCredentials = {
            serverAddress: ServerConfig.DEFAULT_SERVER_ADDRESS,
            serverPort: ServerConfig.DEFAULT_SERVER_PORT,
            username: this.indexData.username || oldCredentials.username,
            password: oldCredentials.password
          };
          await this.loginStorage.saveCredentials(updatedCredentials);
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Saved credentials updated to default server: %{public}s',
            [ServerConfig.DEFAULT_SERVER_ADDRESS]);
        }

        this.connectToServer();
        this.showToastMessage('自动登录成功');
        return true;
      }
      ServerConfig.reset();
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Default server auto auth failed, showing login page');
    } catch (error) {
      ServerConfig.reset();
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Default server auto auth error: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
    }
    return false;
  }

  /**
   * 执行登录
   * @returns true 表示登录成功已进入主页面；false 表示登录失败
   */
  private async performLogin(): Promise<boolean> {
    // 添加调试日志
    hilog.info(LOG_DOMAIN, LOG_TAG, 'performLogin called with serverIp: %{public}s, username: %{public}s', 
      [this.indexData.serverIp, this.indexData.username]);
    
    // 检查账户是否被锁定
    const isLocked = await this.loginStorage.isAccountLocked();
    if (isLocked) {
      await this.checkLockStatus();
      this.showToastMessage('账户已锁定，请稍后再试');
      return false;
    }
    
    // 验证输入
    const serverIp = this.indexData.serverIp?.trim();
    if (!serverIp || !this.indexData.username || !this.indexData.password) {
      this.showToastMessage('请填写完整登录信息');
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Missing login info: serverIp=%{public}s, username=%{public}s', 
        [serverIp || '(empty)', this.indexData.username || '(empty)']);
      return false;
    }
    
    // 检查服务器是否已配置
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Checking if server is configured...');
    if (!ServerConfig.isConfigured()) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Server not configured! ServerConfig.isConfigured() returned false');
      this.showToastMessage('服务器地址未配置，请先设置服务器地址');
      return false;
    }
    
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Server is configured, proceeding with login');
    
    try {
      // 调用API服务进行登录
      const response = await ApiService.getInstance().login(
        this.indexData.username,
        this.indexData.password
      );
      
      if (response.success) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'Login successful');
        
        // 登录成功，清除失败记录
        await this.loginStorage.clearLoginFailureRecord();
        
        // 保存登录凭据到加密存储
        const credentials: LoginCredentials = {
          serverAddress: this.indexData.serverIp,
          serverPort: parseInt(this.indexData.serverPort || '3002'),
          username: this.indexData.username,
          password: this.indexData.password
        };
        
        await this.loginStorage.saveCredentials(credentials);
        
        // 更新响应式状态以触发UI更新
        this.isServerConfigured = true;
        
        // 连接到服务器加载设备
        this.connectToServer();
        
        this.showToastMessage('登录成功');
        return true;
      } else {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Login failed: %{public}s', [response.message || 'Unknown error']);
        
        // 登录失败，记录失败次数
        const record = await this.loginStorage.recordLoginFailure();
        
        // 更新UI状态
        await this.checkLockStatus();
        
        this.showToastMessage(response.message || '登录失败');
      }
    } catch (error) {
      // 添加详细的错误日志
      if (error instanceof Error) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Login error (Error object): %{public}s', [error.message]);
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Login error stack: %{public}s', [error.stack || 'No stack trace']);
      } else {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Login error (non-Error object): %{public}s', [JSON.stringify(error)]);
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Login error type: %{public}s', [typeof error]);
      }
      
      // 记录失败
      await this.loginStorage.recordLoginFailure();
      await this.checkLockStatus();
      
      // 显示更详细的错误信息
      let errorMessage = '登录失败：';
      if (error instanceof Error) {
        errorMessage += error.message;
      } else if (typeof error === 'object' && error !== null) {
        errorMessage += JSON.stringify(error);
      } else {
        errorMessage += String(error);
      }
      this.showToastMessage(errorMessage);
    }
    return false;
  }

  /**
   * 检查账户锁定状态
   */
  private async checkLockStatus(): Promise<void> {
    const isLocked = await this.loginStorage.isAccountLocked();
    this.indexData.isAccountLocked = isLocked;
    
    if (isLocked) {
      const remainingTime = await this.loginStorage.getRemainingLockTime();
      this.indexData.remainingLockTime = remainingTime;
      this.indexData.remainingAttempts = 0;
    } else {
      const remainingAttempts = await this.loginStorage.getRemainingAttempts();
      this.indexData.remainingAttempts = remainingAttempts;
      this.indexData.remainingLockTime = 0;
    }
  }

  private async connectToServer(): Promise<void> {
    // 1. 加载设备配置（GET /api/config），内部会合并实时状态缓存
    await this.loadDeviceGroups();

    // 2. 合并服务端缓存状态（GET /api/status），使 state 类型单元立即显示真实值而非配置初始值
    await this.mergeDeviceStatus();

    // 3. 初始化WebSocket连接以接收实时状态更新
    this.initWebSocket();

    // 4. 启动30秒配置轮询，保证新增设备组/单元可见
    this.startConfigPolling();
  }

  // 合并服务端缓存状态（GET /api/status），用真实设备值覆盖配置初始值
  private async mergeDeviceStatus(): Promise<void> {
    try {
      const response = await ApiService.getInstance().getDeviceStatus();
      if (!response.success || !response.data) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'mergeDeviceStatus: no status data available');
        return;
      }
      const statusData = response.data;
      hilog.info(LOG_DOMAIN, LOG_TAG,
        `mergeDeviceStatus: mqttConnected=${statusData.mqttConnected}, states=${Object.keys(statusData.states).length}, online=${Object.keys(statusData.online).length}`);

      // 注入实时状态缓存，供详情页/后续配置加载合并使用
      WebSocketService.getInstance().seedCachedStates(statusData.states, statusData.online);

      // 用缓存状态刷新当前设备组
      this.applyLiveStatesToGroups();
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message : 'Unknown error';
      hilog.error(LOG_DOMAIN, LOG_TAG, 'mergeDeviceStatus failed: %{public}s', [errorMessage]);
    }
  }

  // 将实时状态缓存合并进当前设备组并刷新UI（避免配置初始值覆盖实时值）
  private applyLiveStatesToGroups(): void {
    if (this.isReorderDragActive()) {
      return;
    }
    if (this.indexData.deviceGroups.length === 0) {
      return;
    }
    const merged = WebSocketService.getInstance().mergeGroupsLiveStates(this.indexData.deviceGroups);
    if (merged !== this.indexData.deviceGroups) {
      this.indexData.deviceGroups = [...merged];
      this.deviceGroupsDataSource.updateData([...merged]);
      this.updateDeviceStats();
    }
  }

  // 30秒配置轮询定时器ID（-1表示未启动）
  private configPollTimer: number = -1;

  // 30秒配置轮询：与 H5/Android 一致，保证新增设备组/单元可见
  private startConfigPolling(): void {
    this.stopConfigPolling();
    this.configPollTimer = setInterval(() => {
      hilog.debug(LOG_DOMAIN, LOG_TAG, 'Config polling triggered');
      this.loadDeviceGroups(false);
    }, 30000);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Config polling started (30s interval)');
  }

  private stopConfigPolling(): void {
    if (this.configPollTimer !== -1) {
      clearInterval(this.configPollTimer);
      this.configPollTimer = -1;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Config polling stopped');
    }
  }

  private initWebSocket(): void {
    const wsService = WebSocketService.getInstance();
    
    // 设置状态更新回调
    wsService.setCallback((message: StateUpdateMessage) => {
      this.handleStateUpdate(message);
    });
    
    // 设置连接状态回调
    wsService.setConnectionCallback((connected: boolean) => {
      this.indexData.isConnected = connected;
      if (connected) {
        // 连接成功后刷新设备列表，确保断连期间的变更都能同步
        this.loadDeviceGroups();
        this.showToastMessage('WebSocket已连接');
      } else {
        this.showToastMessage('WebSocket连接断开，正在尝试重连...');
      }
    });
    
    // 建立连接
    wsService.connect();
  }

  private handleStateUpdate(message: StateUpdateMessage): void {
    // 拖动排序进行中跳过整体重建，避免打乱正在拖动的列表
    if (this.isReorderDragActive()) {
      return;
    }
    hilog.info(LOG_DOMAIN, LOG_TAG, `Handling state update for unit: ${message.device.unit}, state: ${message.state}`);
    
    // 获取更新后的设备组数组（确保创建新引用）
    const updatedGroups = WebSocketService.getInstance().updateDeviceGroupState(
      this.indexData.deviceGroups,
      message
    );
    
    // 确保创建完全新的数组引用以触发V2装饰器检测
    this.indexData.deviceGroups = [...updatedGroups];
    
    // 强制更新数据源 - 使用新的数组引用
    this.deviceGroupsDataSource.updateData([...this.indexData.deviceGroups]);
    
    // 更新统计信息
    this.updateDeviceStats();
    
    hilog.info(LOG_DOMAIN, LOG_TAG, `Updated deviceGroups count: ${this.indexData.deviceGroups.length}`);
  }

  private updateDeviceStats(): void {
    this.indexData.totalGroups = this.indexData.deviceGroups.length;
    this.indexData.onlineDevices = this.indexData.deviceGroups.filter(
      group => !group.isOffline
    ).length;
  }

  private async loadDeviceGroups(showError: boolean = true) {
    // 拖动排序进行中跳过轮询刷新，避免列表被服务端顺序重建打断
    if (this.isReorderDragActive()) {
      return;
    }
    try {
      const response = await ApiService.getInstance().getDevices();
      // 异步请求返回时拖拽可能已开始（30秒轮询竞态）：此时应用数据会重建列表、
      // 销毁正在拖动的手势组件，导致“页面刷新回初始状态、无法拖动”，丢弃本次结果
      if (this.isReorderDragActive()) {
        hilog.debug(LOG_DOMAIN, LOG_TAG, 'Skip applying device config: reorder dragging in progress');
        return;
      }
      if (response.data) {
        this.indexData.deviceGroups = response.data;
      } else {
        this.indexData.deviceGroups = [];
      }
      // 合并实时状态缓存（WebSocket上报 + /api/status），避免配置初始值覆盖已显示的实时值
      this.applyLiveStatesToGroups();
      this.deviceGroupsDataSource.updateData(this.indexData.deviceGroups);
      this.updateDeviceStats();
      this.refreshSelectedGroupAndUnit();
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Successfully loaded devices from API');
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message : 'Unknown error';
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to load devices: %{public}s', [errorMessage]);
      if (!showError) {
        // 轮询等静默场景失败时保留现有数据，不弹提示、不用演示数据覆盖
        return;
      }
      // 拖拽进行中不用演示数据覆盖正在拖动的列表
      if (this.isReorderDragActive()) {
        return;
      }
      this.showToastMessage(`加载设备失败: ${errorMessage}`);
      
      this.indexData.deviceGroups = [
        this.createDeviceGroup('living_room', 'living_room', '客厅设备', '客厅', '🛋️', true, false, [
          this.createDeviceUnit('living_main_light', '主灯', 'control', 'ON'),
          this.createDeviceUnit('living_fan', '风扇', 'control', 'OFF')
        ]),
        this.createDeviceGroup('bedroom', 'bedroom', '卧室设备', '主卧', '🏠', true, true, [
          this.createDeviceUnit('bedroom_light', '床头灯', 'control', 'OFFLINE')
        ]),
        this.createDeviceGroup('kitchen', 'kitchen', '厨房设备', '厨房', '🔌', true, false, [
          this.createDeviceUnit('kitchen_light', '厨房灯', 'control', 'ON'),
          this.createDeviceUnit('kitchen_extractor', '油烟机', 'control', 'ON')
        ]),
        this.createDeviceGroup('bathroom', 'bathroom', '浴室设备', '客卫', '🛁', false, false, [])
      ];
      this.deviceGroupsDataSource.updateData(this.indexData.deviceGroups);
      this.updateDeviceStats();
      this.refreshSelectedGroupAndUnit();
    }
  }

  // ===== 设备组拖动排序（长按 300ms 进入拖动，落位后持久化到服务端） =====

  // 判断拖拽排序是否进行中；顺带回收被中断（未收到结束事件）残留的拖拽状态，避免刷新被永久阻塞
  private isReorderDragActive(): boolean {
    if (this.dragGroupPersisting || this.dragUnitMgrPersisting) {
      return true;
    }
    if (!this.isReorderDragging) {
      return false;
    }
    if (Date.now() - this.reorderDragStartAt < 20000) {
      return true;
    }
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'Stale reorder drag state detected, auto recovering');
    this.isReorderDragging = false;
    this.dragGroupKey = '';
    this.dragGroupOffsetY = 0;
    this.dragGroupAccumShift = 0;
    this.dragUnitMgrKey = '';
    this.dragUnitMgrOffsetY = 0;
    this.dragUnitMgrAccumShift = 0;
    return false;
  }

  // 长按成功，进入拖动态
  private startGroupDrag(groupName: string): void {
    if (this.isReorderDragging || this.dragGroupPersisting) {
      return;
    }
    const cur = this.indexData.deviceGroups.findIndex((g: DeviceGroup): boolean => g.groupName === groupName);
    if (cur < 0) {
      return;
    }
    this.isReorderDragging = true;
    this.reorderDragStartAt = Date.now();
    this.dragGroupKey = groupName;
    this.dragGroupOffsetY = 0;
    this.dragGroupAccumShift = 0;
    this.dragGroupOriginalOrder = this.indexData.deviceGroups.map((g: DeviceGroup): string => g.groupName);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Group drag started: %{public}s', [groupName]);
  }

  // 拖动中：被拖卡片越过相邻卡片中点时交换位置（偏移补偿保持卡片跟随手指）
  private handleGroupDragUpdate(groupName: string, offsetY: number): void {
    if (!this.isReorderDragging || this.dragGroupKey !== groupName) {
      return;
    }
    const groups = this.indexData.deviceGroups;
    const slot = this.groupCardSlotHeight;
    let cur = groups.findIndex((g: DeviceGroup): boolean => g.groupName === groupName);
    if (cur < 0) {
      return;
    }
    let translate = offsetY - this.dragGroupAccumShift * slot;
    while (translate > slot / 2 && cur < groups.length - 1) {
      const item = groups[cur];
      groups.splice(cur, 1);
      groups.splice(cur + 1, 0, item);
      this.deviceGroupsDataSource.moveData(cur, cur + 1);
      cur += 1;
      this.dragGroupAccumShift += 1;
      translate = offsetY - this.dragGroupAccumShift * slot;
    }
    while (translate < -slot / 2 && cur > 0) {
      const item = groups[cur];
      groups.splice(cur, 1);
      groups.splice(cur - 1, 0, item);
      this.deviceGroupsDataSource.moveData(cur, cur - 1);
      cur -= 1;
      this.dragGroupAccumShift -= 1;
      translate = offsetY - this.dragGroupAccumShift * slot;
    }
    this.dragGroupOffsetY = translate;
  }

  // 拖动结束：将新顺序持久化到服务端 devices.json
  private async endGroupDrag(groupName: string): Promise<void> {
    if (!this.isReorderDragging || this.dragGroupPersisting) {
      return;
    }
    const order = this.indexData.deviceGroups.map((g: DeviceGroup): string => g.groupName);
    const orderChanged = order.join(',') !== this.dragGroupOriginalOrder.join(',');
    this.dragGroupKey = '';
    this.dragGroupOffsetY = 0;
    if (!orderChanged) {
      this.isReorderDragging = false;
      return;
    }
    this.dragGroupPersisting = true;
    try {
      await ApiService.getInstance().reorderDeviceGroups(order);
      this.showToastMessage('设备组排序已保存');
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Group reorder saved: %{public}s', [order.join(',')]);
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message : 'Unknown error';
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Group reorder failed: %{public}s', [errorMessage]);
      this.showToastMessage('设备组排序保存失败，已恢复原顺序');
      // 先解除拖动态和持久化标记再回滚，否则 loadDeviceGroups 会被拖动守卫拦截
      this.isReorderDragging = false;
      this.dragGroupPersisting = false;
      await this.loadDeviceGroups(false);
    } finally {
      this.dragGroupPersisting = false;
      this.isReorderDragging = false;
    }
  }

  private refreshSelectedGroupAndUnit(): void {
    if (this.selectedGroupForEdit) {
      const updatedGroup = this.indexData.deviceGroups.find(
        g => g.groupName === this.selectedGroupForEdit!.groupName
      );
      if (updatedGroup) {
        this.selectedGroupForEdit = updatedGroup;
        if (this.selectedUnitForEdit) {
          const updatedUnit = updatedGroup.units?.find(
            u => u.id === this.selectedUnitForEdit!.id
          );
          this.selectedUnitForEdit = updatedUnit || null;
        }
      } else {
        this.selectedGroupForEdit = null;
        this.selectedUnitForEdit = null;
      }
    }
  }

  // ===== 设备管理弹窗右栏单元拖动排序（长按 300ms 进入拖动，落位后持久化到服务端） =====

  // 长按成功，进入拖动态
  private startUnitMgrDrag(unitId: string): void {
    if (this.isReorderDragging || this.dragUnitMgrPersisting) {
      return;
    }
    const group = this.selectedGroupForEdit;
    if (!group) {
      return;
    }
    const manageable = this.getManageableUnits(group.units);
    if (manageable.findIndex((u: DeviceUnit): boolean => u.id === unitId) < 0) {
      return;
    }
    this.isReorderDragging = true;
    this.reorderDragStartAt = Date.now();
    this.dragUnitMgrKey = unitId;
    this.dragUnitMgrOffsetY = 0;
    this.dragUnitMgrAccumShift = 0;
    this.dragUnitMgrOriginalOrder = manageable.map((u: DeviceUnit): string => u.id);
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Unit manager drag started: %{public}s', [unitId]);
  }

  // 拖动中：被拖单元行越过相邻行中点时交换位置（改写组内 units 数组，@Trace 感知后 ForEach 自动重排）
  private handleUnitMgrDragUpdate(unitId: string, offsetY: number): void {
    if (!this.isReorderDragging || this.dragUnitMgrKey !== unitId) {
      return;
    }
    const group = this.selectedGroupForEdit;
    if (!group || !group.units) {
      return;
    }
    const manageable = this.getManageableUnits(group.units);
    const slot = this.unitMgrCardSlotHeight;
    let cur = manageable.findIndex((u: DeviceUnit): boolean => u.id === unitId);
    if (cur < 0) {
      return;
    }
    let translate = offsetY - this.dragUnitMgrAccumShift * slot;
    while (translate > slot / 2 && cur < manageable.length - 1) {
      this.swapUnitsInGroup(group, manageable[cur], manageable[cur + 1]);
      cur += 1;
      this.dragUnitMgrAccumShift += 1;
      translate = offsetY - this.dragUnitMgrAccumShift * slot;
    }
    while (translate < -slot / 2 && cur > 0) {
      this.swapUnitsInGroup(group, manageable[cur], manageable[cur - 1]);
      cur -= 1;
      this.dragUnitMgrAccumShift -= 1;
      translate = offsetY - this.dragUnitMgrAccumShift * slot;
    }
    this.dragUnitMgrOffsetY = translate;
  }

  // 在组内 units 数组中交换两个单元的先后位置（splice 触发 @Trace 感知；心跳单元相对顺序不受影响）
  private swapUnitsInGroup(group: DeviceGroup, unitA: DeviceUnit, unitB: DeviceUnit): void {
    const idxA = group.units.indexOf(unitA);
    const idxB = group.units.indexOf(unitB);
    if (idxA < 0 || idxB < 0 || idxA === idxB) {
      return;
    }
    const low = Math.min(idxA, idxB);
    const high = Math.max(idxA, idxB);
    const itemHigh = group.units.splice(high, 1)[0];
    group.units.splice(low, 0, itemHigh);
  }

  // 拖动结束：将新顺序持久化到服务端 devices.json（可见单元新序 + 隐藏心跳单元追加，与 DeviceDetail 一致）
  private async endUnitMgrDrag(unitId: string): Promise<void> {
    if (!this.isReorderDragging || this.dragUnitMgrPersisting) {
      return;
    }
    const group = this.selectedGroupForEdit;
    if (!group) {
      this.isReorderDragging = false;
      return;
    }
    const newOrder = this.getManageableUnits(group.units).map((u: DeviceUnit): string => u.id);
    const orderChanged = newOrder.join(',') !== this.dragUnitMgrOriginalOrder.join(',');
    this.dragUnitMgrKey = '';
    this.dragUnitMgrOffsetY = 0;
    if (!orderChanged) {
      this.isReorderDragging = false;
      return;
    }
    // 服务端要求全覆盖：可见单元新顺序 + 隐藏单元（心跳）按原序追加
    const hiddenIds = group.units
      .filter((u: DeviceUnit): boolean => u.type === 'heartbeat')
      .map((u: DeviceUnit): string => u.id);
    const fullOrder = newOrder.concat(hiddenIds);
    this.dragUnitMgrPersisting = true;
    try {
      const result: ApiResponse = await ApiService.getInstance().reorderDeviceUnits(group.groupName, fullOrder);
      if (!result.success) {
        throw new Error(result.message || '服务端返回失败');
      }
      this.showToastMessage('设备单元排序已保存');
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Unit manager reorder saved: %{public}s', [fullOrder.join(',')]);
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message : 'Unknown error';
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Unit manager reorder failed: %{public}s', [errorMessage]);
      this.showToastMessage('设备单元排序保存失败，已恢复原顺序');
      // 先解除拖动态和持久化标记再回滚，否则 loadDeviceGroups 会被拖动守卫拦截
      this.isReorderDragging = false;
      this.dragUnitMgrPersisting = false;
      await this.loadDeviceGroups(false);
      return;
    } finally {
      this.dragUnitMgrPersisting = false;
      this.isReorderDragging = false;
    }
  }

  // Helper methods to create DeviceGroup and DeviceUnit instances
   private createDeviceGroup(id: string, name: string, displayName: string, location: string, icon: string, 
                            hasControlUnit: boolean, isOffline: boolean, units: DeviceUnit[]): DeviceGroup {
     const group = new DeviceGroup();
     group.id = id;
     group.name = name;
     group.groupName = name;
     group.displayName = displayName;
     group.location = location;
     group.icon = icon;
     group.hasControlUnit = hasControlUnit;
     group.isOffline = isOffline;
     group.units = units;
     return group;
   }

   private createDeviceUnit(id: string, name: string, type: 'control' | 'state' | 'text' | 'data', status: string | number | boolean): DeviceUnit {
     const unit = new DeviceUnit();
     unit.id = id;
     unit.name = name;
     unit.type = type;
     unit.status = status;
     return unit;
   }

  // state 单元状态值的显示文本（对象类型归一化为 JSON 字符串，避免 [object Object]）
  private getStateUnitStatusText(unit: DeviceUnit): string {
    return typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
  }

  // 可见单元数（统计口径排除心跳单元：心跳为服务端内部离线信号源，不作为业务单元展示）
  private getVisibleUnitCount(units?: DeviceUnit[]): number {
    if (!units) {
      return 0;
    }
    return units.filter((unit: DeviceUnit): boolean => unit.type !== 'heartbeat').length;
  }

  // 可管理单元列表（设备管理弹窗用：排除心跳单元——服务端统一管理，不允许编辑/删除）
  private getManageableUnits(units?: DeviceUnit[]): DeviceUnit[] {
    if (!units) {
      return [];
    }
    return units.filter((unit: DeviceUnit): boolean => unit.type !== 'heartbeat');
  }

  // 表单用业务单元类型（管理列表已过滤心跳单元，此处仅做类型收窄）
  private toBusinessUnitType(type: 'control' | 'state' | 'text' | 'data' | 'heartbeat'): 'control' | 'state' | 'text' | 'data' {
    if (type === 'state' || type === 'text' || type === 'data') {
      return type;
    }
    return 'control';
  }

  private getGroupStatusColor(group: DeviceGroup): ResourceColor {
    // 获取所有control类型的单元
    const controlUnits = group.units?.filter(unit => unit.type === 'control') || [];
    
    // 添加详细日志显示所有单元的类型和状态
    hilog.info(LOG_DOMAIN, LOG_TAG, 
      `getGroupStatusColor: ${group.id}, all units: ${group.units?.map(u => `${u.id}:${u.type}:${u.status}`).join(', ')}`);
    hilog.info(LOG_DOMAIN, LOG_TAG, 
      `  control units: ${controlUnits.map(u => `${u.id}:${u.type}:${u.status}`).join(', ')}`);
    
    // 检查是否有单元处于离线状态（含心跳单元——V12 统一离线信号源，超时后 status 为 OFFLINE）
    const hasOfflineUnit = controlUnits.some(unit => {
      const statusStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      return statusStr === 'OFFLINE';
    }) || (group.units?.some(unit => {
      if (unit.type !== 'heartbeat') {
        return false;
      }
      const statusStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      if (statusStr !== 'OFFLINE') {
        return false;
      }
      // online 标志优先：心跳 OFFLINE 为服务端超时残留，online=true 时视为已恢复在线
      return WebSocketService.getInstance().getCachedUnitOnline(unit.id) !== true;
    }) || false);
    
    // 离线状态为灰色（任何单元离线则整个设备组显示离线）
    if (group.isOffline || hasOfflineUnit) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 
        `getGroupStatusColor: ${group.id} -> #6c757d (offline), units: ${controlUnits.map(u => `${u.id}:${u.status}`).join(', ')}`);
      return '#6c757d'; // 灰色 - 离线
    }
    
    if (controlUnits.length === 0) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 
        `getGroupStatusColor: ${group.id} -> #adb5bd (no control units)`);
      return '#adb5bd'; // 无控制单元，默认灰色
    }
    
    // 统计开启和关闭的单元数量（排除离线单元）
    const onlineControlUnits = controlUnits.filter(unit => {
      const statusStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      return statusStr !== 'OFFLINE';
    });
    const onCount = onlineControlUnits.filter(unit => {
      const statusStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
      return statusStr === 'ON';
    }).length;
    const totalCount = onlineControlUnits.length;
    
    if (totalCount === 0) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 
        `getGroupStatusColor: ${group.id} -> #6c757d (all offline)`);
      return '#6c757d'; // 所有单元都离线，显示灰色
    }
    
    if (onCount === totalCount) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 
        `getGroupStatusColor: ${group.id} -> #28a745 (all ON), onCount=${onCount}, totalCount=${totalCount}`);
      return '#28a745'; // 全部打开 - 绿色
    } else if (onCount > 0) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 
        `getGroupStatusColor: ${group.id} -> #fd7e14 (partial), onCount=${onCount}, totalCount=${totalCount}`);
      return '#fd7e14'; // 部分打开 - 橘黄色
    } else {
      hilog.info(LOG_DOMAIN, LOG_TAG, 
        `getGroupStatusColor: ${group.id} -> #000000 (all OFF), onCount=${onCount}, totalCount=${totalCount}`);
      return '#000000'; // 全部关闭 - 黑色
    }
  }



  private toggleAllUnits(groupName: string) {
    // 实现批量开关设备逻辑
    hilog.info(LOG_DOMAIN, LOG_TAG, 'Toggle all units for group: %{public}s', [groupName]);
    
    // 查找对应的设备组
    const groupIndex = this.indexData.deviceGroups.findIndex(group => group.groupName === groupName);
    if (groupIndex !== -1) {
      // 创建新的设备组副本以触发UI更新
      const updatedGroups = [...this.indexData.deviceGroups];
      const oldGroup = updatedGroups[groupIndex];
      
      // 切换所有控制单元的状态
      if (oldGroup.units && oldGroup.units.length > 0) {
        // 筛选出control类型的单元
        const controlUnits = oldGroup.units.filter(unit => unit.type === 'control');
        
        if (controlUnits.length > 0) {
          // 检查control单元的状态
          const controlUnitsOn = controlUnits.filter(unit => {
            const statusStr = typeof unit.status === 'object' ? JSON.stringify(unit.status) : String(unit.status);
            return statusStr === 'ON';
          });
          
          // 决定新状态：
          // 1. 所有control单元都是ON -> 全部关闭
          // 2. 所有control单元都是OFF -> 全部打开  
          // 3. 部分control单元ON，部分OFF -> 全部打开
          const newStatus = controlUnitsOn.length === controlUnits.length ? 'OFF' : 'ON';
          
          // 创建新的units数组
          const newUnits = oldGroup.units.map(unit => {
            const newUnit = new DeviceUnit();
            newUnit.id = unit.id;
            newUnit.name = unit.name;
            newUnit.type = unit.type;
            newUnit.status = unit.type === 'control' ? newStatus : unit.status;
            newUnit.customIcon = unit.customIcon || '';
            // 重建时保留模式字段（modeCapable 为持久标识，实时状态只写 status）
            newUnit.modeCapable = unit.modeCapable;
            newUnit.modeManual = unit.modeManual;
            newUnit.autoState = unit.autoState;
            newUnit.manualState = unit.manualState;
            return newUnit;
          });
          
          // 创建新的组对象
          const newGroup = new DeviceGroup();
          newGroup.id = oldGroup.id;
          newGroup.name = oldGroup.name;
          newGroup.groupName = oldGroup.groupName;
          newGroup.displayName = oldGroup.displayName;
          newGroup.location = oldGroup.location;
          newGroup.icon = oldGroup.icon;
          newGroup.hasControlUnit = oldGroup.hasControlUnit;
          newGroup.isOffline = oldGroup.isOffline;
          newGroup.units = newUnits;
          
          // 更新组
          updatedGroups[groupIndex] = newGroup;
          
          // 更新设备组列表 - 创建新数组引用以触发UI更新
          this.indexData.deviceGroups = [...updatedGroups];
          
          // 更新数据源
          this.deviceGroupsDataSource.updateData(this.indexData.deviceGroups);
          
          // 更新统计信息
          this.updateDeviceStats();
          
          // 为每个control类型的设备单元发送控制命令
          const controlUnitsToToggle = oldGroup.units.filter(unit => unit.type === 'control');
          if (controlUnitsToToggle.length > 0) {
            // 保存原始状态，用于API调用失败时回滚
            const originalUnits = [...oldGroup.units];
            
            // 批量发送控制命令
            const controlPromises = controlUnitsToToggle.map(unit => {
              return ApiService.getInstance().controlUnit(groupName, unit.id, newStatus)
                .then((response: ApiResponse) => {
                  hilog.info(LOG_DOMAIN, LOG_TAG, 'Successfully controlled unit: %{public}s, command: %{public}s', [unit.id, newStatus]);
                  return { success: true, unitId: unit.id } as ControlResult;
                })
                .catch((error: Error) => {
                  hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to control unit %{public}s: %{public}s', [unit.id, error.message]);
                  return { success: false, unitId: unit.id, error } as ControlResult;
                });
            });
            
            // 等待所有控制命令完成
            Promise.all(controlPromises)
              .then(results => {
                const failedUnits = results.filter(r => !r.success);
                if (failedUnits.length > 0) {
                  // 如果有失败的API调用，回滚UI状态
                  hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to control %{public}d units', [failedUnits.length]);
                  
                  // 恢复原始状态
                  const restoredGroups = [...this.indexData.deviceGroups];
                  const restoredGroupIndex = restoredGroups.findIndex(g => g.groupName === groupName);
                  if (restoredGroupIndex !== -1) {
                    const restoredGroup = new DeviceGroup();
                    restoredGroup.id = oldGroup.id;
                    restoredGroup.name = oldGroup.name;
                    restoredGroup.groupName = oldGroup.groupName;
                    restoredGroup.displayName = oldGroup.displayName;
                    restoredGroup.location = oldGroup.location;
                    restoredGroup.icon = oldGroup.icon;
                    restoredGroup.hasControlUnit = oldGroup.hasControlUnit;
                    restoredGroup.isOffline = oldGroup.isOffline;
                    restoredGroup.units = originalUnits;
                    
                    restoredGroups[restoredGroupIndex] = restoredGroup;
                    this.indexData.deviceGroups = [...restoredGroups];
                    this.deviceGroupsDataSource.updateData(this.indexData.deviceGroups);
                    this.updateDeviceStats();
                  }
                  
                  this.showToastMessage(`部分设备控制失败，已恢复状态`);
                } else {
                  this.showToastMessage(`已切换 ${groupName} 组的所有设备`);
                }
              })
              .catch((error: Error) => {
                hilog.error(LOG_DOMAIN, LOG_TAG, 'Error in batch control: %{public}s', [error.message]);
                // 恢复原始状态
                const restoredGroups = [...this.indexData.deviceGroups];
                const restoredGroupIndex = restoredGroups.findIndex(g => g.groupName === groupName);
                if (restoredGroupIndex !== -1) {
                  const restoredGroup = new DeviceGroup();
                  restoredGroup.id = oldGroup.id;
                  restoredGroup.name = oldGroup.name;
                  restoredGroup.groupName = oldGroup.groupName;
                  restoredGroup.displayName = oldGroup.displayName;
                  restoredGroup.location = oldGroup.location;
                  restoredGroup.icon = oldGroup.icon;
                  restoredGroup.hasControlUnit = oldGroup.hasControlUnit;
                  restoredGroup.isOffline = oldGroup.isOffline;
                  restoredGroup.units = originalUnits;
                  
                  restoredGroups[restoredGroupIndex] = restoredGroup;
                  this.indexData.deviceGroups = [...restoredGroups];
                  this.deviceGroupsDataSource.updateData(this.indexData.deviceGroups);
                  this.updateDeviceStats();
                }
                this.showToastMessage(`设备控制失败: ${error.message}`);
              });
          } else {
            this.showToastMessage(`已切换 ${groupName} 组的所有设备`);
          }
        }
      }
    }
    
    this.showToastMessage(`已切换 ${groupName} 组的所有设备`);
  }

  private async openConfigDialog(): Promise<void> {
    // 重置 .env 探测状态，待用户修改地址/端口后重新探测
    this.configProbeStatus = 0;
    this.configEnvUsername = '';
    try {
      const credentials = await this.loginStorage.loadCredentials();
      if (credentials) {
        this.configServerIp = credentials.serverAddress;
        this.configServerPort = credentials.serverPort.toString();
        this.configUsername = credentials.username;
        this.configPassword = credentials.password;
      } else {
        this.configServerIp = this.indexData.serverIp || '';
        this.configServerPort = this.indexData.serverPort || '3002';
        this.configUsername = this.indexData.username || '';
        this.configPassword = this.indexData.password || '';
      }
      this.showConfigDialog = true;
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to load credentials for config dialog: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showConfigDialog = true;
    }
  }

  private async saveConfig(): Promise<void> {
    const trimmedServerIp = this.configServerIp?.trim();
    if (!trimmedServerIp) {
      this.showToastMessage('请输入服务端IP地址或域名');
      return;
    }

    const serverAddressRegex = /^([a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$|^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$|^localhost$|^[a-zA-Z0-9\-]+$/;
    if (!serverAddressRegex.test(trimmedServerIp)) {
      this.showToastMessage('服务器地址格式不正确，请输入有效的IP地址或域名');
      return;
    }

    const portStr = this.configServerPort || '3002';
    const port = parseInt(portStr);
    if (isNaN(port) || port < 1 || port > 65535) {
      this.showToastMessage('端口号必须在1-65535之间');
      return;
    }

    // .env 自动认证可用时无需账号密码；否则必须输入
    if (this.configProbeStatus !== 2) {
      if (!this.configUsername || !this.configPassword) {
        this.showToastMessage('请输入用户名和密码');
        return;
      }
    }

    try {
      ServerConfig.setServerAddress(trimmedServerIp, port);
      ServerConfig.setWebSocketConfig(8090, '/');

      const credentials: LoginCredentials = {
        serverAddress: trimmedServerIp,
        serverPort: port,
        username: this.configUsername,
        password: this.configPassword
      };

      await this.loginStorage.saveCredentials(credentials);

      this.indexData.serverIp = trimmedServerIp;
      this.indexData.serverPort = port.toString();
      this.indexData.username = this.configUsername;
      this.indexData.password = this.configPassword;

      this.showConfigDialog = false;

      this.showToastMessage('配置已保存，正在重新连接...');

      WebSocketService.getInstance().disconnect();

      // .env 有凭据：直接服务端自动认证；否则走账号密码登录
      if (this.configProbeStatus === 2) {
        const autoAuthResult: AuthConfigResponse = await ApiService.getInstance().checkAuthConfig();
        if (autoAuthResult.autoAuthSuccess && autoAuthResult.token) {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Auto auth after config save succeeded');
          this.indexData.username = autoAuthResult.username || this.configUsername;
          this.connectToServer();
          this.showToastMessage('自动登录成功');
          return;
        }
        // 自动认证失败（探测结果过期或服务端 .env 已变更），回退账号密码登录
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Auto auth after config save failed, code=%{public}d',
          [autoAuthResult.code || 0]);
        if (!this.configUsername || !this.configPassword) {
          this.showToastMessage('自动认证失败，请重新配置并输入用户名和密码');
          return;
        }
      }

      await this.performLogin();
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to save config: %{public}s',
        [error instanceof Error ? error.message : String(error)]);
      this.showToastMessage('保存配置失败: ' + (error instanceof Error ? error.message : String(error)));
    }
  }

  private async startVoiceInput() {
    // 检查设备是否支持语音输入
    let isSupported = false;
    try {
      isSupported = VoiceInputUtil.getInstance().isVoiceInputSupported();
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to check voice input support: %{public}s', [(error as Error).message]);
      isSupported = false;
    }
    
    if (!isSupported) {
      this.showToastMessage('设备不支持语音输入');
      return;
    }

    // 如果正在识别，先停止
    if (VoiceInputUtil.getInstance().isRecognizingNow()) {
      VoiceInputUtil.getInstance().stopRecognition();
      this.indexData.aiResult = '语音识别已停止';
      return;
    }

    // 开始语音识别
    this.indexData.aiResult = '正在识别语音，请说话...';
    
    try {
      await VoiceInputUtil.getInstance().startVoiceRecognition({
        onStart: () => {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Voice recognition started');
          this.indexData.aiResult = '正在识别语音，请说话...';
        },
        
        onResult: (result: string, isFinal: boolean) => {
          hilog.info(LOG_DOMAIN, LOG_TAG, `Voice recognition result: ${result}, isFinal: ${isFinal}`);
          
          // 实时更新识别结果到输入框
          this.aiInputText = result;
          this.indexData.aiInputText = result;
          
          if (isFinal) {
            // 最终结果，显示识别完成
            this.indexData.aiResult = `识别完成: "${result}"`;
          } else {
            // 中间结果，显示正在识别
            this.indexData.aiResult = `正在识别: "${result}"`;
          }
        },
        
        onComplete: () => {
          hilog.info(LOG_DOMAIN, LOG_TAG, 'Voice recognition completed');
          
          // 识别完成后，自动发送指令
          if (this.indexData.aiInputText && this.indexData.aiInputText.trim()) {
            this.indexData.aiResult = `识别完成，正在发送指令: "${this.indexData.aiInputText}"`;
            this.showToastMessage('语音识别完成，正在发送指令');
            
            // 延迟500ms后自动发送，让用户看到识别结果
            setTimeout(() => {
              this.sendAiCommand();
            }, 500);
          } else {
            this.indexData.aiResult = '未识别到有效语音，请重试';
            this.showToastMessage('未识别到有效语音');
          }
        },
        
        onError: (errorCode: number, errorMessage: string) => {
          hilog.error(LOG_DOMAIN, LOG_TAG, `Voice recognition error: ${errorCode}, ${errorMessage}`);
          this.indexData.aiResult = `语音识别失败: ${errorMessage}`;
          this.showToastMessage(`语音识别失败: ${errorMessage}`);
        }
      });
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Voice recognition failed: %{public}s', [(error as Error).message]);
      this.showToastMessage(`语音识别失败: ${(error as Error).message || '未知错误'}`);
      this.indexData.aiResult = '语音识别失败，请重试';
    }
  }

  private sendAiCommand() {
    try {
      // 原有的方法逻辑
      // 发送AI指令
      if (!this.indexData.aiInputText.trim()) {
        this.showToastMessage('请输入AI指令');
        return;
      }
      
      this.indexData.aiResult = `正在处理指令: "${this.indexData.aiInputText}"`;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Sending AI command: %{public}s', [this.indexData.aiInputText]);
      
      // 调用API服务发送AI指令
      ApiService.getInstance().sendAiCommand(this.indexData.aiInputText)
        .then((response: ApiResponse) => {
          // 修改后的代码
          const resultText = response.data ? (typeof response.data === 'object' && response.data !== null && Object.keys(response.data).includes('result') ? (response.data as Record<string, string>).result || '执行成功' : response.message || '执行成功') : response.message || '执行成功';

          this.indexData.aiResult = `AI响应: ${resultText}`;
          this.showToastMessage('AI指令发送成功');
        })
        .catch((error: Error) => {
          hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to send AI command: %{public}s', [error.message || 'Unknown error']);
          this.indexData.aiResult = `AI处理失败: ${error.message || 'Unknown error'}`;
          this.showToastMessage(`AI指令发送失败: ${error.message || 'Unknown error'}`);
        });
    } catch (error) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Unexpected error in sendAiCommand: %{public}s', [(error as Error).message]);
      this.indexData.aiResult = `AI指令发送失败: ${(error as Error).message || '未知错误'}`;
      this.showToastMessage(`AI指令发送失败: ${(error as Error).message || '未知错误'}`);
    }
  }
}