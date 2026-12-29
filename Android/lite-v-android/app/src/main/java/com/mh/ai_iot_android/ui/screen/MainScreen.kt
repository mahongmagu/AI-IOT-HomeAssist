package com.mh.ai_iot_android.ui.screen

import android.Manifest
import android.content.Intent
import android.os.Build
import android.speech.RecognizerIntent
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.compose.foundation.background
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.filled.Send
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLifecycleOwner    // 新增
import androidx.lifecycle.Lifecycle                        // 新增
import androidx.lifecycle.LifecycleEventObserver           // 新增
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.mh.ai_iot_android.config.getIconByKey
import com.mh.ai_iot_android.model.DeviceGroup
import com.mh.ai_iot_android.model.DeviceUnit
import com.mh.ai_iot_android.model.ServerConfig
import com.mh.ai_iot_android.service.ApiService
import com.mh.ai_iot_android.service.WebSocketService
import com.mh.ai_iot_android.ui.theme.BackgroundColor
import com.mh.ai_iot_android.ui.theme.CardBackground
import com.mh.ai_iot_android.ui.theme.DividerColor
import com.mh.ai_iot_android.ui.theme.ErrorColor
import com.mh.ai_iot_android.ui.theme.OverlayColor
import com.mh.ai_iot_android.ui.theme.PrimaryColor
import com.mh.ai_iot_android.ui.theme.SecondaryColor
import com.mh.ai_iot_android.ui.theme.SuccessColor
import com.mh.ai_iot_android.ui.theme.SurfaceColor
import com.mh.ai_iot_android.ui.theme.TextHint
import com.mh.ai_iot_android.ui.theme.TextPrimary
import com.mh.ai_iot_android.ui.theme.TextSecondary
import com.mh.ai_iot_android.util.LoginCredentials
import com.mh.ai_iot_android.util.LoginStorage
import com.mh.ai_iot_android.util.ScreenAdaptUtil
import kotlinx.coroutines.launch
import com.mh.ai_iot_android.util.HuaweiAsrHelper
import android.util.Log
import android.content.pm.PackageManager
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive


