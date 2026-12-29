package com.mh.ai_iot_android.ui.screen

import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.ExperimentalFoundationApi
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
//import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentWidth
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Divider
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
//import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.mh.ai_iot_android.config.getIconByKey
import com.mh.ai_iot_android.model.DeviceGroup
import com.mh.ai_iot_android.model.DeviceUnit
import com.mh.ai_iot_android.model.Schedule
import com.mh.ai_iot_android.model.ScheduleRequest
import com.mh.ai_iot_android.model.ScheduleType
import com.mh.ai_iot_android.model.ScheduleUtil
import com.mh.ai_iot_android.service.ApiService
import com.mh.ai_iot_android.service.ScheduleService
import com.mh.ai_iot_android.service.StateUpdateMessage
import com.mh.ai_iot_android.service.WebSocketService
import com.mh.ai_iot_android.ui.theme.DividerColor
import com.mh.ai_iot_android.ui.theme.ErrorColor
import com.mh.ai_iot_android.ui.theme.PrimaryColor
import com.mh.ai_iot_android.ui.theme.SecondaryColor
import com.mh.ai_iot_android.ui.theme.SuccessColor
import com.mh.ai_iot_android.ui.theme.TextHint
import com.mh.ai_iot_android.ui.theme.TextPrimary
import com.mh.ai_iot_android.ui.theme.TextSecondary
import com.mh.ai_iot_android.util.ScreenAdaptUtil
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun DeviceDetailScreen(
    groupName: String,
    onNavigateBack: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var deviceGroup by remember { mutableStateOf(DeviceGroup()) }
    var deviceUnits by remember { mutableStateOf<List<DeviceUnit>>(emptyList()) }
    var isLoading by remember { mutableStateOf(true) }
    var loadError by remember { mutableStateOf("") }
    var showMenu by remember { mutableStateOf(false) }
    var gridColumns by remember { mutableIntStateOf(ScreenAdaptUtil.getDeviceUnitColumns(context)) }

    // ===== 设备单元卡片长按拖拽排序 =====
    val unitGridState = rememberLazyGridState()
    val hapticFeedback = LocalHapticFeedback.current
    var draggingUnitId by remember { mutableStateOf<String?>(null) }
    var dragUnitOffset by remember { mutableStateOf(Offset.Zero) }
    var pendingUnitMoveTo by remember { mutableIntStateOf(-1) }
    var unitOrderChanged by remember { mutableStateOf(false) }

    // 拖拽结束后持久化单元顺序到服务端 devices.json。
    // 服务端要求 order 恰好覆盖该组全部单元（含界面上隐藏的心跳单元）：
    // 隐藏单元保留原槽位，可见单元按拖拽后的顺序依次填充可见槽位。
    fun persistUnitOrder() {
        if (!unitOrderChanged) return
        unitOrderChanged = false
        val displayedIds = deviceUnits.map { it.id }
        val fullUnits = deviceGroup.units
        val displayedSet = displayedIds.toSet()
        val fullOrder = mutableListOf<String>()
        var di = 0
        for (u in fullUnits) {
            if (displayedSet.contains(u.id)) {
                if (di < displayedIds.size) {
                    fullOrder.add(displayedIds[di])
                    di++
                }
            } else {
                fullOrder.add(u.id)
            }
        }
        if (fullOrder.size != fullUnits.size || di != displayedIds.size) return
        // 同步本地全量顺序，保持后续拖拽与 WS 更新一致
        val idToUnit = fullUnits.associateBy { it.id }
        val newFullUnits = fullOrder.mapNotNull { idToUnit[it] }.toMutableList()
        val targetGroupName = deviceGroup.groupName.ifEmpty { groupName }
        deviceGroup = DeviceGroup().apply {
            id = deviceGroup.id
            name = deviceGroup.name
            displayName = deviceGroup.displayName
            location = deviceGroup.location
            units = newFullUnits
            this.groupName = deviceGroup.groupName
            icon = deviceGroup.icon
            hasControlUnit = deviceGroup.hasControlUnit
            lowPower = deviceGroup.lowPower
            isOffline = deviceGroup.isOffline
        }
        scope.launch {
            try {
                val response = ApiService.getInstance()
                    .reorderDeviceUnits(targetGroupName, fullOrder)
                if (!response.success) {
                    Toast.makeText(context, "保存单元排序失败: ${response.message}", Toast.LENGTH_SHORT).show()
                }
            } catch (e: Exception) {
                Toast.makeText(context, "保存单元排序失败: ${e.message}", Toast.LENGTH_SHORT).show()
            }
        }
    }

    var showScheduleList by remember { mutableStateOf(false) }
    var showScheduleEdit by remember { mutableStateOf(false) }
    var selectedUnitForSchedule by remember { mutableStateOf<DeviceUnit?>(null) }
    var allSchedules by remember { mutableStateOf<List<Schedule>>(emptyList()) }

    // data / text 编辑弹窗状态
    var editingDataUnit by remember { mutableStateOf<DeviceUnit?>(null) }
    var editingTextUnit by remember { mutableStateOf<DeviceUnit?>(null) }

    // 待确认切换手动/自动模式的单元（切手动会挂起自动流程，需用户确认）
    var pendingModeUnit by remember { mutableStateOf<DeviceUnit?>(null) }

    // 更新本地单元模式（true=手动，false=自动），用于切换按钮的乐观更新与失败回滚
    fun updateUnitMode(unitId: String, manual: Boolean) {
        deviceUnits = deviceUnits.map { u ->
            if (u.id == unitId) {
                DeviceUnit().apply {
                    id = u.id
                    name = u.name
                    type = u.type
                    status = u.status
                    customIcon = u.customIcon
                    modeCapable = u.modeCapable
                    modeManual = manual
                    autoState = u.autoState
                    manualState = u.manualState
                }
            } else u
        }
    }

    fun loadDeviceGroupDetails() {
        scope.launch {
            isLoading = true
            loadError = ""
            try {
                val response = ApiService.getInstance().getDevices()
                if (response.success) {
                    val groups = response.data ?: emptyList()
                    val found = groups.find {
                        it.groupName == groupName ||
                            it.name == groupName ||
                            it.displayName == groupName
                    }
                    if (found != null) {
                        // 从全局 WebSocket 状态合并实时值
                        val globalGroup = WebSocketService.deviceGroupsState.value
                            .find { it.id == found.id || it.groupName == groupName }
                        val mergedUnits: List<DeviceUnit> = if (globalGroup != null) {
                            found.units.map { configUnit ->
                                globalGroup.units.find { it.id == configUnit.id }?.let { live ->
                                    DeviceUnit().apply {
                                        id = configUnit.id
                                        name = configUnit.name
                                        type = configUnit.type
                                        status = live.status
                                        customIcon = configUnit.customIcon
                                        // 模式字段以配置为准（实时状态只含 status，不含模式）
                                        modeCapable = configUnit.modeCapable
                                        modeManual = configUnit.modeManual
                                        autoState = configUnit.autoState
                                        manualState = configUnit.manualState
                                    }
                                } ?: configUnit
                            }
                        } else {
                            found.units
                        }
                        deviceGroup = found
                        // 心跳单元是系统内部离线信号源，不在设备单元列表中显示
                        deviceUnits = mergedUnits.filter { it.type != "heartbeat" }
                        deviceGroup.isOffline = globalGroup?.isOffline ?: false
                    } else {
                        loadError = "未找到设备组: $groupName"
                    }
                } else {
                    loadError = response.message ?: "加载失败"
                }
            } catch (e: Exception) {
                loadError = e.message ?: "加载失败"
            } finally {
                isLoading = false
            }
        }
    }

    fun registerStateListener(): ((StateUpdateMessage) -> Unit) {
        val listener: (StateUpdateMessage) -> Unit = { message ->
            val unitId = message.device.unit
            val isCurrentGroup = deviceUnits.any { it.id == unitId }
            if (isCurrentGroup) {
                val normalizedState = WebSocketService.normalizeStateValue(message.state)
                deviceUnits = deviceUnits.map { unit ->
                    if (unit.id == unitId) {
                        DeviceUnit().apply {
                            id = unit.id
                            name = unit.name
                            type = unit.type
                            status = normalizedState
                            customIcon = unit.customIcon
                            // 重建时保留模式字段，避免实时状态刷新丢失手动/自动模式
                            modeCapable = unit.modeCapable
                            modeManual = unit.modeManual
                            autoState = unit.autoState
                            manualState = unit.manualState
                        }
                    } else unit
                }
                // 使用全局状态计算离线判定，避免本地 stale 数据影响判定
                // 心跳单元是 V12 统一离线信号源，心跳 OFFLINE 优先判定
                val globalGroup = WebSocketService.deviceGroupsState.value
                    .find { it.groupName == groupName || it.id == groupName }
                val globalHeartbeatOffline = globalGroup?.units?.any {
                    it.type == "heartbeat" && it.status.toString().uppercase() == "OFFLINE"
                } ?: false
                val globalStateUnits = globalGroup?.units?.filter { it.type == "state" } ?: emptyList()
                val unitType = deviceUnits.find { it.id == unitId }?.type
                val isControlOffline = (unitType == "control") &&
                    (message.device.online == false || normalizedState == "OFFLINE")
                val stateAllOffline = if (isControlOffline) false else {
                    globalStateUnits.isNotEmpty() && globalStateUnits.all {
                        it.status.toString().uppercase() == "OFFLINE"
                    }
                }
                deviceGroup.isOffline = globalHeartbeatOffline || isControlOffline || stateAllOffline
            }
        }
        val wsService = WebSocketService.getInstance()
        wsService.addStateListener(listener)
        return listener
    }

DisposableEffect(groupName) {
    val detailListener = registerStateListener()

    scope.launch {
        loadDeviceGroupDetails()
        try {
            val response = ScheduleService.getInstance().getAllSchedules()
            if (response.code == 200) {
                allSchedules = response.schedules.values.toList()
            }
        } catch (_: Exception) {}
    }

    onDispose {
        WebSocketService.getInstance().removeStateListener(detailListener)
    }
}

    Scaffold(
        topBar = {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(SecondaryColor)
                    .padding(top = 12.dp)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Surface(
                        modifier = Modifier
                            .size(44.dp)
                            .clickable(onClick = onNavigateBack),
                        shape = RoundedCornerShape(12.dp),
                        color = Color.White,
                        shadowElevation = 4.dp
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(Icons.Default.ArrowBack, "返回", tint = Color(0xFF1A1A1A))
                        }
                    }
                    Spacer(modifier = Modifier.width(12.dp))

                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            deviceGroup.displayName.ifEmpty { groupName },
                            fontSize = 20.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White
                        )
                        Text(
                            "设备ID: ${deviceGroup.id.ifEmpty { groupName }}",
                            fontSize = 12.sp,
                            color = Color.White.copy(alpha = 0.8f)
                        )
                    }

                    Box {
                        Surface(
                            modifier = Modifier
                                .size(44.dp)
                                .clickable { showMenu = !showMenu },
                            shape = RoundedCornerShape(12.dp),
                            color = Color.White,
                            shadowElevation = 4.dp
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(
                                    Icons.Default.KeyboardArrowDown, "菜单",
                                    tint = Color(0xFF1A1A1A)
                                )
                            }
                        }

                        if (showMenu) {
                            Surface(
                                modifier = Modifier
                                    .width(160.dp)
                                    .offset(y = 52.dp)
                                    .align(Alignment.TopEnd)
                                    .zIndex(100f),
                                shape = RoundedCornerShape(12.dp),
                                shadowElevation = 8.dp,
                                color = Color.White
                            ) {
                                Row(
                                    modifier = Modifier
                                        .clickable {
                                            showMenu = false
                                            showScheduleList = true
                                        }
                                        .padding(12.dp)
                                        .fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text("定时任务", fontSize = 16.sp, color = TextPrimary)
                                }
                            }
                        }
                    }
                }
            }
        }
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .background(SecondaryColor)
        ) {
            // 顶部状态栏
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column {
                    Text(
                        "设备组数: ${deviceUnits.size}", fontSize = 11.sp, color = Color.White
                    )
                    Text(
                        // 统计 control 和 state 类型
                        "在线设备: ${deviceUnits.count { (it.type == "control" || it.type == "state") && it.status.toString() != "OFFLINE" }}",
                        fontSize = 11.sp, color = Color.White
                    )
                }
                Column(horizontalAlignment = Alignment.End) {
                    Text(
                        "控制连接: ${if (deviceGroup.isOffline) "未知" else "在线"}",
                        fontSize = 11.sp, color = Color.White
                    )
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("状态: ", fontSize = 11.sp, color = Color.White)
                        Box(
                            modifier = Modifier
                                .size(8.dp)
                                .clip(CircleShape)
                                .background(
                                    if (deviceGroup.isOffline) ErrorColor else SuccessColor
                                )
                        )
                    }
                }
            }

            // 内容区域
            when {
                isLoading -> {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            CircularProgressIndicator(color = PrimaryColor)
                            Spacer(modifier = Modifier.height(15.dp))
                            Text("加载设备信息中...", fontSize = 14.sp, color = TextSecondary)
                        }
                    }
                }

                loadError.isNotEmpty() -> {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("加载失败", fontSize = 16.sp, fontWeight = FontWeight.Bold,
                                color = ErrorColor)
                            Text(loadError, fontSize = 14.sp, color = TextSecondary)
                            Spacer(modifier = Modifier.height(20.dp))
                            Button(
                                onClick = { loadDeviceGroupDetails() },
                                colors = ButtonDefaults.buttonColors(containerColor = PrimaryColor)
                            ) {
                                Text("重试")
                            }
                        }
                    }
                }

                deviceUnits.isEmpty() -> {
                    Box(
                        modifier = Modifier.fillMaxSize(),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("暂无设备单元", fontSize = 16.sp, fontWeight = FontWeight.Bold,
                                color = TextSecondary)
                            Text("该设备组暂无可用设备单元", fontSize = 14.sp, color = TextHint)
                        }
                    }
                }

                else -> {
                    LazyVerticalGrid(
                        state = unitGridState,
                        columns = GridCells.Fixed(gridColumns),
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(horizontal = 15.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                        verticalArrangement = Arrangement.spacedBy(16.dp)
                    ) {
                        items(deviceUnits, key = { it.id }) { unit ->
                            val isDragging = draggingUnitId == unit.id
                            // 长按拖拽排序：拖动结束持久化到服务端 devices.json
                            Box(
                                modifier = (
                                    if (isDragging) Modifier
                                    else Modifier.animateItemPlacement()
                                    )
                                    .zIndex(if (isDragging) 1f else 0f)
                                    .graphicsLayer {
                                        if (isDragging) {
                                            translationX = dragUnitOffset.x
                                            translationY = dragUnitOffset.y
                                            shadowElevation = 24f
                                            scaleX = 1.04f
                                            scaleY = 1.04f
                                        }
                                    }
                                    .pointerInput(unit.id) {
                                        detectDragGesturesAfterLongPress(
                                            onDragStart = {
                                                draggingUnitId = unit.id
                                                dragUnitOffset = Offset.Zero
                                                pendingUnitMoveTo = -1
                                                unitOrderChanged = false
                                                hapticFeedback.performHapticFeedback(HapticFeedbackType.LongPress)
                                            },
                                            onDrag = { change, dragAmount ->
                                                change.consume()
                                                dragUnitOffset += dragAmount
                                                val currentId = draggingUnitId
                                                    ?: return@detectDragGesturesAfterLongPress
                                                val layoutInfo = unitGridState.layoutInfo
                                                val current = layoutInfo.visibleItemsInfo
                                                    .firstOrNull { it.key == currentId }
                                                    ?: return@detectDragGesturesAfterLongPress
                                                // 等待上一次移动重组合生效，避免陈旧布局重复移动
                                                if (pendingUnitMoveTo != -1) {
                                                    if (current.index == pendingUnitMoveTo) {
                                                        pendingUnitMoveTo = -1
                                                    } else {
                                                        return@detectDragGesturesAfterLongPress
                                                    }
                                                }
                                                val center = Offset(
                                                    current.offset.x + dragUnitOffset.x + current.size.width / 2f,
                                                    current.offset.y + dragUnitOffset.y + current.size.height / 2f
                                                )
                                                val target = layoutInfo.visibleItemsInfo.firstOrNull { item ->
                                                    item.key != currentId &&
                                                        center.x >= item.offset.x &&
                                                        center.x < item.offset.x + item.size.width &&
                                                        center.y >= item.offset.y &&
                                                        center.y < item.offset.y + item.size.height
                                                }
                                                if (target != null && target.index != current.index) {
                                                    // 视觉补偿：移动到目标槽位后回拖偏移量，卡片跟随手指
                                                    dragUnitOffset += Offset(
                                                        (current.offset.x - target.offset.x).toFloat(),
                                                        (current.offset.y - target.offset.y).toFloat()
                                                    )
                                                    pendingUnitMoveTo = target.index
                                                    unitOrderChanged = true
                                                    deviceUnits = deviceUnits.toMutableList()
                                                        .apply { add(target.index, removeAt(current.index)) }
                                                }
                                            },
                                            onDragEnd = {
                                                persistUnitOrder()
                                                draggingUnitId = null
                                                dragUnitOffset = Offset.Zero
                                                pendingUnitMoveTo = -1
                                            },
                                            onDragCancel = {
                                                persistUnitOrder()
                                                draggingUnitId = null
                                                dragUnitOffset = Offset.Zero
                                                pendingUnitMoveTo = -1
                                            }
                                        )
                                    }
                            ) {
                                UnitCard(
                                    unit = unit,
                                    allSchedules = allSchedules,
                                    lowPower = deviceGroup.lowPower,
                                    onScheduleClick = {
                                        selectedUnitForSchedule = unit
                                        showScheduleEdit = true
                                    },
                                    onDataEdit = { editingDataUnit = unit },
                                    onTextEdit = { editingTextUnit = unit },
                                    onToggleMode = { pendingModeUnit = unit },
                                    onControl = { command ->
                                    scope.launch {
                                        try {
                                            val response = ApiService.getInstance()
                                                .controlUnit(unit.id, command)
                                            if (response.success) {
                                                // modeCapable 单元手动 ON/OFF 后进入手动模式
                                                // （与 Web 端 toggleUnit 及设备端行为一致）
                                                if (unit.modeCapable &&
                                                    (command == "ON" || command == "OFF")
                                                ) {
                                                    updateUnitMode(unit.id, true)
                                                }
                                                Toast.makeText(
                                                    context, "控制成功", Toast.LENGTH_SHORT
                                                ).show()
                                            }
                                            else {
                                                Toast.makeText(
                                                    context, response.message ?: "控制失败",
                                                    Toast.LENGTH_SHORT
                                                ).show()
                                            }
                                        } catch (e: Exception) {
                                            Toast.makeText(
                                                context, "控制失败: ${e.message}",
                                                Toast.LENGTH_SHORT
                                            ).show()
                                        }
                                    }
                                }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // 定时任务列表弹窗
    if (showScheduleList) {
        ScheduleListDialog(
            schedules = allSchedules,
            onDismiss = { showScheduleList = false },
            onDelete = { scheduleId ->
                scope.launch {
                    try {
                        ScheduleService.getInstance().deleteSchedule(scheduleId)
                        val response = ScheduleService.getInstance().getAllSchedules()
                        if (response.code == 200) {
                            allSchedules = response.schedules.values.toList()
                        }
                    } catch (e: Exception) {
                        Toast.makeText(
                            context, "删除失败: ${e.message}", Toast.LENGTH_SHORT
                        ).show()
                    }
                }
            }
        )
    }

    // 定时任务编辑弹窗
    if (showScheduleEdit && selectedUnitForSchedule != null) {
        ScheduleEditDialog(
            unit = selectedUnitForSchedule!!,
            groupName = groupName,
            groupId = deviceGroup.id.ifEmpty { groupName },
            location = deviceGroup.location,
            existingScheduleCount = allSchedules.count {
                it.unitId == selectedUnitForSchedule!!.id
            },
            onDismiss = { showScheduleEdit = false },
            onSaved = {
                showScheduleEdit = false
                scope.launch {
                    try {
                        val response = ScheduleService.getInstance().getAllSchedules()
                        if (response.code == 200) {
                            allSchedules = response.schedules.values.toList()
                        }
                    } catch (_: Exception) {}
                }
            }
        )
    }

    // data 编辑弹窗
    if (editingDataUnit != null) {
        DataEditDialog(
            unit = editingDataUnit!!,
            onDismiss = { editingDataUnit = null },
            onSaved = {
                editingDataUnit = null
            }
        )
    }

    // text 编辑弹窗
    if (editingTextUnit != null) {
        TextEditDialog(
            unit = editingTextUnit!!,
            onDismiss = { editingTextUnit = null },
            onSaved = {
                editingTextUnit = null
            }
        )
    }

    // 手动/自动模式切换确认弹窗（modeCapable 单元）
    // 切到手动 → MANUAL（设备自动流程挂起，改由手动 ON/OFF 控制）
    // 切到自动 → AUTO（设备按自动流程执行）
    if (pendingModeUnit != null) {
        val modeUnit = pendingModeUnit!!
        val targetManual = !modeUnit.modeManual
        AlertDialog(
            onDismissRequest = { pendingModeUnit = null },
            title = { Text("切换模式", fontWeight = FontWeight.Bold) },
            text = {
                Text(
                    if (targetManual) {
                        "确定切换到手动模式？\n自动控制流程将被挂起，改由手动 ON/OFF 控制。"
                    } else {
                        "确定切换到自动模式？设备将按自动流程执行。"
                    }
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        pendingModeUnit = null
                        val cmd = if (targetManual) "MANUAL" else "AUTO"
                        // 乐观更新本地模式，失败回滚（与 Web 端 toggleMode 行为一致）
                        updateUnitMode(modeUnit.id, targetManual)
                        scope.launch {
                            try {
                                val response = ApiService.getInstance()
                                    .controlUnit(modeUnit.id, cmd)
                                if (response.success) {
                                    Toast.makeText(
                                        context,
                                        if (targetManual) "已切换为手动模式" else "已切换为自动模式",
                                        Toast.LENGTH_SHORT
                                    ).show()
                                } else {
                                    updateUnitMode(modeUnit.id, !targetManual)
                                    Toast.makeText(
                                        context,
                                        response.message ?: "模式切换失败",
                                        Toast.LENGTH_SHORT
                                    ).show()
                                }
                            } catch (e: Exception) {
                                updateUnitMode(modeUnit.id, !targetManual)
                                Toast.makeText(
                                    context, "模式切换失败: ${e.message}", Toast.LENGTH_SHORT
                                ).show()
                            }
                        }
                    }
                ) {
                    Text("确定")
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingModeUnit = null }) { Text("取消") }
            }
        )
    }
}

@Composable
private fun UnitCard(
    unit: DeviceUnit,
    allSchedules: List<Schedule>,
    lowPower: Boolean,
    onScheduleClick: () -> Unit,
    onDataEdit: () -> Unit,
    onTextEdit: () -> Unit,
    onControl: (String) -> Unit,
    onToggleMode: () -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = RoundedCornerShape(20.dp),
        color = Color.White,
        shadowElevation = 8.dp
    ) {
        Column(modifier = Modifier.padding(16.dp)) {
            // 单元头
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier.weight(1f),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(
                        unit.customIcon.ifEmpty { getIconByKey(unit.name) },
                        fontSize = 28.sp
                    )
                    Text(
                        unit.name,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color(0xFF1A1A1A)
                    )
                }

                val typeText = when (unit.type) {
                    "control" -> "控制"
                    "data" -> "数据"
                    "state" -> "状态"
                    "text" -> "文本"
                    else -> unit.type
                }
                val typeColor = when (unit.type) {
                    "control" -> Color(0xFF1E3A8A)
                    "data" -> Color(0xFF6B7280)
                    "state" -> Color(0xFF0891B2)
                    "text" -> Color(0xFF7C3AED)
                    else -> Color(0xFF333333)
                }
                Text(
                    "【$typeText】",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = typeColor
                )
            }

            Spacer(modifier = Modifier.height(12.dp))

            // 状态和控制按钮
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier.weight(1f),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text("状态:", fontSize = 16.sp, color = TextSecondary)
                    val statusColor = when (unit.status.toString().uppercase()) {
                        "ON" -> SuccessColor
                        "OFF" -> TextSecondary
                        "OFFLINE" -> ErrorColor
                        else -> TextPrimary
                    }
                    Text(
                        unit.status.toString(),
                        fontSize = 24.sp,
                        fontWeight = FontWeight.Bold,
                        color = statusColor
                    )
                }

                // 控制按钮（按类型）
                // 状态行 weight(1f) 占据左侧弹性空间，按钮区不设 weight 自然右对齐，
                // 保证 ON/OFF、AUTO/MANUAL、刷新、编辑数值/文本等按钮统一贴右排列
                when (unit.type) {
                    "control" -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            ControlButton("ON", SuccessColor) { onControl("ON") }
                            ControlButton("OFF", ErrorColor) { onControl("OFF") }
                        }
                    }

                    "state" -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            ControlButton("刷新", PrimaryColor) { onControl("QUERY") }
                        }
                    }

                    "data" -> {
                        Surface(
                            modifier = Modifier
                                .clickable(onClick = onDataEdit)
                                .height(36.dp),
                            shape = RoundedCornerShape(8.dp),
                            color = PrimaryColor.copy(alpha = 0.15f)
                        ) {
                            Text(
                                "编辑数值",
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                color = PrimaryColor,
                                textAlign = TextAlign.Center,
                                modifier = Modifier
                                    .wrapContentWidth()
                                    .padding(horizontal = 16.dp, vertical = 8.dp)
                            )
                        }
                    }

                    "text" -> {
                        Surface(
                            modifier = Modifier
                                .clickable(onClick = onTextEdit)
                                .height(36.dp),
                            shape = RoundedCornerShape(8.dp),
                            color = PrimaryColor.copy(alpha = 0.15f)
                        ) {
                            Text(
                                "编辑文本",
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                color = PrimaryColor,
                                textAlign = TextAlign.Center,
                                modifier = Modifier
                                    .wrapContentWidth()
                                    .padding(horizontal = 16.dp, vertical = 8.dp)
                            )
                        }
                    }
                }
            }

            // lowPower 控制单元：AUTO / OTA 按钮（右对齐，与 ON/OFF 按钮保持同一右边界）
            if (unit.type == "control" && lowPower) {
                Spacer(modifier = Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)
                ) {
                    ControlButton("AUTO", Color(0xFF8B4513)) { onControl("AUTO") }
                    ControlButton("OTA", Color(0xFF6A1B9A)) { onControl("OTA") }
                }
            }

            // modeCapable 控制单元：手动/自动模式切换（V12 服务端支持）
            // 识别依据仅为持久标志 unit.modeCapable；普通 control 单元（风扇/水泵）不显示该行
            // 按钮标签表示"点击后将切换到的模式"：手动→AUTO，自动→MANUAL（与 Web 端一致）
            if (unit.type == "control" && unit.modeCapable) {
                Spacer(modifier = Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        "当前模式: ${if (unit.modeManual) "手动" else "自动"}",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (unit.modeManual) Color(0xFF8B4513) else PrimaryColor,
                        modifier = Modifier.weight(1f)
                    )
                    ControlButton(
                        if (unit.modeManual) "AUTO" else "MANUAL",
                        if (unit.modeManual) PrimaryColor else Color(0xFF8B4513)
                    ) { onToggleMode() }
                }
            }

            // 定时任务显示
            if (unit.type == "control") {
                val unitSchedules = allSchedules.filter { it.unitId == unit.id }
                if (unitSchedules.isNotEmpty()) {
                    Spacer(modifier = Modifier.height(8.dp))
                    Divider(color = DividerColor)
                    Spacer(modifier = Modifier.height(8.dp))
                    unitSchedules.forEach { schedule ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                ScheduleUtil.getTimeDisplay(schedule),
                                fontSize = 11.sp,
                                color = TextSecondary,
                                modifier = Modifier.weight(1f)
                            )
                            Text(
                                schedule.cmd,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                color = if (schedule.cmd == "ON") SuccessColor else ErrorColor
                            )
                        }
                    }
                }

                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable(onClick = onScheduleClick)
                        .padding(top = 4.dp),
                    shape = RoundedCornerShape(8.dp),
                    color = Color(0xFFF0F0F0)
                ) {
                    Text(
                        "+ 添加定时任务",
                        fontSize = 12.sp,
                        color = PrimaryColor,
                        textAlign = TextAlign.Center,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(8.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun ControlButton(label: String, color: Color, onClick: () -> Unit) {
    Surface(
        modifier = Modifier
            .clickable(onClick = onClick)
            .height(36.dp),
        shape = RoundedCornerShape(8.dp),
        color = color.copy(alpha = 0.15f)
    ) {
        Text(
            label,
            fontSize = 14.sp,
            fontWeight = FontWeight.Bold,
            color = color,
            textAlign = TextAlign.Center,
            modifier = Modifier
                .wrapContentWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp)
        )
    }
}

@Composable
private fun ScheduleListDialog(
    schedules: List<Schedule>,
    onDismiss: () -> Unit,
    onDelete: (String) -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("定时任务列表") },
        text = {
            if (schedules.isEmpty()) {
                Text("暂无定时任务", color = TextSecondary)
            } else {
                LazyColumn {
                    items(schedules) { schedule ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(schedule.name, fontWeight = FontWeight.Bold, fontSize = 14.sp)
                                Text(
                                    ScheduleUtil.getTimeDisplay(schedule),
                                    fontSize = 12.sp, color = TextSecondary
                                )
                            }
                            Text(
                                schedule.cmd,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                                color = if (schedule.cmd == "ON") SuccessColor else ErrorColor
                            )
                            IconButton(onClick = { onDelete(schedule.id) }) {
                                Text("X", fontSize = 16.sp, color = ErrorColor)
                            }
                        }
                        Divider(color = DividerColor)
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text("关闭") }
        }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ScheduleEditDialog(
    unit: DeviceUnit,
    groupName: String,
    groupId: String,
    location: String,
    existingScheduleCount: Int,
    onDismiss: () -> Unit,
    onSaved: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var scheduleType by remember { mutableStateOf(ScheduleType.ONCE.value) }
    var selectedHour by remember { mutableIntStateOf(8) }
    var selectedMinute by remember { mutableIntStateOf(0) }
    var selectedCmd by remember { mutableStateOf("ON") }
    var intervalMinutes by remember { mutableIntStateOf(60) }
    var selectedWeekdays by remember { mutableStateOf(listOf<Int>()) }
    var isSaving by remember { mutableStateOf(false) }

    fun generateScheduleName(): String {
        val sequence = existingScheduleCount + 1
        val locationPart = location.ifEmpty { "未知位置" }
        val groupPart = groupName.ifEmpty { "未知设备组" }
        val unitPart = unit.name.ifEmpty { "未知设备单元" }
        return "$locationPart-$groupPart-$unitPart-任务$sequence"
    }

    AlertDialog(
        onDismissRequest = { if (!isSaving) onDismiss() },
        title = { Text("添加定时任务 - ${unit.name}") },
        text = {
            Column(modifier = Modifier.verticalScroll(rememberScrollState())) {
                // 类型选择
                Text("任务类型", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                Spacer(modifier = Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(
                        selected = scheduleType == ScheduleType.ONCE.value,
                        onClick = { scheduleType = ScheduleType.ONCE.value },
                        label = { Text("一次性") }
                    )
                    FilterChip(
                        selected = scheduleType == ScheduleType.DAILY.value,
                        onClick = { scheduleType = ScheduleType.DAILY.value },
                        label = { Text("每天") }
                    )
                    FilterChip(
                        selected = scheduleType == ScheduleType.WEEKLY.value,
                        onClick = { scheduleType = ScheduleType.WEEKLY.value },
                        label = { Text("每周") }
                    )
                }
                Spacer(modifier = Modifier.height(16.dp))

                // 时间选择
                Text("执行时间", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                Spacer(modifier = Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    var hourExpanded by remember { mutableStateOf(false) }
                    Box {
                        OutlinedButton(onClick = { hourExpanded = true }) {
                            Text(String.format("%02d", selectedHour))
                        }
                        DropdownMenu(
                            expanded = hourExpanded,
                            onDismissRequest = { hourExpanded = false }
                        ) {
                            (0..23).forEach { h ->
                                DropdownMenuItem(
                                    text = { Text(String.format("%02d", h)) },
                                    onClick = {
                                        selectedHour = h
                                        hourExpanded = false
                                    }
                                )
                            }
                        }
                    }
                    Text(" : ", fontSize = 24.sp, fontWeight = FontWeight.Bold)
                    var minExpanded by remember { mutableStateOf(false) }
                    Box {
                        OutlinedButton(onClick = { minExpanded = true }) {
                            Text(String.format("%02d", selectedMinute))
                        }
                        DropdownMenu(
                            expanded = minExpanded,
                            onDismissRequest = { minExpanded = false }
                        ) {
                            (0..59 step 5).forEach { m ->
                                DropdownMenuItem(
                                    text = { Text(String.format("%02d", m)) },
                                    onClick = {
                                        selectedMinute = m
                                        minExpanded = false
                                    }
                                )
                            }
                        }
                    }
                }
                Spacer(modifier = Modifier.height(16.dp))

                // 命令选择
                Text("执行命令", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                Spacer(modifier = Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(
                        selected = selectedCmd == "ON",
                        onClick = { selectedCmd = "ON" },
                        label = { Text("开启", color = SuccessColor) }
                    )
                    FilterChip(
                        selected = selectedCmd == "OFF",
                        onClick = { selectedCmd = "OFF" },
                        label = { Text("关闭", color = ErrorColor) }
                    )
                }

                // 每周选择
                if (scheduleType == ScheduleType.WEEKLY.value) {
                    Spacer(modifier = Modifier.height(16.dp))
                    Text("选择星期", fontWeight = FontWeight.Bold, fontSize = 14.sp)
                    Spacer(modifier = Modifier.height(8.dp))
                    val weekNames = listOf("日", "一", "二", "三", "四", "五", "六")
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        weekNames.forEachIndexed { index, name ->
                            FilterChip(
                                selected = index in selectedWeekdays,
                                onClick = {
                                    selectedWeekdays = if (index in selectedWeekdays)
                                        selectedWeekdays - index
                                    else
                                        selectedWeekdays + index
                                },
                                label = { Text(name) }
                            )
                        }
                    }
                }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    isSaving = true
                    scope.launch {
                        try {
                            val request = ScheduleRequest(
                                id = "${groupId}_${unit.id}-${System.currentTimeMillis()}",
                                name = generateScheduleName(),
                                unitId = unit.id,
                                cmd = selectedCmd.uppercase(),
                                time = when (scheduleType) {
                                    ScheduleType.DAILY.value ->
                                        ScheduleUtil.localTimeToUTC(selectedHour, selectedMinute)
                                    ScheduleType.WEEKLY.value ->
                                        ScheduleUtil.getNextWeeklyTime(
                                            selectedHour, selectedMinute, selectedWeekdays
                                        )
                                    ScheduleType.ONCE.value ->
                                        ScheduleUtil.localTimeToUTC(selectedHour, selectedMinute)
                                    else -> null
                                },
                                recurring = scheduleType != ScheduleType.ONCE.value,
                                interval = when (scheduleType) {
                                    ScheduleType.DAILY.value -> 86400000
                                    ScheduleType.WEEKLY.value -> 604800000
                                    ScheduleType.INTERVAL.value -> intervalMinutes * 60000L
                                    else -> 0
                                },
                                weekdays = if (scheduleType == ScheduleType.WEEKLY.value)
                                    selectedWeekdays else null,
                                enabled = true
                            )
                            // 周期性类型（每天/每周/间隔）必须走 /api/schedule/recurring
                            // /api/schedule 是一次性接口：存储时丢弃 recurring/interval，
                            // 且执行一次后任务会被删除（与 H5 行为对齐）
                            val response = if (scheduleType == ScheduleType.ONCE.value) {
                                ScheduleService.getInstance().createSchedule(request)
                            } else {
                                ScheduleService.getInstance().createRecurringSchedule(request)
                            }
                            if (response.code == 200) {
                                Toast.makeText(
                                    context, "定时任务创建成功", Toast.LENGTH_SHORT
                                ).show()
                                onSaved()
                            } else {
                                Toast.makeText(
                                    context, response.msg ?: "创建失败", Toast.LENGTH_SHORT
                                ).show()
                            }
                        } catch (e: Exception) {
                            Toast.makeText(
                                context, "创建失败: ${e.message}", Toast.LENGTH_SHORT
                            ).show()
                        } finally {
                            isSaving = false
                        }
                    }
                },
                enabled = !isSaving
            ) {
                Text(if (isSaving) "保存中..." else "保存")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !isSaving) {
                Text("取消")
            }
        }
    )
}

// 定时任务编辑弹窗结束

// data 类型数值编辑弹窗
@Composable
private fun DataEditDialog(
    unit: DeviceUnit,
    onDismiss: () -> Unit,
    onSaved: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var editValue by remember { mutableStateOf(unit.status.toString()) }
    var isSaving by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = { if (!isSaving) onDismiss() },
        title = { Text("编辑数值 - ${unit.name}") },
        text = {
            androidx.compose.material3.OutlinedTextField(
                value = editValue,
                onValueChange = { editValue = it },
                modifier = Modifier.fillMaxWidth(),
                label = { Text("数值") },
                singleLine = true,
                keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                    keyboardType = androidx.compose.ui.text.input.KeyboardType.Number
                )
            )
        },
        confirmButton = {
            Button(
                onClick = {
                    isSaving = true
                    val numValue = editValue.toDoubleOrNull()
                    if (numValue == null) {
                        Toast.makeText(context, "请输入有效数字", Toast.LENGTH_SHORT).show()
                        isSaving = false
                        return@Button
                    }
                    scope.launch {
                        try {
                            val response = ApiService.getInstance().setDataValue(unit.id, numValue)
                            if (response.success) {
                                Toast.makeText(context, "数值已更新", Toast.LENGTH_SHORT).show()
                                onSaved()
                            } else {
                                Toast.makeText(context, response.message ?: "更新失败", Toast.LENGTH_SHORT).show()
                            }
                        } catch (e: Exception) {
                            Toast.makeText(context, "更新失败: ${e.message}", Toast.LENGTH_SHORT).show()
                        } finally {
                            isSaving = false
                        }
                    }
                },
                enabled = !isSaving
            ) {
                Text(if (isSaving) "保存中..." else "保存")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !isSaving) {
                Text("取消")
            }
        }
    )
}

// text 类型文本编辑弹窗
@Composable
private fun TextEditDialog(
    unit: DeviceUnit,
    onDismiss: () -> Unit,
    onSaved: () -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var editValue by remember { mutableStateOf(unit.status.toString()) }
    var isSaving by remember { mutableStateOf(false) }

    AlertDialog(
        onDismissRequest = { if (!isSaving) onDismiss() },
        title = { Text("编辑文本 - ${unit.name}") },
        text = {
            androidx.compose.material3.OutlinedTextField(
                value = editValue,
                onValueChange = { editValue = it },
                modifier = Modifier.fillMaxWidth(),
                label = { Text("文本内容") },
                singleLine = true
            )
        },
        confirmButton = {
            Button(
                onClick = {
                    isSaving = true
                    scope.launch {
                        try {
                            val response = ApiService.getInstance().setTextValue(unit.id, editValue)
                            if (response.success) {
                                Toast.makeText(context, "文本已更新", Toast.LENGTH_SHORT).show()
                                onSaved()
                            } else {
                                Toast.makeText(context, response.message ?: "更新失败", Toast.LENGTH_SHORT).show()
                            }
                        } catch (e: Exception) {
                            Toast.makeText(context, "更新失败: ${e.message}", Toast.LENGTH_SHORT).show()
                        } finally {
                            isSaving = false
                        }
                    }
                },
                enabled = !isSaving
            ) {
                Text(if (isSaving) "保存中..." else "保存")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !isSaving) {
                Text("取消")
            }
        }
    )
}