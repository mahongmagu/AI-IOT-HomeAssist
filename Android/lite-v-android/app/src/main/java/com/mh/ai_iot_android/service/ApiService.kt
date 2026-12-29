package com.mh.ai_iot_android.service

import android.util.Log
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import com.mh.ai_iot_android.config.DeviceIcons
import com.mh.ai_iot_android.config.getIconByKey
import com.mh.ai_iot_android.model.DeviceGroup
import com.mh.ai_iot_android.model.DeviceUnit
import com.mh.ai_iot_android.model.ServerConfig
import com.mh.ai_iot_android.util.LoginStorage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit

data class ApiResponse<T>(
    val success: Boolean = false,
    val message: String? = null,
    val data: T? = null
)

// 服务端下发的端口信息（/api/config、/api/auth/config 响应中的 ports 对象）
// App 仅配置服务器地址+CONTROL_SERVICE_PORT，其余端口均由服务端 .env 下发自动发现
data class PortsInfo(
    val configServicePort: Int? = null,
    val controlServicePort: Int? = null,
    val wsPort: Int? = null
)

data class ApiResponseBody(
    val code: Int? = null,
    val msg: String? = null,
    val success: Boolean? = null,
    val message: String? = null,
    val data: Any? = null,
    val configs: Map<String, ServerConfigItem>? = null,
    val ports: PortsInfo? = null,
    val wsPort: Int? = null
)

data class StatusApiResponseBody(
    val code: Int? = null,
    val mqttConnected: Boolean? = null,
    val states: Map<String, Any?>? = null,
    val online: Map<String, Boolean>? = null,
    val configs: Any? = null
)

data class DeviceStatusResult(
    val states: Map<String, String>,
    val online: Map<String, Boolean>
)

data class AiApiResponseBody(
    val code: Int = 0,
    val msg: String? = null,
    val message: String? = null,
    val details: List<Any>? = null,
    val data: Any? = null
)

data class ServerConfigItem(
    val id: String? = null,
    val name: String? = null,
    val type: String? = null,
    val status: String? = null,
    val displayName: String? = null,
    val location: String? = null,
    val units: List<ServerConfigUnitItem>? = null,
    val lowPower: Boolean? = null
)

data class ServerConfigUnitItem(
    val id: String? = null,
    val name: String? = null,
    val type: String? = null,
    val status: String? = null,
    val customIcon: String? = null,
    // 手动/自动模式切换字段（服务端V12，仅 modeCapable 单元有意义）
    val modeCapable: Boolean? = null,
    val modeManual: Boolean? = null,
    val autoState: String? = null,
    val manualState: String? = null
)

// /api/auth 登录接口响应体（服务端v11统一认证模块返回格式）
data class LoginTokenData(
    val token: String? = null
)

data class AuthResponseBody(
    val code: Int? = null,
    val msg: String? = null,
    val message: String? = null,
    val success: Boolean? = null,
    val data: LoginTokenData? = null
)

// GET /api/auth/config 响应体（服务端v11 .env凭据自动认证检测；wsPort 为服务端下发的 WS 端口，用于自动发现）
data class AuthConfigResponse(
    val code: Int? = null,
    val hasCredentials: Boolean? = null,
    val requireAuth: Boolean? = null,
    val autoAuthSuccess: Boolean? = null,
    val username: String? = null,
    val token: String? = null,
    val msg: String? = null,
    val ports: PortsInfo? = null,
    val wsPort: Int? = null
)

class ApiService private constructor() {
    companion object {
        private const val TAG = "ApiService"
        private const val HTTP_TIMEOUT = 30L
        private const val AUTH_CONFIG_TIMEOUT = 10L // /api/auth/config 检测超时（服务端MQTT验证最多5秒，避免拖慢启动）
        private var instance: ApiService? = null

        fun getInstance(): ApiService {
            if (instance == null) {
                instance = ApiService()
            }
            return instance!!
        }
    }