@OptIn(ExperimentalFoundationApi::class)
@androidx.compose.material3.ExperimentalMaterial3Api
@Composable
fun MainScreen(
    onNavigateToDetail: (String) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var isServerConfigured by remember { mutableStateOf(ServerConfig.isConfigured()) }
    var showMenu by remember { mutableStateOf(false) }
    var showConfigDialog by remember { mutableStateOf(false) }
    var isWsConnected by remember { mutableStateOf(WebSocketService.getInstance().isSocketConnected()) }
    var isServerConnected by remember { mutableStateOf(false) }
    var deviceGroups by WebSocketService.deviceGroupsState
    var totalGroups by remember { mutableIntStateOf(0) }
    var onlineDevices by remember { mutableIntStateOf(0) }
    var aiInputText by remember { mutableStateOf("") }
    var aiResult by remember { mutableStateOf("") }
    var isAccountLocked by remember { mutableStateOf(false) }
    var remainingLockTime by remember { mutableLongStateOf(0L) }
    var remainingAttempts by remember { mutableIntStateOf(5) }
    var isLoading by remember { mutableStateOf(false) }
    var isStartupLoading by remember { mutableStateOf(true) }

    val gridColumns = ScreenAdaptUtil.getDeviceGroupColumns(context)

    // ===== 设备卡片长按拖拽排序 =====
    val deviceGridState = rememberLazyGridState()
    val hapticFeedback = LocalHapticFeedback.current
    var draggingGroupKey by remember { mutableStateOf<Any?>(null) }
    var dragGroupOffset by remember { mutableStateOf(Offset.Zero) }
    var pendingGroupMoveTo by remember { mutableIntStateOf(-1) }
    var groupOrderChanged by remember { mutableStateOf(false) }

    // 拖拽结束后将当前设备组顺序持久化到服务端 devices.json
    fun persistGroupOrder() {
        if (!groupOrderChanged) return
        groupOrderChanged = false
        val order = deviceGroups.map { it.groupName }
        if (order.size < 2 || order.any { it.isEmpty() }) return
        scope.launch {
            try {
                val response = ApiService.getInstance().reorderDeviceGroups(order)
                if (!response.success) {
                    Toast.makeText(context, "保存设备排序失败: ${response.message}", Toast.LENGTH_SHORT).show()
                }
            } catch (e: Exception) {
                Toast.makeText(context, "保存设备排序失败: ${e.message}", Toast.LENGTH_SHORT).show()
            }
        }
    }

    suspend fun loadDeviceGroups() {
        try {
            val response = ApiService.getInstance().getDevices()
            if (response.success) {
                isServerConnected = true
                // config为初始值，叠加WS实时缓存，避免已获取的当前值被重置
                // （低功耗state设备如温度计启动竞态：WS先到、config/状态合并后到会覆盖）
                deviceGroups = WebSocketService.getInstance()
                    .mergeGroupsLiveStates(response.data ?: emptyList())
                totalGroups = deviceGroups.size
                onlineDevices = deviceGroups.count { !it.isOffline }
            } else {
                isServerConnected = false
            }
        } catch (e: Exception) {
            isServerConnected = false
            Toast.makeText(context, "加载设备列表失败: ${e.message}", Toast.LENGTH_SHORT).show()
        }
    }

    fun connectWebSocket() {
        val wsService = WebSocketService.getInstance()
        wsService.setCallback { message ->
            deviceGroups = wsService.updateDeviceGroupState(deviceGroups, message)
            onlineDevices = deviceGroups.count { !it.isOffline }
            totalGroups = deviceGroups.size
        }
        wsService.setConnectionCallback { connected ->
            isWsConnected = connected
        }
        isWsConnected = wsService.isSocketConnected()
        wsService.connect()
    }

    fun mergeDeviceStatus() {
        scope.launch {
            try {
                val result = ApiService.getInstance().getDeviceStatus()
                val cachedStates = result.states
                val onlineMap = result.online
                if (cachedStates.isNotEmpty() || onlineMap.isNotEmpty()) {
                    deviceGroups = deviceGroups.map { group ->
                        DeviceGroup().apply {
                            id = group.id
                            name = group.name
                            displayName = group.displayName
                            location = group.location
                            groupName = group.groupName
                            icon = group.icon
                            hasControlUnit = group.hasControlUnit
                            lowPower = group.lowPower
                            units = group.units.map { unit ->
                                DeviceUnit().apply {
                                    id = unit.id
                                    name = unit.name
                                    type = unit.type
                                    customIcon = unit.customIcon
                                    // 重建时保留模式字段（modeCapable 为持久标识）
                                    modeCapable = unit.modeCapable
                                    modeManual = unit.modeManual
                                    autoState = unit.autoState
                                    manualState = unit.manualState
                                    // 状态优先级：WS实时缓存（当前值） > /api/status缓存 > config初始值
                                    // /api/status对state单元为devices.json陈旧值，当前值仅在WS缓存中
                                    val live = WebSocketService.getCachedUnitState(unit.id)
                                    val cached = cachedStates[unit.id]
                                    status = when {
                                        live != null -> live
                                        !cached.isNullOrEmpty() && cached != "OFFLINE" -> cached
                                        else -> unit.status
                                    }
                                }
                            }.toMutableList()
                            isOffline = group.units.any { unit ->
                                onlineMap[unit.id] == false ||
                                    unit.status.toString().uppercase() == "OFFLINE"
                            }
                        }
                    }
                    onlineDevices = deviceGroups.count { !it.isOffline }
                    totalGroups = deviceGroups.size
                }
            } catch (_: Exception) {
            }
        }
    }

    // 使用内置默认服务器地址尝试 .env 凭据自动认证（全新安装、无本地数据场景）
    // 成功则直接进入系统；失败则回滚服务器配置，由用户在登录页手动配置
    suspend fun tryDefaultServerAutoAuth(): Boolean {
        return try {
            ServerConfig.setServerAddress(ServerConfig.DEFAULT_SERVER_ADDRESS, ServerConfig.DEFAULT_SERVER_PORT)
            val autoAuthResult = ApiService.getInstance().checkAuthConfig()
            if (autoAuthResult.autoAuthSuccess == true && !autoAuthResult.token.isNullOrEmpty()) {
                isServerConfigured = true
                loadDeviceGroups()
                mergeDeviceStatus()
                connectWebSocket()
                Toast.makeText(context, "自动登录成功", Toast.LENGTH_SHORT).show()
                true
            } else {
                ServerConfig.reset()
                false
            }
        } catch (_: Exception) {
            ServerConfig.reset()
            false
        }
    }

    fun tryAutoLogin() {
        scope.launch {
            try {
                val credentials = LoginStorage.getInstance().loadCredentials()
                if (credentials != null) {
                    ServerConfig.setServerAddress(credentials.serverAddress, credentials.serverPort)
                    // 步骤1：检测服务端 .env 凭据自动认证（公开路由，成功则无需本地账号密码登录）
                    val autoAuthResult = ApiService.getInstance().checkAuthConfig()
                    if (autoAuthResult.autoAuthSuccess == true && !autoAuthResult.token.isNullOrEmpty()) {
                        isServerConfigured = true
                        loadDeviceGroups()
                        mergeDeviceStatus()
                        connectWebSocket()
                    } else {
                        // 步骤2：使用本地保存的凭据登录
                        val loginResponse = ApiService.getInstance().login(
                            credentials.username, credentials.password
                        )
                        if (loginResponse.success) {
                            isServerConfigured = true
                            loadDeviceGroups()
                            mergeDeviceStatus()
                            connectWebSocket()
                        } else {
                            // 步骤3：本地凭据登录失败（保存的服务器地址可能已失效），
                            // 回退默认服务器 .env 凭据自动认证
                            val fallbackAuthed = tryDefaultServerAutoAuth()
                            if (fallbackAuthed) {
                                // 将保存凭据修正为默认服务器，保留原用户名密码，
                                // 避免下次启动再次对失效地址超时后才回退
                                LoginStorage.getInstance().saveCredentials(
                                    LoginCredentials(
                                        ServerConfig.DEFAULT_SERVER_ADDRESS,
                                        ServerConfig.DEFAULT_SERVER_PORT,
                                        credentials.username,
                                        credentials.password
                                    )
                                )
                            }
                        }
                    }
                } else {
                    // 无保存凭据：使用内置默认服务器地址尝试 .env 凭据自动认证（全新安装场景）
                    tryDefaultServerAutoAuth()
                }
            } catch (_: Exception) {
            } finally {
                isStartupLoading = false
            }
        }
    }

    LaunchedEffect(Unit) {
        val currentGroups = WebSocketService.deviceGroupsState.value
        if (isServerConfigured && currentGroups.isNotEmpty()) {
            deviceGroups = currentGroups
            totalGroups = currentGroups.size
            onlineDevices = currentGroups.count { !it.isOffline }
            isServerConnected = true
            mergeDeviceStatus()    // 新增：从服务端刷新最新状态
            connectWebSocket()
            isStartupLoading = false
        } else {
            tryAutoLogin()
        }
    }

    val lifecycleOwner = LocalLifecycleOwner.current

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                scope.launch {
                    try {
                        val result = ApiService.getInstance().getDeviceStatus()
                        val cachedStates = result.states
                        val onlineMap = result.online
                        if (cachedStates.isNotEmpty() || onlineMap.isNotEmpty()) {
                            val current = WebSocketService.deviceGroupsState.value
                            val updated = current.map { group ->
                                DeviceGroup().apply {
                                    id = group.id
                                    name = group.name
                                    displayName = group.displayName
                                    location = group.location
                                    groupName = group.groupName
                                    icon = group.icon
                                    hasControlUnit = group.hasControlUnit
                                    lowPower = group.lowPower
                                    units = group.units.map { unit ->
                                        DeviceUnit().apply {
                                            id = unit.id
                                            name = unit.name
                                            type = unit.type
                                            customIcon = unit.customIcon
                                            // 重建时保留模式字段（modeCapable 为持久标识）
                                            modeCapable = unit.modeCapable
                                            modeManual = unit.modeManual
                                            autoState = unit.autoState
                                            manualState = unit.manualState
                                            // 状态优先级：WS实时缓存（当前值） > /api/status缓存 > config初始值
                                            val live = WebSocketService.getCachedUnitState(unit.id)
                                            val cached = cachedStates[unit.id]
                                            status = when {
                                                live != null -> live
                                                !cached.isNullOrEmpty() && cached != "OFFLINE" -> cached
                                                else -> unit.status
                                            }
                                        }
                                    }.toMutableList()
                                    isOffline = group.units.any { u ->
                                        onlineMap[u.id] == false ||
                                            u.status.toString().uppercase() == "OFFLINE"
                                    }
                                }
                            }
                            WebSocketService.deviceGroupsState.value = updated
                        }
                    } catch (_: Exception) {
                    }
                }
                connectWebSocket()
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
        }
    }
    LaunchedEffect(isServerConnected) {
        if (!isServerConnected) return@LaunchedEffect
        while (true) {
            delay(30_000)
            try {
                val response = ApiService.getInstance().getDevices()
                if (response.success) {
                    val newGroups = response.data ?: emptyList()
                    // 有序比较：新增/删除/重排序（拖动排序）均触发刷新
                    val currentGroupNames = deviceGroups.map { it.groupName }
                    val currentUnitIds = deviceGroups.flatMap { it.units.map { u -> u.id } }
                    val newGroupNames = newGroups.map { it.groupName }
                    val newUnitIds = newGroups.flatMap { it.units.map { u -> u.id } }
                    if (newGroupNames != currentGroupNames || newUnitIds != currentUnitIds) {
                        loadDeviceGroups()
                        mergeDeviceStatus()
                    }
                }
            } catch (_: Exception) {
            }
        }
    }

    if (isStartupLoading) {
        Box(
            modifier = Modifier.fillMaxSize(),
            contentAlignment = Alignment.Center
        ) {
            CircularProgressIndicator()
        }
    } else if (!isServerConfigured) {
        ConfigurationPage(
            onConfigured = { serverIp, serverPort, username, password, canAutoAuth ->
                scope.launch {
                    try {
                        ServerConfig.setServerAddress(serverIp, serverPort.toIntOrNull() ?: 3000)
                        if (canAutoAuth) {
                            // .env 有凭据：直接服务端自动认证，免输入账号密码
                            val autoAuthResult = ApiService.getInstance().checkAuthConfig()
                            if (autoAuthResult.autoAuthSuccess == true &&
                                !autoAuthResult.token.isNullOrEmpty()
                            ) {
                                LoginStorage.getInstance().resetFailureRecord()
                                LoginStorage.getInstance().saveCredentials(
                                    LoginCredentials(
                                        serverIp, serverPort.toIntOrNull() ?: 3000,
                                        autoAuthResult.username ?: username, password
                                    )
                                )
                                isServerConfigured = true
                                loadDeviceGroups()
                                connectWebSocket()
                                Toast.makeText(context, "登录成功", Toast.LENGTH_SHORT).show()
                                return@launch
                            }
                            // 自动认证失败（探测结果过期或服务端 .env 已变更），回退账号密码登录
                            if (username.isBlank() || password.isBlank()) {
                                Toast.makeText(
                                    context, "自动认证失败，请输入用户名和密码", Toast.LENGTH_SHORT
                                ).show()
                                return@launch
                            }
                        }
                        val response = ApiService.getInstance().login(username, password)
                        if (response.success) {
                            LoginStorage.getInstance().resetFailureRecord()
                            LoginStorage.getInstance().saveCredentials(
                                LoginCredentials(serverIp, serverPort.toIntOrNull() ?: 3000, username, password)
                            )
                            isServerConfigured = true
                            loadDeviceGroups()
                            connectWebSocket()
                            Toast.makeText(context, "登录成功", Toast.LENGTH_SHORT).show()
                        } else {
                            Toast.makeText(context, response.message ?: "登录失败", Toast.LENGTH_SHORT).show()
                        }
                    } catch (e: Exception) {
                        Toast.makeText(context, "登录失败: ${e.message}", Toast.LENGTH_SHORT).show()
                    }
                }
            },
            isAccountLocked = isAccountLocked,
            remainingLockTime = remainingLockTime,
            remainingAttempts = remainingAttempts
        )
    } else {
        Box(modifier = Modifier.fillMaxSize()) {
            Column(modifier = Modifier.fillMaxSize().background(BackgroundColor)) {
                // 标题栏
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(60.dp)
                        .background(Color(0xFFF8F9FA))
                        .border(1.dp, DividerColor)
                        .padding(horizontal = 16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    IconButton(onClick = { showMenu = !showMenu }) {
                        Icon(Icons.Default.Menu, "菜单", tint = TextPrimary)
                    }
                    Text(
                        "AI智能控制助手",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                        color = TextPrimary,
                        modifier = Modifier.weight(1f),
                        textAlign = TextAlign.Center
                    )
                    Spacer(modifier = Modifier.width(48.dp))
                }

                // 下拉菜单
                if (showMenu) {
                    Box(
                        modifier = Modifier
                            .zIndex(100f)
                            .offset(x = 16.dp, y = (-8).dp)
                    ) {
                        Surface(
                            modifier = Modifier.width(120.dp),
                            shape = RoundedCornerShape(8.dp),
                            shadowElevation = 4.dp,
                            color = Color.White
                        ) {
                            Text(
                                "配置",
                                modifier = Modifier
                                    .clickable {
                                        showMenu = false
                                        showConfigDialog = true
                                    }
                                    .padding(12.dp)
                                    .fillMaxWidth(),
                                fontSize = 16.sp,
                                color = TextPrimary
                            )
                        }
                    }
                }

                // 顶部状态栏
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(40.dp)
                        .padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        "服务器: ${ServerConfig.getServerAddress()}",
                        fontSize = 12.sp,
                        color = TextSecondary
                    )
                    Spacer(modifier = Modifier.width(10.dp))
                    if (isServerConnected) {
                        Text("● 已连接", fontSize = 12.sp, color = SuccessColor)
                    } else {
                        Text("○ 未连接", fontSize = 12.sp, color = ErrorColor)
                    }
                }

                // 设备网格（长按卡片可拖拽排序，顺序持久化到服务端）
                LazyVerticalGrid(
                    state = deviceGridState,
                    columns = GridCells.Fixed(gridColumns),
                    modifier = Modifier
                        .weight(1f)
                        .padding(15.dp),
                    horizontalArrangement = Arrangement.spacedBy(15.dp),
                    verticalArrangement = Arrangement.spacedBy(15.dp)
                ) {
                    items(
                        deviceGroups,
                        key = { "${it.id}-${it.displayName}-${it.isOffline}" }
                    ) { group ->
                        val itemKey = "${group.id}-${group.displayName}-${group.isOffline}"
                        val isDragging = draggingGroupKey == itemKey
                        // 长按拖拽排序：拖动结束持久化到服务端 devices.json
                        Box(
                            modifier = (
                                if (isDragging) Modifier
                                else Modifier.animateItemPlacement()
                                )
                                .zIndex(if (isDragging) 1f else 0f)
                                .graphicsLayer {
                                    if (isDragging) {
                                        translationX = dragGroupOffset.x
                                        translationY = dragGroupOffset.y
                                        shadowElevation = 24f
                                        scaleX = 1.04f
                                        scaleY = 1.04f
                                    }
                                }
                                .pointerInput(itemKey) {
                                    detectDragGesturesAfterLongPress(
                                        onDragStart = {
                                            draggingGroupKey = itemKey
                                            dragGroupOffset = Offset.Zero
                                            pendingGroupMoveTo = -1
                                            groupOrderChanged = false
                                            hapticFeedback.performHapticFeedback(HapticFeedbackType.LongPress)
                                        },
                                        onDrag = { change, dragAmount ->
                                            change.consume()
                                            dragGroupOffset += dragAmount
                                            val currentKey = draggingGroupKey
                                                ?: return@detectDragGesturesAfterLongPress
                                            val layoutInfo = deviceGridState.layoutInfo
                                            val current = layoutInfo.visibleItemsInfo
                                                .firstOrNull { it.key == currentKey }
                                                ?: return@detectDragGesturesAfterLongPress
                                            // 等待上一次移动重组合生效，避免陈旧布局重复移动
                                            if (pendingGroupMoveTo != -1) {
                                                if (current.index == pendingGroupMoveTo) {
                                                    pendingGroupMoveTo = -1
                                                } else {
                                                    return@detectDragGesturesAfterLongPress
                                                }
                                            }
                                            val center = Offset(
                                                current.offset.x + dragGroupOffset.x + current.size.width / 2f,
                                                current.offset.y + dragGroupOffset.y + current.size.height / 2f
                                            )
                                            val target = layoutInfo.visibleItemsInfo.firstOrNull { item ->
                                                item.key != currentKey &&
                                                    center.x >= item.offset.x &&
                                                    center.x < item.offset.x + item.size.width &&
                                                    center.y >= item.offset.y &&
                                                    center.y < item.offset.y + item.size.height
                                            }
                                            if (target != null && target.index != current.index) {
                                                // 视觉补偿：移动到目标槽位后回拖偏移量，卡片跟随手指
                                                dragGroupOffset += Offset(
                                                    (current.offset.x - target.offset.x).toFloat(),
                                                    (current.offset.y - target.offset.y).toFloat()
                                                )
                                                pendingGroupMoveTo = target.index
                                                groupOrderChanged = true
                                                deviceGroups = deviceGroups.toMutableList()
                                                    .apply { add(target.index, removeAt(current.index)) }
                                            }
                                        },
                                        onDragEnd = {
                                            persistGroupOrder()
                                            draggingGroupKey = null
                                            dragGroupOffset = Offset.Zero
                                            pendingGroupMoveTo = -1
                                        },
                                        onDragCancel = {
                                            persistGroupOrder()
                                            draggingGroupKey = null
                                            dragGroupOffset = Offset.Zero
                                            pendingGroupMoveTo = -1
                                        }
                                    )
                                }
                        ) {
                            DeviceCard(
                            group = group,
                            onClick = {
                                if (group.groupName.isNotEmpty()) {
                                    onNavigateToDetail(group.groupName)
                                }
                            },
                            onToggleAll = {
                                scope.launch {
                                    try {
                                        val controlUnits = group.units.filter { it.type == "control" }
                                        val allControlOff = controlUnits.all {
                                            it.status.toString().uppercase() != "ON"
                                        }
                                        val cmd = if (allControlOff) "ON" else "OFF"
                                        controlUnits.forEach { unit ->
                                            ApiService.getInstance()
                                                .controlUnit(unit.id, cmd)
                                        }
                                        // 乐观更新：立即翻转本地状态，不重新加载全部设备
                                        val groups = WebSocketService.deviceGroupsState.value.toMutableList()
                                        val idx = groups.indexOfFirst { it.groupName == group.groupName }
                                        if (idx != -1) {
                                            val updatedUnits = groups[idx].units.map { unit ->
                                                if (unit.type == "control") {
                                                    DeviceUnit().apply {
                                                        id = unit.id; name = unit.name; type = unit.type
                                                        status = cmd; customIcon = unit.customIcon
                                                        // 重建时保留模式字段（modeCapable 为持久标识）
                                                        modeCapable = unit.modeCapable
                                                        modeManual = unit.modeManual
                                                        autoState = unit.autoState
                                                        manualState = unit.manualState
                                                    }
                                                } else unit
                                            }.toMutableList()
                                            groups[idx] = DeviceGroup().apply {
                                                id = groups[idx].id
                                                name = groups[idx].name
                                                displayName = groups[idx].displayName
                                                location = groups[idx].location
                                                units = updatedUnits
                                                groupName = groups[idx].groupName
                                                icon = groups[idx].icon
                                                hasControlUnit = groups[idx].hasControlUnit
                                                isOffline = groups[idx].isOffline
                                            }
                                            WebSocketService.deviceGroupsState.value = groups
                                        }
                                    } catch (e: Exception) {
                                        Toast.makeText(
                                            context, "操作失败: ${e.message}", Toast.LENGTH_SHORT
                                        ).show()
                                    }
                                }
                            }
                        )
                        }
                    }
                }

                // AI控制面板
                AiControlPanel(
                    inputText = aiInputText,
                    onInputChange = { aiInputText = it },
                    onSend = {
                        if (aiInputText.isNotBlank()) {
                            scope.launch {
                                isLoading = true
                                try {
                                    val response = ApiService.getInstance()
                                        .sendAiCommand(aiInputText)
                                    aiResult = if (response.success) {
                                        "AI已执行: $aiInputText"
                                    } else {
                                        "AI执行失败: ${response.message ?: "未知错误"}"
                                    }
                                    aiInputText = ""
                                    loadDeviceGroups()
                                } catch (e: Exception) {
                                    aiResult = "AI请求失败: ${e.message}"
                                } finally {
                                    isLoading = false
                                }
                            }
                        }
                    },
                    result = aiResult,
                    isLoading = isLoading
                )

                // 底部状态栏
                BottomStatusBar(
                    totalGroups = totalGroups,
                    onlineDevices = onlineDevices,
                    isConnected = isWsConnected
                )
            }

            // 配置对话框
            if (showConfigDialog) {
                ConfigDialog(
                    onDismiss = { showConfigDialog = false },
                    onSave = { ip, port, username, password, canAutoAuth ->
                        scope.launch {
                            try {
                                ServerConfig.setServerAddress(ip, port.toIntOrNull() ?: 3000)
                                if (canAutoAuth) {
                                    // .env 有凭据：直接服务端自动认证，免输入账号密码
                                    val autoAuthResult = ApiService.getInstance().checkAuthConfig()
                                    if (autoAuthResult.autoAuthSuccess == true &&
                                        !autoAuthResult.token.isNullOrEmpty()
                                    ) {
                                        LoginStorage.getInstance().saveCredentials(
                                            LoginCredentials(
                                                ip, port.toIntOrNull() ?: 3000,
                                                autoAuthResult.username ?: username, password
                                            )
                                        )
                                        showConfigDialog = false
                                        loadDeviceGroups()
                                        connectWebSocket()
                                        Toast.makeText(
                                            context, "配置已更新", Toast.LENGTH_SHORT
                                        ).show()
                                        return@launch
                                    }
                                    // 自动认证失败（探测结果过期或服务端 .env 已变更），回退账号密码登录
                                    if (username.isBlank() || password.isBlank()) {
                                        Toast.makeText(
                                            context,
                                            "自动认证失败，请重新配置并输入用户名和密码",
                                            Toast.LENGTH_SHORT
                                        ).show()
                                        return@launch
                                    }
                                }
                                val response = ApiService.getInstance()
                                    .login(username, password)
                                if (response.success) {
                                    LoginStorage.getInstance().saveCredentials(
                                        LoginCredentials(ip, port.toIntOrNull() ?: 3000, username, password)
                                    )
                                    showConfigDialog = false
                                    loadDeviceGroups()
                                    connectWebSocket()
                                    Toast.makeText(context, "配置已更新", Toast.LENGTH_SHORT).show()
                                } else {
                                    Toast.makeText(
                                        context, response.message ?: "配置失败", Toast.LENGTH_SHORT
                                    ).show()
                                }
                            } catch (e: Exception) {
                                Toast.makeText(
                                    context, "配置失败: ${e.message}", Toast.LENGTH_SHORT
                                ).show()
                            }
                        }
                    }
                )
            }
        }
    }
}

