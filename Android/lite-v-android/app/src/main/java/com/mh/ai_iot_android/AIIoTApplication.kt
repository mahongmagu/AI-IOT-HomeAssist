package com.mh.ai_iot_android

import android.app.Application
import com.huawei.agconnect.AGConnectInstance
import com.mh.ai_iot_android.util.LoginStorage

class AIIoTApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        AGConnectInstance.initialize(this)
        LoginStorage.init(this)
    }
}