    private val gson = Gson()
    private val client = OkHttpClient.Builder()
        .connectTimeout(HTTP_TIMEOUT, TimeUnit.SECONDS)
        .readTimeout(HTTP_TIMEOUT, TimeUnit.SECONDS)
        .writeTimeout(HTTP_TIMEOUT, TimeUnit.SECONDS)
        .build()

    // /api/auth/config 检测专用（短超时，失败快速回退）
    private val authConfigClient = OkHttpClient.Builder()
        .connectTimeout(AUTH_CONFIG_TIMEOUT, TimeUnit.SECONDS)
        .readTimeout(AUTH_CONFIG_TIMEOUT, TimeUnit.SECONDS)
        .build()

    // AI 接口专用（服务端AI处理耗时较长）
    private val aiClient = OkHttpClient.Builder()
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .build()

    // 认证Token（内存保存，进程生命周期；服务端TTL 2小时，过期由authedCall自动重登刷新）
    @Volatile
    private var authToken: String? = null

    // 401后单飞重登（避免并发401触发重复登录）
    private val refreshMutex = Mutex()
    private var refreshDeferred: Deferred<Boolean>? = null
    private val authScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val jsonMediaType = "application/json; charset=utf-8".toMediaType()

    // 为请求注入 Authorization: Bearer <token> 认证头（服务端v11统一认证要求）
    private fun applyAuthHeader(builder: Request.Builder): Request.Builder {
        authToken?.let { builder.header("Authorization", "Bearer $it") }
        return builder
    }

    // 受保护API统一请求入口：注入认证头，遇401自动重登并重试一次
    suspend fun authedCall(request: Request, okClient: OkHttpClient = client): okhttp3.Response =
        withContext(Dispatchers.IO) {
            var response = okClient.newCall(applyAuthHeader(request.newBuilder()).build()).execute()
            if (response.code == 401) {
                Log.w(TAG, "Received 401, refreshing auth token and retrying: ${request.url}")
                val refreshed = refreshAuthToken()
                if (refreshed) {
                    response.close()
                    response = okClient.newCall(applyAuthHeader(request.newBuilder()).build()).execute()
                }
                // 刷新失败则原样返回401，由调用方按业务失败处理
            }
            response
        }

    // 401后使用本地保存的凭据重新登录刷新Token（单飞，避免并发401触发重复登录）
    private suspend fun refreshAuthToken(): Boolean {
        val deferred = refreshMutex.withLock {
            val existing = refreshDeferred
            if (existing != null && existing.isActive) {
                existing
            } else {
                authScope.async { doRefreshAuthToken() }.also { refreshDeferred = it }
            }
        }
        return deferred.await()
    }

    private suspend fun doRefreshAuthToken(): Boolean {
        // 步骤1：使用本地保存的凭据重新登录
        try {
            val credentials = LoginStorage.getInstance().loadCredentials()
            if (credentials != null) {
                val token = performAuthLogin(credentials.username, credentials.password)
                if (token != null) {
                    authToken = token
                    Log.i(TAG, "Auth token refreshed via re-login")
                    return true
                }
            } else {
                Log.w(TAG, "Re-login skipped: no saved credentials")
            }
        } catch (e: Exception) {
            Log.e(TAG, "Re-login error: ${e.message}")
        }
        // 步骤2：回退到服务端 .env 凭据自动认证（覆盖本地保存的密码已失效场景）
        val autoAuthResult = checkAuthConfig()
        return autoAuthResult.autoAuthSuccess == true && !autoAuthResult.token.isNullOrEmpty()
    }