@Composable
private fun DeviceCard(
    group: DeviceGroup,
    onClick: () -> Unit,
    onToggleAll: () -> Unit
) {
    // 6.3 设备组前端显示规则：
    //   全部control单元ON → 绿色 100%
    //   部分control单元ON → 橙色 100%
    //   全部control单元OFF → 黑色 100%
    //   任一control单元离线 → 灰色 60%
    val controlUnits = group.units.filter { it.type == "control" }
    val hasControlUnits = controlUnits.isNotEmpty()
    val allControlOn = hasControlUnits && controlUnits.all {
        it.status.toString().uppercase() == "ON"
    }
    val someControlOn = hasControlUnits && controlUnits.any {
        it.status.toString().uppercase() == "ON"
    } && !allControlOn

    val cardAlpha = if (group.isOffline) 0.60f else 1.0f

    val bgColor = when {
        group.isOffline -> Color(0xFF9E9E9E)    // 灰度化：离线状态
        allControlOn -> Color(0xFF4CAF50)        // 绿色：全部ON（100%）
        someControlOn -> Color(0xFFFF9800)       // 橙色：部分ON（100%）
        hasControlUnits -> Color(0xFF000000)     // 黑色：全部OFF（100%）
        else -> Color(0xFF757575)                // 无control单元：中性灰
    }

    Card(
        modifier = Modifier
            .fillMaxWidth()
            //.height(140.dp)
            .clickable(onClick = onClick),
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = CardBackground),
        elevation = CardDefaults.cardElevation(defaultElevation = 4.dp)
    ) {
        Column(
            modifier = Modifier.alpha(cardAlpha)
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(80.dp)
                    .background(
                        bgColor,
                        RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp)
                    ),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    group.icon.ifEmpty { getIconByKey(group.groupName) },
                    fontSize = 32.sp
                )

                if (group.hasControlUnit && !group.isOffline) {
                    IconButton(
                        onClick = onToggleAll,
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .padding(12.dp)
                    ) {
                        Text("🔘", fontSize = 24.sp)
                    }
                }

                // 低功耗/节能设备标识：显示在设备组卡片右上角
                if (group.lowPower) {
                    Text(
                        "🍃 低功耗节能",
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color(0xFF28A745),
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .padding(8.dp)
                            .background(Color.White.copy(alpha = 0.92f), RoundedCornerShape(10.dp))
                            .padding(horizontal = 6.dp, vertical = 3.dp)
                    )
                }
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        group.displayName.ifEmpty { group.groupName },
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.weight(1f)
                    )
                    if (group.location.isNotEmpty()) {
                        Text(
                            "📍 ${group.location}",
                            fontSize = 11.sp,
                            color = TextSecondary
                        )
                    }
                }

                if (group.isOffline) {
                    Text(
                        "⚠ 离线",
                        fontSize = 10.sp,
                        color = ErrorColor,
                        modifier = Modifier.padding(top = 2.dp)
                    )
                } else {
                    val stateUnits = group.units.filter { it.type == "state" }
                    stateUnits.forEach { unit ->
                        val stateVal = unit.status.toString()
                        if (stateVal.isNotEmpty() && stateVal != "OFFLINE") {
                            Text(
                                "${unit.name}: $stateVal",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold, 
                                color = SuccessColor,
                                modifier = Modifier.padding(top = 2.dp),
                                maxLines = 1
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun AiControlPanel(
    inputText: String,
    onInputChange: (String) -> Unit,
    onSend: () -> Unit,
    result: String,
    isLoading: Boolean
) {
    val context = LocalContext.current
        var showMicPrompt by remember { mutableStateOf(false) }
        var isVoiceRecording by remember { mutableStateOf(false) }

   
    // ── 语音识别：Google Intent 优先，无服务时回落 SpeechRecognizer ──
    val googleAvailable = remember {
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .resolveActivity(context.packageManager) != null
    }

    val speechLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartActivityForResult()
    ) { activityResult ->
        when {
            activityResult.resultCode == android.app.Activity.RESULT_OK -> {
                val matches = activityResult.data?.getStringArrayListExtra(
                    RecognizerIntent.EXTRA_RESULTS
                )
                val spokenText = matches?.firstOrNull() ?: ""
                if (spokenText.isNotEmpty()) {
                    val newText = if (inputText.isNotEmpty()) "$inputText $spokenText" else spokenText
                    onInputChange(newText)
                }
            }
            activityResult.resultCode == RecognizerIntent.RESULT_AUDIO_ERROR ->
                Toast.makeText(context, "麦克风错误，请检查麦克风是否可用", Toast.LENGTH_SHORT).show()
            activityResult.resultCode == RecognizerIntent.RESULT_NETWORK_ERROR ->
                Toast.makeText(context, "网络错误，语音识别需要网络连接", Toast.LENGTH_SHORT).show()
            activityResult.resultCode == RecognizerIntent.RESULT_NO_MATCH ->
                Toast.makeText(context, "未识别到语音内容，请重试", Toast.LENGTH_SHORT).show()
            activityResult.resultCode == RecognizerIntent.RESULT_CLIENT_ERROR ->
                Toast.makeText(context, "语音识别服务异常，请重试", Toast.LENGTH_SHORT).show()
        }
    }

   val asrHelper = remember { HuaweiAsrHelper(context) }
DisposableEffect(Unit) {
    onDispose { asrHelper.destroy() }
}


    fun launchGoogleSpeech() {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            putExtra(RecognizerIntent.EXTRA_PROMPT, "说出指令...")
        }
        try {
            speechLauncher.launch(intent)
            
        } catch (e: Exception) {
            Toast.makeText(context, "语音识别不可用", Toast.LENGTH_SHORT).show()
        }
    }

   fun launchHuaweiSpeech() {
    isVoiceRecording = true
    showMicPrompt = true
    Log.d("Speech", ">>> 进入 launchHuaweiSpeech（ML Kit ASR）")
    try {
        asrHelper.startListening(
            onResult = { spokenText ->
                showMicPrompt = false
                val newText = if (inputText.isNotEmpty()) "$inputText $spokenText" else spokenText
                onInputChange(newText)
                // 自然完成时不做自动发送，松手时统一发送
            },
            onError = { msg ->
                showMicPrompt = false
               isVoiceRecording = false
               Toast.makeText(context, msg, Toast.LENGTH_SHORT).show()
            },
            onStateChange = { state ->
                when (state) {
                    HuaweiAsrHelper.AsrState.LISTENING -> {
                        showMicPrompt = true
                    }
                    HuaweiAsrHelper.AsrState.SPEAKING -> {
                        showMicPrompt = true
                    }
                }
            }
        )
    } catch (e: Exception) {
        showMicPrompt = false
        isVoiceRecording = false
        Log.e("Speech", "ML Kit ASR 异常: ${e.message}", e)
        Toast.makeText(context, "语音识别启动失败: ${e.message}", Toast.LENGTH_SHORT).show()
    }
}

    fun releaseVoiceAndSend() {
        if (!isVoiceRecording) return
        val recognizedText = asrHelper.stopListening()
        isVoiceRecording = false
        showMicPrompt = false
        if (recognizedText.isNotEmpty()) {
            onInputChange(recognizedText)
            onSend()
        }
    }

    // 录音权限请求
    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            if (googleAvailable) launchGoogleSpeech() else launchHuaweiSpeech()
        } else {
            Toast.makeText(context, "需要麦克风权限才能使用语音识别", Toast.LENGTH_SHORT).show()
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(SurfaceColor, RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp))
            .padding(15.dp)
    ) {
        Text(
            "AI语音文字控制",
            fontSize = 16.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(bottom = 15.dp)
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            // 麦克风按钮 - 长按录音，松开发送
            Box(
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .background(if (isVoiceRecording) Color(0xFFCC0000) else PrimaryColor)
                    .pointerInput(Unit) {
                        detectTapGestures(
                            onPress = {
                                if (ContextCompat.checkSelfPermission(
                                        context, Manifest.permission.RECORD_AUDIO
                                    ) == android.content.pm.PackageManager.PERMISSION_GRANTED
                                ) {
                                    if (googleAvailable) launchGoogleSpeech() else launchHuaweiSpeech()
                                } else {
                                    permissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                                }
                                tryAwaitRelease()
                                if (!googleAvailable) {
                                    releaseVoiceAndSend()
                                }
                            }
                        )
                    },
                contentAlignment = Alignment.Center
            ) {
                Text("🎤", fontSize = 22.sp)
            }

            Spacer(modifier = Modifier.width(8.dp))

            OutlinedTextField(
                value = inputText,
                onValueChange = onInputChange,
                modifier = Modifier.weight(1f),
                placeholder = { Text("请输入语音或文字指令...", color = TextHint) },
                singleLine = true,
                enabled = !isLoading,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { onSend() }),
                shape = RoundedCornerShape(8.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = PrimaryColor,
                    unfocusedBorderColor = DividerColor
                )
            )
            Spacer(modifier = Modifier.width(8.dp))
            // 发送按钮
            IconButton(
                onClick = onSend,
                enabled = !isLoading,
                modifier = Modifier
                    .size(48.dp)
                    .clip(CircleShape)
                    .background(PrimaryColor)
            ) {
                if (isLoading) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(24.dp),
                        color = Color.White,
                        strokeWidth = 2.dp
                    )
                } else {
                    Icon(Icons.Default.Send, "发送", tint = Color.White)
                }
            }
        }

        if (result.isNotEmpty()) {
            Text(
                result,
                fontSize = 13.sp,
                color = if (result.contains("失败")) ErrorColor else SuccessColor,
                modifier = Modifier.padding(top = 10.dp)
            )
        }
    }
}

