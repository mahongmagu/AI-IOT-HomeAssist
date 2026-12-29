## createDeviceGroup和`createNewDeviceGroup`方法说明

### 已有的 `createDeviceGroup` 方法（第1656行）

这是一个**辅助方法**，用于**创建 DeviceGroup 实例对象**：

```typescript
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
```

**用途**：在 `loadDeviceGroups` 方法中作为备选方案，当API加载失败时，用于创建模拟数据的设备组对象。

### 新的方法命名

新方法命名为 **`createNewDeviceGroup`**（第945行），用于**调用API创建设备组**：

```typescript
private async createNewDeviceGroup(): Promise<void> {
  // 验证输入
  // 调用 ApiService.getInstance().createDeviceGroup()
  // 刷新设备列表
}
```

**用途**：在设备管理对话框中，用户填写表单后点击"添加"按钮时调用，通过HTTP请求向后端发送创建设备组的请求。

### 区别总结

| 方法                   | 用途                      | 返回值        | 调用方式                  |
| ---------------------- | ------------------------- | ------------- | ------------------------- |
| `createDeviceGroup`    | 创建 DeviceGroup 实例对象 | `DeviceGroup` | 同步调用                  |
| `createNewDeviceGroup` | 通过API创建设备组         | `void`        | 异步调用（`async/await`） |