    // 执行登录POST并返回Token（失败返回null；不修改authToken）
    private suspend fun performAuthLogin(username: String, password: String): String? {
        val url = "${ServerConfig.getApiBaseUrl()}/api/auth"
        val body = gson.toJson(mapOf("username" to username, "password" to password))
        val request = Request.Builder().url(url)
            .post(body.toRequestBody(jsonMediaType))
            .build()
        return withContext(Dispatchers.IO) {
            try {
                client.newCall(request).execute().use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        val parsed = gson.fromJson(responseBody, AuthResponseBody::class.java)
                        if (parsed?.code == 200 && !parsed.data?.token.isNullOrEmpty()) {
                            parsed.data?.token
                        } else {
                            Log.w(TAG, "Re-login failed: ${parsed?.msg ?: parsed?.message ?: "HTTP ${response.code}"}")
                            null
                        }
                    } else {
                        Log.w(TAG, "Re-login failed: HTTP ${response.code}")
                        null
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Re-login error: ${e.message}")
                null
            }
        }
    }

    // 构造 /api/auth/config 检测失败的兜底响应
    private fun createAuthConfigFallback(code: Int): AuthConfigResponse = AuthConfigResponse(
        code = code,
        hasCredentials = false,
        requireAuth = true,
        autoAuthSuccess = false,
        username = null,
        token = null,
        msg = null
    )

    // 应用服务端下发的端口（App 仅配置服务器地址+控制端口，其余端口由服务端 .env 下发自动发现）
    // ports 对象优先，兼容旧版顶层 wsPort 字段；无效或缺省时保持现有值；WS 重连每次重建 URL，端口纠正后自动愈合
    private fun applyDiscoveredPorts(ports: PortsInfo?, legacyWsPort: Int? = null) {
        ports?.configServicePort?.let { ServerConfig.setConfigServicePort(it) }
        val discoveredWsPort = ports?.wsPort ?: legacyWsPort
        if (discoveredWsPort != null && discoveredWsPort in 1..65535 && discoveredWsPort != ServerConfig.getWebSocketPort()) {
            ServerConfig.setWebSocketConfig(discoveredWsPort, "/")
            Log.i(TAG, "Discovered WS port from server, applied: $discoveredWsPort")
        }
    }