@Composable
private fun BottomStatusBar(
    totalGroups: Int,
    onlineDevices: Int,
    isConnected: Boolean
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(30.dp)
            .background(Color(0xFFF8F9FA))
            .padding(horizontal = 20.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text("设备组数: ", fontSize = 11.sp, color = TextSecondary)
        Text("$totalGroups", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = TextPrimary)

        Spacer(modifier = Modifier.width(10.dp))

        Text("在线设备: ", fontSize = 11.sp, color = TextSecondary)
        Text("$onlineDevices", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = TextPrimary)

        Spacer(modifier = Modifier.width(10.dp))

        Text("控制连接: ", fontSize = 11.sp, color = TextSecondary)
        if (isConnected) {
            Text("已连接", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = SuccessColor)
        } else {
            Text("未连接", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = ErrorColor)
        }
    }
}

// 配置界面服务端 .env 认证配置探测状态
private enum class AuthProbeStatus { IDLE, PROBING, AUTO_AUTH, MANUAL_REQUIRED, UNREACHABLE }

// 配置界面服务端 .env 认证配置探测提示（配置页与配置弹窗共用）
@Composable
private fun AuthProbeHint(status: AuthProbeStatus) {
    when (status) {
        AuthProbeStatus.PROBING -> Text(
            "正在检测服务端认证配置...",
            fontSize = 12.sp, color = TextSecondary,
            modifier = Modifier.padding(bottom = 12.dp)
        )
        AuthProbeStatus.AUTO_AUTH -> Text(
            "✓ 服务端已配置自动认证，无需输入密码，点击保存即可登录",
            fontSize = 12.sp, color = SuccessColor,
            modifier = Modifier.padding(bottom = 12.dp)
        )
        AuthProbeStatus.MANUAL_REQUIRED -> Text(
            "服务端未配置自动认证，请输入用户名和密码",
            fontSize = 12.sp, color = Color(0xFFE67E22),
            modifier = Modifier.padding(bottom = 12.dp)
        )
        AuthProbeStatus.UNREACHABLE -> Text(
            "无法连接服务器，请检查地址和端口",
            fontSize = 12.sp, color = ErrorColor,
            modifier = Modifier.padding(bottom = 12.dp)
        )
        AuthProbeStatus.IDLE -> { }
    }
}

