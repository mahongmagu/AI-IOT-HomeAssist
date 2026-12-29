package com.mh.ai_iot_android.service

import android.util.Log
import androidx.compose.runtime.mutableStateOf
import com.google.gson.Gson
import com.mh.ai_iot_android.model.DeviceGroup
import com.mh.ai_iot_android.model.DeviceUnit
import com.mh.ai_iot_android.model.ServerConfig
import kotlinx.coroutines.*
import okhttp3.*
import java.util.concurrent.TimeUnit

data class DeviceInfo(
    val type: String = "",
    val id: String = "",
    val category: String = "",
    val unit: String = "",
    val unitType: String = "",
    val topicType: String? = null,
    val online: Boolean? = null
)

data class StateUpdateMessage(
    val type: String = "",
    val device: DeviceInfo = DeviceInfo(),
    val state: Any? = null,
    val topic: String = "",
    val timestamp: String = ""
)

class WebSocketService private constructor() {
    companion object {
        private const val TAG = "WebSocketService"
        private var instance: WebSocketService? = null

        val deviceGroupsState = mutableStateOf<List<DeviceGroup>>(emptyList())

        // 全局实时状态缓存：记录WS推送/连接初始状态中最新的单元状态（归一化字符串）
        // 当前值仅通过WS下发（/api/status与config对state单元均为devices.json陈旧值），
        // config加载/状态合并后必须用该缓存叠加，否则低功耗state设备（如温度计）显示原始配置值
        private val cachedUnitStates = java.util.concurrent.ConcurrentHashMap<String, String>()

        fun getInstance(): WebSocketService {
            if (instance == null) {
                instance = WebSocketService()
            }
            return instance!!
        }

        fun getCachedUnitState(unitId: String): String? = cachedUnitStates[unitId]

        fun normalizeStateValue(state: Any?): String {
            return when (state) {
                is Boolean -> if (state) "ON" else "OFF"
                is String -> state
                else -> state?.toString() ?: "OFF"
            }
        }
    }

    private val gson = Gson()
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private var webSocket: WebSocket? = null
    private var isConnected: Boolean = false
    private var reconnectAttempts: Int = 0
    private val maxReconnectAttempts: Int = 5
    private val reconnectDelay: Long = 3000
    private val connectionTimeout: Long = 10000
    // 自愈：重连耗尽后向服务端重新发现端口（服务端可能已改 .env 端口）的轮次上限
    private var rediscoveryRounds: Int = 0
    private val maxRediscoveryRounds: Int = 3

    private var stateUpdateCallback: ((StateUpdateMessage) -> Unit)? = null
    private val stateListeners = mutableListOf<(StateUpdateMessage) -> Unit>()
    private var connectionCallback: ((Boolean) -> Unit)? = null
    private var heartbeatJob: Job? = null
    private var connectionTimerJob: Job? = null

    fun setCallback(callback: (StateUpdateMessage) -> Unit) {
        stateUpdateCallback = callback
    }

    fun getCallback(): ((StateUpdateMessage) -> Unit)? = stateUpdateCallback
    
    fun addStateListener(listener: (StateUpdateMessage) -> Unit) {
        stateListeners.add(listener)
    }

    fun removeStateListener(listener: (StateUpdateMessage) -> Unit) {
        stateListeners.remove(listener)
    }

    fun setConnectionCallback(callback: (Boolean) -> Unit) {
        connectionCallback = callback
    }