    // 检测服务端 .env 凭据是否可自动认证（GET /api/auth/config，公开路由）
    // 自动认证成功时服务端直接签发Token，app无需本地账号密码
    suspend fun checkAuthConfig(): AuthConfigResponse {
        val url = "${ServerConfig.getApiBaseUrl()}/api/auth/config"
        val request = Request.Builder().url(url).get().build()
        return withContext(Dispatchers.IO) {
            try {
                authConfigClient.newCall(request).execute().use { response ->
                    if (response.isSuccessful) {
                        val parsed = gson.fromJson(response.body?.string() ?: "", AuthConfigResponse::class.java)
                        parsed?.let { applyDiscoveredPorts(it.ports, it.wsPort) }
                        if (parsed?.autoAuthSuccess == true && !parsed.token.isNullOrEmpty()) {
                            authToken = parsed.token
                            Log.i(TAG, "Auto auth via server env credentials succeeded, token saved")
                        }
                        parsed ?: createAuthConfigFallback(500)
                    } else {
                        Log.w(TAG, "checkAuthConfig failed: HTTP ${response.code}")
                        createAuthConfigFallback(response.code)
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "checkAuthConfig error: ${e.message}")
                createAuthConfigFallback(500)
            }
        }
    }

    // 探测指定服务器地址/端口的 .env 凭据配置（配置界面输入新地址时实时检测用）
    // 纯探测：不修改 ServerConfig，不保存 token；保存配置后由 checkAuthConfig 正式认证
    suspend fun probeAuthConfig(serverAddress: String, serverPort: Int): AuthConfigResponse {
        val url = "http://$serverAddress:$serverPort/api/auth/config"
        val request = Request.Builder().url(url).get().build()
        return withContext(Dispatchers.IO) {
            try {
                authConfigClient.newCall(request).execute().use { response ->
                    if (response.isSuccessful) {
                        gson.fromJson(response.body?.string() ?: "", AuthConfigResponse::class.java)
                            ?: createAuthConfigFallback(500)
                    } else {
                        Log.w(TAG, "probeAuthConfig failed: HTTP ${response.code}")
                        createAuthConfigFallback(response.code)
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "probeAuthConfig error: ${e.message}")
                createAuthConfigFallback(500)
            }
        }
    }

    private fun validateLoginInput(username: String, password: String) {
        require(username.isNotBlank()) { "用户名不能为空" }
        require(password.isNotBlank()) { "密码不能为空" }
        require(username.length <= 100) { "用户名长度不能超过100个字符" }
        require(password.length <= 100) { "密码长度不能超过100个字符" }
        require(Regex("^[a-zA-Z0-9_]+$").matches(username)) { "用户名只能包含字母、数字和下划线" }
    }

    private fun validateAICommand(command: String) {
        require(command.isNotBlank()) { "AI命令不能为空" }
        require(command.length <= 500) { "AI命令长度不能超过500个字符" }
    }

    suspend fun login(username: String, password: String): ApiResponse<Any?> {
        validateLoginInput(username, password)
        val url = "${ServerConfig.getApiBaseUrl()}/api/auth"
        Log.i(TAG, "Login URL: $url")

        val body = gson.toJson(mapOf("username" to username, "password" to password))
        val request = Request.Builder()
            .url(url)
            .post(body.toRequestBody(jsonMediaType))
            .build()

        return withContext(Dispatchers.IO) {
            try {
                client.newCall(request).execute().use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, AuthResponseBody::class.java)
                            // 登录成功保存Token（服务端返回 {code:200, data:{token}}）
                            if (parsed?.code == 200 && !parsed.data?.token.isNullOrEmpty()) {
                                authToken = parsed.data?.token
                                Log.i(TAG, "Login successful, auth token saved")
                            }
                            ApiResponse(
                                success = parsed?.code == 200 || parsed?.success == true,
                                message = parsed?.msg ?: parsed?.message,
                                data = parsed?.data
                            )
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "登录成功", data = null)
                        }
                    } else {
                        // 服务端认证失败返回HTTP 401/408等，解析body中的msg生成友好提示
                        val errorMessage = try {
                            val parsedError = gson.fromJson(responseBody, AuthResponseBody::class.java)
                            parsedError?.msg ?: parsedError?.message ?: "HTTP ${response.code}: $responseBody"
                        } catch (e: Exception) {
                            "HTTP ${response.code}: $responseBody"
                        }
                        throw Exception(errorMessage)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Login failed", e)
                throw e
            }
        }
    }

    suspend fun getDevices(): ApiResponse<List<DeviceGroup>> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/config"
        val request = Request.Builder().url(url).get().build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                            parsed?.let { applyDiscoveredPorts(it.ports, it.wsPort) }
                            val serverConfigs = parsed?.configs ?: emptyMap()
                            val deviceGroups = transformServerConfigToDeviceGroups(serverConfigs)
                            ApiResponse(
                                success = parsed?.success ?: true,
                                message = parsed?.message,
                                data = deviceGroups
                            )
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "获取成功", data = emptyList())
                        }
                    } else {
                        throw Exception("HTTP ${response.code}: $responseBody")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Get devices failed", e)
                throw e
            }
        }
    }

    suspend fun getDeviceStatus(): DeviceStatusResult {
        val url = "${ServerConfig.getApiBaseUrl()}/api/status"
        val request = Request.Builder().url(url).get().build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        val parsed = gson.fromJson(responseBody, StatusApiResponseBody::class.java)
                        val rawStates = parsed?.states ?: emptyMap()
                        val states = rawStates.mapValues { (_, value) ->
                            when (value) {
                                is Boolean -> if (value) "ON" else "OFF"
                                else -> value?.toString() ?: ""
                            }
                        }
                        val online = parsed?.online ?: emptyMap()
                        DeviceStatusResult(states = states, online = online)
                    } else {
                        DeviceStatusResult(states = emptyMap(), online = emptyMap())
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Get device status failed", e)
                DeviceStatusResult(states = emptyMap(), online = emptyMap())
            }
        }
    }

    // 设备组长按拖拽排序（PUT /api/devices/reorder，服务端持久化到 devices.json）
    // order 必须为完整设备组名数组（无重复、无缺失）
    suspend fun reorderDeviceGroups(order: List<String>): ApiResponse<Any?> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/devices/reorder"
        val body = gson.toJson(mapOf("order" to order))
        val request = Request.Builder()
            .url(url)
            .put(body.toRequestBody(jsonMediaType))
            .build()
        return withContext(Dispatchers.IO) {
            authedCall(request).use { response ->
                val responseBody = response.body?.string() ?: ""
                if (response.isSuccessful) {
                    val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                    ApiResponse(
                        success = parsed?.code == 200,
                        message = parsed?.msg ?: parsed?.message,
                        data = null
                    )
                } else {
                    ApiResponse(success = false, message = "HTTP ${response.code}: $responseBody", data = null)
                }
            }
        }
    }

    // 设备单元长按拖拽排序（PUT /api/devices/:groupName/units/reorder，服务端持久化到 devices.json）
    // order 必须恰好覆盖该组全部设备单元ID（含界面上隐藏的心跳单元）
    suspend fun reorderDeviceUnits(groupName: String, order: List<String>): ApiResponse<Any?> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/devices/$groupName/units/reorder"
        val body = gson.toJson(mapOf("order" to order))
        val request = Request.Builder()
            .url(url)
            .put(body.toRequestBody(jsonMediaType))
            .build()
        return withContext(Dispatchers.IO) {
            authedCall(request).use { response ->
                val responseBody = response.body?.string() ?: ""
                if (response.isSuccessful) {
                    val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                    ApiResponse(
                        success = parsed?.code == 200,
                        message = parsed?.msg ?: parsed?.message,
                        data = null
                    )
                } else {
                    ApiResponse(success = false, message = "HTTP ${response.code}: $responseBody", data = null)
                }
            }
        }
    }

    private fun transformServerConfigToDeviceGroups(configs: Map<String, ServerConfigItem>): List<DeviceGroup> {
        return configs.entries
            .filter { it.key != "lastUpdated" }
            .map { (groupName, config) ->
                DeviceGroup().apply {
                    id = config.id ?: groupName
                    name = config.name ?: groupName
                    this.groupName = groupName
                    displayName = config.displayName ?: config.name ?: groupName
                    location = config.location ?: ""
                    lowPower = config.lowPower == true
                    icon = getIconByKey(groupName)

                    units = (config.units ?: emptyList()).map { unit ->
                        DeviceUnit().apply {
                            id = unit.id ?: ""
                            name = unit.name ?: ""
                            type = validateDeviceUnitType(unit.type)
                            status = unit.status ?: "OFF"
                            customIcon = unit.customIcon ?: ""
                            // 手动/自动模式切换（V12）：仅认持久标志 modeCapable，不依赖 status 组合
                            modeCapable = unit.modeCapable == true
                            modeManual = unit.modeManual == true
                            autoState = unit.autoState ?: "OFF"
                            manualState = unit.manualState ?: "OFF"
                        }
                    }.toMutableList()

                    hasControlUnit = (config.units ?: emptyList()).any { it.type == "control" }
                    isOffline = false
                }
            }
    }

    private fun validateDeviceUnitType(type: String?): String {
        if (type == null) return "control"
        return when (type.lowercase()) {
            "control", "state", "text", "data", "heartbeat" -> type.lowercase()
            else -> "other"
        }
    }

    suspend fun controlUnit(unitId: String, command: String): ApiResponse<Any?> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/control-slot"
        val body = gson.toJson(mapOf("slot" to unitId, "cmd" to command))

        val request = Request.Builder()
            .url(url)
            .post(body.toRequestBody(jsonMediaType))
            .build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                            ApiResponse(
                                success = parsed?.success ?: true,
                                message = parsed?.message,
                                data = parsed?.data
                            )
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "控制成功", data = null)
                        }
                    } else {
                        throw Exception("HTTP ${response.code}: $responseBody")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Control unit failed", e)
                throw e
            }
        }
    }

    private val scheduleKeywords = listOf(
        "点", "分", "秒", "时", "刻", "钟",
        "今天", "明天", "后天", "昨天", "前天",
        "每天", "每周", "每月", "每年",
        "周一", "周二", "周三", "周四", "周五", "周六", "周日",
        "上午", "下午", "早晨", "中午", "晚上", "凌晨", "深夜",
        "定时", "提醒", "预约", "计划", "稍后", "今晚"
    )

    // 明确的数字时刻（如 19:25、7：30，含全角冒号）不含任何关键词字符，必须单独检测
    private val explicitClockTime = Regex("\\d{1,2}\\s*[:：]\\s*\\d{2}")

    private fun hasScheduleKeyword(command: String): Boolean {
        if (explicitClockTime.containsMatchIn(command)) return true
        return scheduleKeywords.any { command.contains(it) }
    }

    suspend fun sendAiCommand(command: String): ApiResponse<Any?> {
        validateAICommand(command)
        val apiEndpoint = if (hasScheduleKeyword(command)) "/api/ai-schedule" else "/api/ai-advanced"
        val url = "${ServerConfig.getApiBaseUrl()}$apiEndpoint"

        val body = gson.toJson(mapOf("text" to command))

        val request = Request.Builder()
            .url(url)
            .post(body.toRequestBody(jsonMediaType))
            .build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request, aiClient).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, AiApiResponseBody::class.java)
                            ApiResponse(
                                success = parsed?.code == 200,
                                message = parsed?.msg ?: parsed?.message,
                                data = parsed?.details ?: parsed?.data
                            )
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "AI指令已发送", data = null)
                        }
                    } else {
                        throw Exception("HTTP ${response.code}: $responseBody")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "AI command failed", e)
                throw e
            }
        }
    }

    suspend fun setTextValue(unitId: String, value: String): ApiResponse<Any?> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/set-text"
        val body = gson.toJson(mapOf("slot" to unitId, "value" to value))

        val request = Request.Builder()
            .url(url)
            .post(body.toRequestBody(jsonMediaType))
            .build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                            ApiResponse(
                                success = parsed?.success ?: true,
                                message = parsed?.message,
                                data = parsed?.data
                            )
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "设置成功", data = null)
                        }
                    } else {
                        throw Exception("HTTP ${response.code}: $responseBody")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Set text value failed", e)
                throw e
            }
        }
    }

    suspend fun setDataValue(unitId: String, value: Any): ApiResponse<Any?> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/set-data"
        val body = gson.toJson(mapOf("slot" to unitId, "value" to value))

        val request = Request.Builder()
            .url(url)
            .post(body.toRequestBody(jsonMediaType))
            .build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                            ApiResponse(
                                success = parsed?.success ?: true,
                                message = parsed?.message,
                                data = parsed?.data
                            )
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "设置成功", data = null)
                        }
                    } else {
                        throw Exception("HTTP ${response.code}: $responseBody")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Set data value failed", e)
                throw e
            }
        }
    }

    suspend fun getServerConfig(): ApiResponse<Any?> {
        val url = "${ServerConfig.getApiBaseUrl()}/api/config"
        val request = Request.Builder().url(url).get().build()

        return withContext(Dispatchers.IO) {
            try {
                authedCall(request).use { response ->
                    val responseBody = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            val parsed = gson.fromJson(responseBody, ApiResponseBody::class.java)
                            ApiResponse(success = true, message = parsed?.message, data = parsed?.data ?: parsed?.configs)
                        } catch (e: Exception) {
                            ApiResponse(success = true, message = "获取成功", data = responseBody)
                        }
                    } else {
                        throw Exception("HTTP ${response.code}: $responseBody")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Get server config failed", e)
                throw e
            }
        }
    }

    fun destroy() {
        authScope.cancel()
        client.dispatcher.executorService.shutdown()
        client.connectionPool.evictAll()
        authConfigClient.connectionPool.evictAll()
        aiClient.connectionPool.evictAll()
        instance = null
    }
}