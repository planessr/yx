package com.yunxin.yunxin_client

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** 开机后若用户此前开着消息服务，自动恢复 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_BOOT_COMPLETED) {
            ImForegroundService.restartIfEnabled(context)
        }
    }
}