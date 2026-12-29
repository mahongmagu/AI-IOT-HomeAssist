package com.mh.ai_iot_android.util

import android.content.Context
import android.util.Log
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.google.gson.Gson
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

data class LoginCredentials(
    val serverAddress: String = "",
    val serverPort: Int = 3000,
    val username: String = "",
    val password: String = ""
)

data class LoginFailureRecord(
    val failureCount: Int = 0,
    val lastFailureTime: Long = 0,
    val lockedUntil: Long = 0
)

private val Context.dataStore: DataStore<Preferences> by preferencesDataStore(name = "secure_login_data")

class LoginStorage private constructor(private val context: Context) {
    companion object {
        private const val TAG = "LoginStorage"
        private const val KEY_CREDENTIALS = "login_credentials"
        private const val KEY_CREDENTIALS_ENC = "login_credentials_enc"
        private const val KEY_FAILURE_COUNT = "failure_count"
        private const val KEY_LAST_FAILURE_TIME = "last_failure_time"
        private const val KEY_LOCKED_UNTIL = "locked_until"

        private var instance: LoginStorage? = null

        fun init(context: Context) {
            instance = LoginStorage(context.applicationContext)
        }

        fun getInstance(): LoginStorage {
            return instance ?: throw IllegalStateException("LoginStorage not initialized. Call init() first.")
        }
    }

    private val gson = Gson()

    suspend fun saveCredentials(credentials: LoginCredentials): Boolean {
        return try {
            val json = gson.toJson(credentials)
            val encrypted = CryptoUtil.encrypt(json) ?: json // 加密失败时降级存储明文（避免数据丢失）
            context.dataStore.edit { editor ->
                editor[stringPreferencesKey(KEY_CREDENTIALS_ENC)] = encrypted
            }
            Log.i(TAG, "Credentials saved (encrypted)")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to save credentials", e)
            false
        }
    }

    suspend fun loadCredentials(): LoginCredentials? {
        return try {
            val data = context.dataStore.data.map { prefs ->
                // 优先读加密数据，兼容旧版明文数据
                prefs[stringPreferencesKey(KEY_CREDENTIALS_ENC)]
                    ?: prefs[stringPreferencesKey(KEY_CREDENTIALS)] ?: ""
            }.first()
            if (data.isEmpty()) return null

            val json = CryptoUtil.decrypt(data) ?: data // 解密失败时当明文处理（兼容旧数据）
            if (json.isNotEmpty()) {
                gson.fromJson(json, LoginCredentials::class.java)
            } else null
        } catch (e: Exception) {
            Log.e(TAG, "Failed to load credentials", e)
            null
        }
    }

    suspend fun clearCredentials(): Boolean {
        return try {
            context.dataStore.edit { it.clear() }
            Log.i(TAG, "Credentials cleared")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to clear credentials", e)
            false
        }
    }

    suspend fun recordLoginFailure(): LoginFailureRecord {
        return try {
            val prefs = context.dataStore.data.first()
            var failureCount = prefs[longPreferencesKey(KEY_FAILURE_COUNT)]?.toInt() ?: 0
            var lockedUntil = prefs[longPreferencesKey(KEY_LOCKED_UNTIL)] ?: 0L
            val now = System.currentTimeMillis()

            if (lockedUntil <= now) {
                failureCount = 1
                lockedUntil = 0
            } else {
                failureCount++
            }

            if (failureCount >= 5) {
                lockedUntil = now + 30 * 60 * 1000
                Log.w(TAG, "Account locked for 30 minutes")
            }

            context.dataStore.edit { editor ->
                editor[longPreferencesKey(KEY_FAILURE_COUNT)] = failureCount.toLong()
                editor[longPreferencesKey(KEY_LAST_FAILURE_TIME)] = now
                editor[longPreferencesKey(KEY_LOCKED_UNTIL)] = lockedUntil
            }

            LoginFailureRecord(failureCount, now, lockedUntil)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to record login failure", e)
            throw Exception("Failed to record login failure: ${e.message}")
        }
    }

    suspend fun getLoginFailureRecord(): LoginFailureRecord? {
        return try {
            val prefs = context.dataStore.data.first()
            val count = prefs[longPreferencesKey(KEY_FAILURE_COUNT)]?.toInt() ?: 0
            val lockedUntil = prefs[longPreferencesKey(KEY_LOCKED_UNTIL)] ?: 0L
            if (count == 0 && lockedUntil == 0L) null
            else LoginFailureRecord(
                failureCount = count,
                lastFailureTime = prefs[longPreferencesKey(KEY_LAST_FAILURE_TIME)] ?: 0,
                lockedUntil = lockedUntil
            )
        } catch (e: Exception) {
            Log.e(TAG, "Failed to get failure record", e)
            null
        }
    }

    suspend fun resetFailureRecord() {
        try {
            context.dataStore.edit { editor ->
                editor.remove(longPreferencesKey(KEY_FAILURE_COUNT))
                editor.remove(longPreferencesKey(KEY_LAST_FAILURE_TIME))
                editor.remove(longPreferencesKey(KEY_LOCKED_UNTIL))
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to reset failure record", e)
        }
    }
}