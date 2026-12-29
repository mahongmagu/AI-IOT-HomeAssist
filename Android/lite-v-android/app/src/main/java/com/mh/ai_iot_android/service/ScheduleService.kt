package com.mh.ai_iot_android.service

import android.util.Log
import com.google.gson.Gson
import com.mh.ai_iot_android.model.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

class ScheduleService private constructor() {
    companion object {
        private const val TAG = "ScheduleService"
        private var instance: ScheduleService? = null

        fun getInstance(): ScheduleService {
            if (instance == null) {
                instance = ScheduleService()
            }
            return instance!!
        }
    }

    private val gson = Gson()
    private val jsonMediaType = "application/json; charset=utf-8".toMediaType()

    // /api/schedule* 为服务端受保护路由，统一走 ApiService.authedCall（注入认证头，401自动重登重试）
    private fun api() = ApiService.getInstance()

    suspend fun getAllSchedules(): ScheduleListResponse {
        val url = "${ServerConfig.getApiBaseUrl()}/api/schedule"
        val request = Request.Builder().url(url).get().build()

        return withContext(Dispatchers.IO) {
            try {
                api().authedCall(request).use { response ->
                    val body = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            gson.fromJson(body, ScheduleListResponse::class.java)
                        } catch (e: Exception) {
                            ScheduleListResponse(code = response.code, msg = "解析失败: ${e.message}")
                        }
                    } else {
                        ScheduleListResponse(code = response.code, msg = "请求失败: ${response.code}")
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Get schedules error", e)
                ScheduleListResponse(code = 500, msg = e.message)
            }
        }
    }

    suspend fun createSchedule(schedule: ScheduleRequest): ScheduleApiResponse {
        val url = "${ServerConfig.getApiBaseUrl()}/api/schedule"
        Log.i(TAG, "Creating schedule: ${gson.toJson(schedule)}")

        val body = gson.toJson(schedule).toRequestBody(jsonMediaType)
        val request = Request.Builder().url(url).post(body).build()

        return withContext(Dispatchers.IO) {
            try {
                api().authedCall(request).use { response ->
                    val bodyStr = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            gson.fromJson(bodyStr, ScheduleApiResponse::class.java)
                        } catch (e: Exception) {
                            ScheduleApiResponse(code = response.code, msg = "创建成功")
                        }
                    } else {
                        ScheduleApiResponse(code = response.code, msg = bodyStr.ifEmpty { "请求失败: ${response.code}" })
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Create schedule error", e)
                ScheduleApiResponse(code = 500, msg = e.message)
            }
        }
    }

    suspend fun createRecurringSchedule(schedule: ScheduleRequest): ScheduleApiResponse {
        val url = "${ServerConfig.getApiBaseUrl()}/api/schedule/recurring"
        Log.i(TAG, "Creating recurring schedule: ${gson.toJson(schedule)}")

        val body = gson.toJson(schedule).toRequestBody(jsonMediaType)
        val request = Request.Builder().url(url).post(body).build()

        return withContext(Dispatchers.IO) {
            try {
                api().authedCall(request).use { response ->
                    val bodyStr = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            gson.fromJson(bodyStr, ScheduleApiResponse::class.java)
                        } catch (e: Exception) {
                            ScheduleApiResponse(code = response.code, msg = "创建成功")
                        }
                    } else {
                        ScheduleApiResponse(code = response.code, msg = bodyStr.ifEmpty { "请求失败: ${response.code}" })
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Create recurring schedule error", e)
                ScheduleApiResponse(code = 500, msg = e.message)
            }
        }
    }

    suspend fun updateSchedule(scheduleId: String, schedule: ScheduleRequest): ScheduleApiResponse {
        val url = "${ServerConfig.getApiBaseUrl()}/api/schedule/$scheduleId"

        val body = gson.toJson(schedule).toRequestBody(jsonMediaType)
        val request = Request.Builder().url(url).put(body).build()

        return withContext(Dispatchers.IO) {
            try {
                api().authedCall(request).use { response ->
                    val bodyStr = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            gson.fromJson(bodyStr, ScheduleApiResponse::class.java)
                        } catch (e: Exception) {
                            ScheduleApiResponse(code = response.code, msg = "更新成功")
                        }
                    } else {
                        ScheduleApiResponse(code = response.code, msg = bodyStr.ifEmpty { "请求失败: ${response.code}" })
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Update schedule error", e)
                ScheduleApiResponse(code = 500, msg = e.message)
            }
        }
    }

    suspend fun deleteSchedule(scheduleId: String): ScheduleApiResponse {
        val url = "${ServerConfig.getApiBaseUrl()}/api/schedule/$scheduleId"
        val request = Request.Builder().url(url).delete().build()

        return withContext(Dispatchers.IO) {
            try {
                api().authedCall(request).use { response ->
                    val bodyStr = response.body?.string() ?: ""
                    if (response.isSuccessful) {
                        try {
                            gson.fromJson(bodyStr, ScheduleApiResponse::class.java)
                        } catch (e: Exception) {
                            ScheduleApiResponse(code = response.code, msg = "删除成功")
                        }
                    } else {
                        ScheduleApiResponse(code = response.code, msg = bodyStr.ifEmpty { "请求失败: ${response.code}" })
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Delete schedule error", e)
                ScheduleApiResponse(code = 500, msg = e.message)
            }
        }
    }
}