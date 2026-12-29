package com.mh.ai_iot_android.model

import android.util.Log

object ServerConfig {
    // 内置默认服务器（全新安装时用于 .env 凭据自动认证检测）
    const val DEFAULT_SERVER_ADDRESS = "<your-IP>"
    const val DEFAULT_SERVER_PORT = 3002

    private var serverAddress: String = ""
    private var serverPort: Int = 3000
    private var wsPort: Int = 8090
    private var wsPath: String = "/"
    private var configServicePort: Int = 0 // 配置服务端口（服务端 ports 对象下发自动发现，0=未发现）
    private var isConfiguredFlag: Boolean = false

    // 重置为未配置状态（默认服务器自动认证失败时回滚，由用户在登录页手动配置）
    fun reset() {
        serverAddress = ""
        serverPort = 3000
        wsPort = 8090
        wsPath = "/"
        configServicePort = 0
        isConfiguredFlag = false
        Log.i("ServerConfig", "Server config reset")
    }

    fun isConfigured(): Boolean {
        val result = isConfiguredFlag && serverAddress.isNotEmpty()
        Log.i("ServerConfig", "isConfigured: flag=$isConfiguredFlag, address=$serverAddress, result=$result")
        return result
    }

    fun setServerAddress(address: String, port: Int) {
        require(address.trim().isNotEmpty()) { "服务器地址不能为空" }
        require(port in 1..65535) { "端口号必须在1-65535之间" }

        serverAddress = address.trim()
        serverPort = port
        isConfiguredFlag = true
        Log.i("ServerConfig", "Server configured: $serverAddress:$serverPort")
    }

    fun setWebSocketConfig(port: Int, path: String) {
        wsPort = port
        wsPath = path
    }

    fun getServerAddress(): String = "$serverAddress:$serverPort"

    fun getApiBaseUrl(): String {
        require(serverAddress.isNotEmpty()) { "服务器地址未配置，请先设置服务器地址" }
        return "http://$serverAddress:$serverPort"
    }

    fun getWebSocketUrl(): String? {
        if (serverAddress.isEmpty()) return null
        return "ws://$serverAddress:$wsPort$wsPath"
    }

    fun getWebSocketPort(): Int = wsPort
    fun getWebSocketPath(): String = wsPath

    // 配置服务端口（CONFIG_SERVICE_PORT）：由服务端下发自动发现，App 无需配置
    fun setConfigServicePort(port: Int) {
        if (port in 1..65535 && port != configServicePort) {
            configServicePort = port
            Log.i("ServerConfig", "Config service port discovered: $port")
        }
    }

    fun getConfigServicePort(): Int = configServicePort

    fun getRawAddress(): String = serverAddress
    fun getRawPort(): Int = serverPort
}