@Composable
private fun ConfigurationPage(
    onConfigured: (String, String, String, String, Boolean) -> Unit,
    isAccountLocked: Boolean,
    remainingLockTime: Long,
    remainingAttempts: Int
) {
    var serverIp by remember { mutableStateOf("") }
    var serverPort by remember { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    // 服务端 .env 认证配置探测状态
    var probeStatus by remember { mutableStateOf(AuthProbeStatus.IDLE) }

    // 输入服务器地址/端口后防抖探测服务端 .env 认证配置
    // （LaunchedEffect key 变化自动取消旧协程，天然实现防抖与过期响应丢弃）
    LaunchedEffect(serverIp, serverPort) {
        val ip = serverIp.trim()
        if (ip.isEmpty()) {
            probeStatus = AuthProbeStatus.IDLE
            return@LaunchedEffect
        }
        val port = serverPort.trim().ifBlank { "3002" }.toIntOrNull() ?: return@LaunchedEffect
        probeStatus = AuthProbeStatus.PROBING
        delay(600)
        val result = ApiService.getInstance().probeAuthConfig(ip, port)
        if (result.autoAuthSuccess == true && !result.token.isNullOrEmpty()) {
            probeStatus = AuthProbeStatus.AUTO_AUTH
            // 自动填入服务端 .env 认证用户名
            val envUser = result.username ?: ""
            if (envUser.isNotEmpty()) {
                username = envUser
            }
        } else if (result.code == 200) {
            probeStatus = AuthProbeStatus.MANUAL_REQUIRED
        } else {
            probeStatus = AuthProbeStatus.UNREACHABLE
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Spacer(modifier = Modifier.height(80.dp))

        Icon(
            Icons.Default.Send,
            contentDescription = null,
            modifier = Modifier.size(80.dp),
            tint = PrimaryColor
        )

        Text(
            "AI-IoT设备控制系统",
            fontSize = 24.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(vertical = 30.dp)
        )

        Surface(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp),
            shape = RoundedCornerShape(12.dp),
            color = Color(0xFFF5F5F5)
        ) {
            Column(modifier = Modifier.padding(20.dp)) {
                Text(
                    "登录", fontSize = 18.sp, fontWeight = FontWeight.Medium,
                    modifier = Modifier.padding(bottom = 20.dp)
                )

                OutlinedTextField(
                    value = serverIp,
                    onValueChange = { serverIp = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("服务端IP地址或域名", color = TextHint) },
                    singleLine = true,
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(15.dp))

                OutlinedTextField(
                    value = serverPort,
                    onValueChange = { serverPort = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("服务端口号 (默认3002)", color = TextHint) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(15.dp))

                // 服务端 .env 认证配置探测提示
                AuthProbeHint(probeStatus)

                OutlinedTextField(
                    value = username,
                    onValueChange = { username = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("用户名", color = TextHint) },
                    singleLine = true,
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(15.dp))

                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = {
                    Text(
                        if (probeStatus == AuthProbeStatus.AUTO_AUTH) "无需密码（服务端自动认证）" else "密码",
                        color = TextHint
                    )
                },
                    singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    shape = RoundedCornerShape(8.dp)
                )

                if (isAccountLocked) {
                    val mins = remainingLockTime / 60000
                    val secs = (remainingLockTime % 60000) / 1000
                    Spacer(modifier = Modifier.height(15.dp))
                    Text(
                        "账户已锁定，请${mins}分${secs}秒后再试",
                        fontSize = 12.sp,
                        color = ErrorColor
                    )
                } else if (remainingAttempts < 5) {
                    Spacer(modifier = Modifier.height(15.dp))
                    Text(
                        "剩余尝试次数: $remainingAttempts",
                        fontSize = 12.sp,
                        color = ErrorColor
                    )
                }

                Spacer(modifier = Modifier.height(20.dp))

                Button(
                    onClick = {
                        val port = serverPort.ifBlank { "3002" }
                        onConfigured(
                            serverIp, port, username, password,
                            probeStatus == AuthProbeStatus.AUTO_AUTH
                        )
                    },
                    enabled = !isAccountLocked &&
                        serverIp.isNotBlank() &&
                        (probeStatus == AuthProbeStatus.AUTO_AUTH ||
                            (username.isNotBlank() && password.isNotBlank())),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(50.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (isAccountLocked) TextHint else PrimaryColor
                    ),
                    shape = RoundedCornerShape(8.dp)
                ) {
                    Text(
                        if (isAccountLocked) "账户已锁定" else "登录",
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Medium
                    )
                }
            }
        }
        Spacer(modifier = Modifier.height(80.dp))
    }
}

@Composable
private fun ConfigDialog(
    onDismiss: () -> Unit,
    onSave: (String, String, String, String, Boolean) -> Unit
) {
    var ip by remember { mutableStateOf(ServerConfig.getRawAddress()) }
    var port by remember { mutableStateOf(ServerConfig.getRawPort().toString()) }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    // 服务端 .env 认证配置探测状态
    var probeStatus by remember { mutableStateOf(AuthProbeStatus.IDLE) }

    // 输入服务器地址/端口后防抖探测服务端 .env 认证配置
    // （LaunchedEffect key 变化自动取消旧协程，天然实现防抖与过期响应丢弃）
    LaunchedEffect(ip, port) {
        val address = ip.trim()
        if (address.isEmpty()) {
            probeStatus = AuthProbeStatus.IDLE
            return@LaunchedEffect
        }
        val portNum = port.trim().ifBlank { "3002" }.toIntOrNull() ?: return@LaunchedEffect
        probeStatus = AuthProbeStatus.PROBING
        delay(600)
        val result = ApiService.getInstance().probeAuthConfig(address, portNum)
        if (result.autoAuthSuccess == true && !result.token.isNullOrEmpty()) {
            probeStatus = AuthProbeStatus.AUTO_AUTH
            // 自动填入服务端 .env 认证用户名
            val envUser = result.username ?: ""
            if (envUser.isNotEmpty()) {
                username = envUser
            }
        } else if (result.code == 200) {
            probeStatus = AuthProbeStatus.MANUAL_REQUIRED
        } else {
            probeStatus = AuthProbeStatus.UNREACHABLE
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(OverlayColor)
            .zIndex(200f),
        contentAlignment = Alignment.Center
    ) {
        Surface(
            modifier = Modifier.widthIn(max = 400.dp),
            shape = RoundedCornerShape(12.dp),
            color = Color.White,
            shadowElevation = 8.dp
        ) {
            Column(modifier = Modifier.padding(30.dp)) {
                Text(
                    "配置", fontSize = 20.sp, fontWeight = FontWeight.Bold,
                    modifier = Modifier.padding(bottom = 30.dp)
                )

                OutlinedTextField(
                    value = ip,
                    onValueChange = { ip = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("服务端IP地址或域名", color = TextHint) },
                    singleLine = true,
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(15.dp))

                OutlinedTextField(
                    value = port,
                    onValueChange = { port = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("服务端口号 (默认3002)", color = TextHint) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(15.dp))

                // 服务端 .env 认证配置探测提示
                AuthProbeHint(probeStatus)

                OutlinedTextField(
                    value = username,
                    onValueChange = { username = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("用户名", color = TextHint) },
                    singleLine = true,
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(15.dp))

                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = {
                    Text(
                        if (probeStatus == AuthProbeStatus.AUTO_AUTH) "无需密码（服务端自动认证）" else "密码",
                        color = TextHint
                    )
                },
                    singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    shape = RoundedCornerShape(8.dp)
                )
                Spacer(modifier = Modifier.height(20.dp))

                Row(modifier = Modifier.fillMaxWidth()) {
                    OutlinedButton(
                        onClick = onDismiss,
                        modifier = Modifier
                            .weight(1f)
                            .height(50.dp),
                        shape = RoundedCornerShape(8.dp)
                    ) {
                        Text("取消", fontSize = 16.sp)
                    }
                    Spacer(modifier = Modifier.width(12.dp))
                    Button(
                        onClick = {
                            val p = port.ifBlank { "3002" }
                            onSave(
                                ip, p, username, password,
                                probeStatus == AuthProbeStatus.AUTO_AUTH
                            )
                        },
                        enabled = ip.isNotBlank() &&
                            (probeStatus == AuthProbeStatus.AUTO_AUTH ||
                                (username.isNotBlank() && password.isNotBlank())),
                        modifier = Modifier
                            .weight(1f)
                            .height(50.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = PrimaryColor),
                        shape = RoundedCornerShape(8.dp)
                    ) {
                        Text("保存", fontSize = 16.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }
        }
    }
}