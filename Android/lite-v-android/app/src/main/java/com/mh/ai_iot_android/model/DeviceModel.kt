package com.mh.ai_iot_android.model

import android.util.Log

class DeviceGroup {
    var id: String = ""
    var name: String = ""
    var displayName: String = ""
    var location: String = ""
    var lowPower: Boolean = false
    var units: MutableList<DeviceUnit> = mutableListOf()
    var groupName: String = ""
    var icon: String = "\uD83C\uDFE0" // 🏠
    var hasControlUnit: Boolean = false
    var isOffline: Boolean = false
}

class DeviceUnit {
    var id: String = ""
    var name: String = ""
    var type: String = "control"
    var status: Any = ""
    var customIcon: String = ""
    // ===== 手动/自动模式切换（服务端V12 modeCapable 支持）=====
    // modeCapable: 持久标识，控制单元是否支持手动/自动切换；设备实时状态只写 status，不会覆盖该字段
    var modeCapable: Boolean = false
    // modeManual: 运行模式（true=手动，false=自动），作为界面初始模式
    var modeManual: Boolean = false
    // autoState / manualState: 自动/手动模式各自的状态（默认 OFF）
    var autoState: String = "OFF"
    var manualState: String = "OFF"
}