    fun connect() {
        if (isConnected) return

        val wsUrl = ServerConfig.getWebSocketUrl()
        if (wsUrl == null) {
            Log.e(TAG, "Cannot build WebSocket URL - server not configured")
            return
        }

        Log.i(TAG, "Connecting to WebSocket: $wsUrl")

        val client = OkHttpClient.Builder()
            .connectTimeout(connectionTimeout, TimeUnit.MILLISECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .build()

        val request = Request.Builder().url(wsUrl).build()

        webSocket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                Log.i(TAG, "WebSocket connected")
                connectionTimerJob?.cancel()
                isConnected = true
                reconnectAttempts = 0
                rediscoveryRounds = 0
                connectionCallback?.invoke(true)
                startHeartbeat()
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                Log.d(TAG, "Received message: $text")
                try {
                    val message = gson.fromJson(text, StateUpdateMessage::class.java)
                    // 记录实时状态到全局缓存（分发回调前，确保设备组尚未加载时当前值不丢失）
                    if (message.device.unit.isNotEmpty() && message.state != null) {
                        cachedUnitStates[message.device.unit] = normalizeStateValue(message.state)
                    }
                    stateUpdateCallback?.invoke(message)
                    stateListeners.forEach { it(message) }
                } catch (e: Exception) {
                    Log.w(TAG, "Failed to parse message: ${e.message}")
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                Log.i(TAG, "WebSocket closing: code=$code, reason=$reason")
                webSocket.close(1000, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                Log.i(TAG, "WebSocket closed: code=$code, reason=$reason")
                connectionTimerJob?.cancel()
                isConnected = false
                connectionCallback?.invoke(false)
                attemptReconnect()
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                Log.e(TAG, "WebSocket failure: ${t.message}")
                connectionTimerJob?.cancel()
                isConnected = false
                connectionCallback?.invoke(false)
                attemptReconnect()
            }
        })

        connectionTimerJob = scope.launch {
            delay(connectionTimeout)
            if (!isConnected) {
                Log.w(TAG, "WebSocket connection timeout")
                webSocket?.close(1000, "Connection timeout")
                isConnected = false
                connectionCallback?.invoke(false)
            }
        }
    }

    private fun startHeartbeat() {
        stopHeartbeat()
        heartbeatJob = scope.launch {
            while (isActive) {
                delay(30000)
                if (isConnected) {
                    val heartbeatMsg = gson.toJson(mapOf("type" to "ping", "timestamp" to System.currentTimeMillis()))
                    webSocket?.send(heartbeatMsg)
                }
            }
        }
    }

    private fun stopHeartbeat() {
        heartbeatJob?.cancel()
        heartbeatJob = null
    }

    private fun attemptReconnect() {
        if (reconnectAttempts < maxReconnectAttempts) {
            reconnectAttempts++
            Log.i(TAG, "Reconnect attempt $reconnectAttempts/$maxReconnectAttempts")
            scope.launch {
                delay(reconnectDelay)
                connect()
            }
        } else if (rediscoveryRounds < maxRediscoveryRounds) {
            // 自愈：重连持续失败可能因服务端已改端口，重新向服务端发现端口后再试一轮
            rediscoveryRounds++
            Log.w(TAG, "Max reconnect attempts reached, re-discovering server ports (round $rediscoveryRounds/$maxRediscoveryRounds)")
            scope.launch {
                try {
                    ApiService.getInstance().checkAuthConfig()
                } catch (e: Exception) {
                    Log.w(TAG, "Port re-discovery failed: ${e.message}")
                }
                reconnectAttempts = 0
                delay(reconnectDelay)
                connect()
            }
        } else {
            Log.w(TAG, "Max reconnection and re-discovery attempts reached")
        }
    }

    fun disconnect() {
        isConnected = false
        connectionTimerJob?.cancel()
        stopHeartbeat()
        webSocket?.close(1000, "User disconnect")
        webSocket = null
        reconnectAttempts = 0
        rediscoveryRounds = 0
        connectionCallback?.invoke(false)
    }

    fun isSocketConnected(): Boolean = isConnected

    fun send(message: Any) {
        if (!isConnected) {
            Log.w(TAG, "Cannot send message - not connected")
            return
        }
        val msgStr = if (message is String) message else gson.toJson(message)
        webSocket?.send(msgStr)
    }

