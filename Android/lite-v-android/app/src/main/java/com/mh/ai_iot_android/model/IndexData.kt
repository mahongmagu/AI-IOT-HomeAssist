package com.mh.ai_iot_android.model

data class IndexData(
    val serverIp: String = "",
    val serverPort: String = "8080",
    val username: String = "",
    val password: String = "",
    val isConnected: Boolean = false,
    val deviceGroups: List<DeviceGroup> = emptyList(),
    val aiInputText: String = "",
    val aiResult: String = "",
    val showConfigPage: Boolean = false,
    val isAccountLocked: Boolean = false,
    val remainingLockTime: Long = 0,
    val remainingAttempts: Int = 5,
    val isAutoLogin: Boolean = false,
    val totalGroups: Int = 0,
    val onlineDevices: Int = 0
)