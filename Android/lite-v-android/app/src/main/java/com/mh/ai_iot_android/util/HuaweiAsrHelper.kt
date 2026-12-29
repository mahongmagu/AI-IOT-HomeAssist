package com.mh.ai_iot_android.util

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.Log
import com.mh.ai_iot_android.BuildConfig
import com.huawei.hms.mlsdk.asr.MLAsrConstants
import com.huawei.hms.mlsdk.asr.MLAsrListener
import com.huawei.hms.mlsdk.asr.MLAsrRecognizer

class HuaweiAsrHelper(private val context: Context) {

    private var recognizer: MLAsrRecognizer? = null
    private var latestPartialResult: String = ""

    fun startListening(
        onResult: (String) -> Unit,
        onError: (String) -> Unit,
        onStateChange: (AsrState) -> Unit
    ) {
        val apiKey = BuildConfig.HUAWEI_ML_API_KEY
        if (apiKey.isBlank()) {
            onError("Huawei ML Kit API key is not configured")
            return
        }
        com.huawei.hms.mlsdk.common.MLApplication.getInstance().apiKey = apiKey

        latestPartialResult = ""

        val intent = Intent().apply {
            putExtra(MLAsrConstants.LANGUAGE, MLAsrConstants.LAN_ZH_CN)
            putExtra(MLAsrConstants.FEATURE, MLAsrConstants.FEATURE_WORDFLUX)
        }

        recognizer = MLAsrRecognizer.createAsrRecognizer(context).apply {
            setAsrListener(object : MLAsrListener {
                override fun onResults(result: Bundle?) {
                    val json = result?.getString(MLAsrRecognizer.RESULTS_RECOGNIZED)
                    Log.d("Speech", "ML Kit ASR 结果: $json")
                    if (!json.isNullOrEmpty()) {
                        val text = parseAsrResult(json)
                        if (text.isNotEmpty()) {
                            latestPartialResult = text
                            onResult(text)
                        }
                    }
                }

                override fun onRecognizingResults(partialResult: Bundle?) {
                    val json = partialResult?.getString(MLAsrRecognizer.RESULTS_RECOGNIZING)
                    if (!json.isNullOrEmpty()) {
                        val text = parseAsrResult(json)
                        if (text.isNotEmpty()) {
                            latestPartialResult = text
                            Log.d("Speech", "ML Kit ASR 实时: $text")
                        }
                    }
                }

                override fun onError(errorCode: Int, errorMsg: String?) {
                    val msg = "语音识别错误($errorCode): ${errorMsg ?: "未知"}"
                    Log.e("Speech", msg)
                    onError(msg)
                }

                override fun onStartListening() {
                    Log.d("Speech", "ML Kit ASR - 开始监听")
                    onStateChange(AsrState.LISTENING)
                }

                override fun onStartingOfSpeech() {
                    Log.d("Speech", "ML Kit ASR - 检测到语音")
                    onStateChange(AsrState.SPEAKING)
                }

                override fun onVoiceDataReceived(data: ByteArray?, energy: Float, bundle: Bundle?) {}

                override fun onState(state: Int, extra: Bundle?) {}
            })
            startRecognizing(intent)
        }
    }

    fun stopListening(): String {
        val result = latestPartialResult
        try {
            recognizer?.destroy()
        } catch (_: Exception) {}
        recognizer = null
        Log.d("Speech", "ML Kit ASR - 停止，最后结果: $result")
        return result
    }

    fun destroy() {
        try {
            recognizer?.destroy()
        } catch (_: Exception) {}
        recognizer = null
    }

    private fun parseAsrResult(json: String): String {
        return try {
            val sb = StringBuilder()
            val jsonArray = org.json.JSONArray(json)
            for (i in 0 until jsonArray.length()) {
                val obj = jsonArray.getJSONObject(i)
                sb.append(obj.optString("one_best", ""))
            }
            sb.toString()
        } catch (e: Exception) {
            json
        }
    }

    enum class AsrState { LISTENING, SPEAKING }
}