    fun updateDeviceGroupState(deviceGroups: List<DeviceGroup>, message: StateUpdateMessage): List<DeviceGroup> {
        val unitId = message.device.unit
        val stateValue = normalizeState(message.state)
        Log.i(TAG, "updateDeviceGroupState: unitId=$unitId, state=$stateValue")

        val matchedIndex = findMatchingGroupIndex(deviceGroups, unitId)
        if (matchedIndex == -1) {
            Log.w(TAG, "No matching group found for unitId: $unitId")
            return deviceGroups.toList()
        }

        val originalGroup = deviceGroups[matchedIndex]
        val updatedUnits = originalGroup.units.map { unit ->
            if (unit.id == unitId) {
                DeviceUnit().apply {
                    id = unit.id
                    name = unit.name
                    type = unit.type
                    status = stateValue
                    customIcon = unit.customIcon
                    // 重建时保留模式字段（modeCapable 为持久标识，实时状态只写 status）
                    modeCapable = unit.modeCapable
                    modeManual = unit.modeManual
                    autoState = unit.autoState
                    manualState = unit.manualState
                }
            } else unit
        }.toMutableList()

        val deviceOffline = message.device.online == false
        // 离线判定：device-level offline 或单元状态判定（心跳/control OFFLINE、state 全 OFFLINE）
        // 心跳单元是 V12 统一离线信号源；control/status 的 OFFLINE 为服务端离线标记，OFF 不算离线
        val isOffline = deviceOffline || computeGroupOffline(updatedUnits)

        val updatedGroup = DeviceGroup().apply {
            id = originalGroup.id
            name = originalGroup.name
            displayName = originalGroup.displayName
            location = originalGroup.location
            units = updatedUnits
            groupName = originalGroup.groupName
            icon = originalGroup.icon
            hasControlUnit = originalGroup.hasControlUnit
            lowPower = originalGroup.lowPower
            this.isOffline = isOffline
        }

        return deviceGroups.toMutableList().also { it[matchedIndex] = updatedGroup }
    }

    // 根据单元状态计算设备组离线状态（心跳单元OFFLINE / 任一control单元OFFLINE / 全部state单元OFFLINE）
    // 配置解析的 isOffline 为初始值 false，实时推送/状态合并后必须依据单元状态重算
    private fun computeGroupOffline(units: List<DeviceUnit>): Boolean {
        val heartbeatOffline = units.any {
            it.type == "heartbeat" && it.status.toString().uppercase() == "OFFLINE"
        }
        if (heartbeatOffline) return true
        val controlOffline = units.any {
            it.type == "control" && it.status.toString().uppercase() == "OFFLINE"
        }
        if (controlOffline) return true
        val stateUnits = units.filter { it.type == "state" }
        return stateUnits.isNotEmpty() && stateUnits.all {
            it.status.toString().uppercase() == "OFFLINE"
        }
    }

    private fun normalizeState(state: Any?): String = normalizeStateValue(state)

    // 用实时状态缓存叠加设备组（仅覆盖有缓存值的单元状态，不改离线标记）
    // 用于config加载/结构变化替换后恢复当前值；无变化时返回原列表
    fun mergeGroupsLiveStates(deviceGroups: List<DeviceGroup>): List<DeviceGroup> {
        var anyChange = false
        val result = deviceGroups.map { group ->
            var groupChanged = false
            val mergedUnits = group.units.map { unit ->
                val liveStatus = cachedUnitStates[unit.id] ?: return@map unit
                val oldStatus = unit.status.toString()
                if (oldStatus == liveStatus) return@map unit
                groupChanged = true
                DeviceUnit().apply {
                    id = unit.id
                    name = unit.name
                    type = unit.type
                    status = liveStatus
                    customIcon = unit.customIcon
                    // 重建时保留模式字段（modeCapable 为持久标识，实时状态只写 status）
                    modeCapable = unit.modeCapable
                    modeManual = unit.modeManual
                    autoState = unit.autoState
                    manualState = unit.manualState
                }
            }.toMutableList()
            if (!groupChanged) return@map group
            anyChange = true
            DeviceGroup().apply {
                id = group.id
                name = group.name
                displayName = group.displayName
                location = group.location
                groupName = group.groupName
                icon = group.icon
                hasControlUnit = group.hasControlUnit
                lowPower = group.lowPower
                isOffline = group.isOffline
                units = mergedUnits
            }
        }
        return if (anyChange) result else deviceGroups
    }

    private fun findMatchingGroupIndex(deviceGroups: List<DeviceGroup>, unitId: String): Int {
        val prefixGroupId = unitId.split("_").firstOrNull() ?: ""
        val prefixIndex = deviceGroups.indexOfFirst { it.id == prefixGroupId }
        if (prefixIndex != -1) return prefixIndex

        return deviceGroups.indexOfFirst { group ->
            group.units.any { it.id == unitId }
        }
    }

    fun destroy() {
        disconnect()
        scope.cancel()
        instance = null
    }
}