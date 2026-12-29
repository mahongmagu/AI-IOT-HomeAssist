package com.mh.ai_iot_android.model

import java.util.Date
import java.util.Calendar
import java.util.TimeZone

enum class ScheduleType(val value: String) {
    ONCE("once"),
    DAILY("daily"),
    WEEKLY("weekly"),
    INTERVAL("interval")
}

enum class ScheduleStatus(val value: String) {
    ENABLED("enabled"),
    DISABLED("disabled")
}

data class Schedule(
    val id: String = "",
    val name: String = "",
    val unitId: String = "",
    val cmd: String = "ON",
    val time: String? = null,
    val recurring: Boolean = false,
    val interval: Long? = null,
    val weekdays: List<Int>? = null,
    val enabled: Boolean = true,
    val createdAt: String? = null,
    val timer: Any? = null
)

data class ScheduleListResponse(
    val code: Int = 0,
    val msg: String? = null,
    val schedules: Map<String, Schedule> = emptyMap()
)

data class ScheduleRequest(
    val id: String? = null,
    val name: String? = null,
    val unitId: String = "",
    val cmd: String = "ON",
    val time: String? = null,
    val recurring: Boolean? = null,
    val interval: Long? = null,
    val weekdays: List<Int>? = null,
    val enabled: Boolean? = null
)

data class ScheduleApiResponse(
    val code: Int = 0,
    val msg: String? = null,
    val data: Schedule? = null
)

object ScheduleUtil {
    private val weekNames = arrayOf("周日", "周一", "周二", "周三", "周四", "周五", "周六")

    fun getTypeLabel(schedule: Schedule): String {
        if (schedule.recurring || (schedule.interval != null && schedule.interval > 0)) {
            return when (schedule.interval) {
                86400000L -> "每天"
                604800000L -> "每周"
                else -> if ((schedule.interval ?: 0) > 0) "周期性" else "一次性"
            }
        }
        return "一次性"
    }

    fun getTimeDisplay(schedule: Schedule): String {
        val time = schedule.time ?: return "未知时间"
        val date = try {
            java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss", java.util.Locale.getDefault()).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }.parse(time) ?: return "未知时间"
        } catch (e: Exception) {
            return "未知时间"
        }

        val cal = Calendar.getInstance().apply { this.time = date }
        val hours = String.format("%02d", cal.get(Calendar.HOUR_OF_DAY))
        val minutes = String.format("%02d", cal.get(Calendar.MINUTE))
        val timeStr = "$hours:$minutes"

        val interval = schedule.interval
        if (schedule.recurring && interval != null && interval > 0) {
            return when (interval) {
                86400000L -> "每天 $timeStr"
                604800000L -> {
                    val weekdays = schedule.weekdays
                    if (!weekdays.isNullOrEmpty()) {
                        val daysStr = weekdays.joinToString("、") { weekNames[it] }
                        "每周 $daysStr $timeStr"
                    } else {
                        "每周 $timeStr"
                    }
                }
                else -> {
                    val intervalMinutes = interval / 60000
                    if (intervalMinutes < 60) "每${intervalMinutes}分钟"
                    else "每${intervalMinutes / 60}小时"
                }
            }
        } else {
            val year = cal.get(Calendar.YEAR)
            val month = String.format("%02d", cal.get(Calendar.MONTH) + 1)
            val day = String.format("%02d", cal.get(Calendar.DAY_OF_MONTH))
            return "$year-$month-$day $timeStr"
        }
    }

    fun localTimeToUTC(hour: Int, minute: Int): String {
        val cal = Calendar.getInstance()
        cal.set(Calendar.HOUR_OF_DAY, hour)
        cal.set(Calendar.MINUTE, minute)
        cal.set(Calendar.SECOND, 0)
        cal.set(Calendar.MILLISECOND, 0)

        if (cal.timeInMillis <= System.currentTimeMillis()) {
            cal.add(Calendar.DAY_OF_MONTH, 1)
        }

        val sdf = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.getDefault())
        sdf.timeZone = TimeZone.getTimeZone("UTC")
        return sdf.format(cal.time)
    }

    fun getNextWeeklyTime(hour: Int, minute: Int, weekdays: List<Int>): String {
        val now = Calendar.getInstance()

        for (offset in 0..13) {
            val candidate = Calendar.getInstance().apply {
                timeInMillis = now.timeInMillis
                add(Calendar.DAY_OF_MONTH, offset)
                set(Calendar.HOUR_OF_DAY, hour)
                set(Calendar.MINUTE, minute)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }

            val weekday = candidate.get(Calendar.DAY_OF_WEEK) - 1
            if (weekday in weekdays && candidate.timeInMillis > now.timeInMillis) {
                val sdf = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.getDefault())
                sdf.timeZone = TimeZone.getTimeZone("UTC")
                return sdf.format(candidate.time)
            }
        }

        val firstMatch = Calendar.getInstance().apply {
            add(Calendar.DAY_OF_MONTH, 7)
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val sdf = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.getDefault())
        sdf.timeZone = TimeZone.getTimeZone("UTC")
        return sdf.format(firstMatch.time)
    }

    fun createDefault(unitId: String): Schedule {
        return Schedule(
            id = "",
            name = "新定时任务",
            unitId = unitId,
            cmd = "ON",
            time = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.getDefault()).apply {
                timeZone = TimeZone.getTimeZone("UTC")
            }.format(Date()),
            recurring = true,
            interval = 86400000,
            enabled = true
        )
    }
}