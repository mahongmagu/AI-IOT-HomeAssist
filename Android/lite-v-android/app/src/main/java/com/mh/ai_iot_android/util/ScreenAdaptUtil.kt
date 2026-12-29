package com.mh.ai_iot_android.util

import android.content.Context
import android.content.res.Configuration

object ScreenAdaptUtil {
    fun getDeviceGroupColumns(context: Context): Int {
        val config = context.resources.configuration
        val screenWidthDp = config.screenWidthDp

        return when {
            screenWidthDp >= 840 -> 3
            screenWidthDp >= 600 -> 2
            else -> 2
        }
    }

    fun getDeviceUnitColumns(context: Context): Int {
        val config = context.resources.configuration
        val screenWidthDp = config.screenWidthDp

        return when {
            screenWidthDp >= 840 -> 2
            screenWidthDp >= 600 -> 2
            else -> 1
        }
    }

    fun isTablet(context: Context): Boolean {
        return context.resources.configuration.screenWidthDp >= 600
    }
}