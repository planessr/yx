package com.yingxun.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import org.json.JSONObject

/**
 * 通知栏上的"拒绝"：不用把 App 拉到前台，
 * 直接借用后台长连接回一条拒接给服务器。
 */
class CallActionReceiver : BroadcastReceiver() {

    companion object {
        const val ACTION_REJECT = "com.yingxun.app.CALL_REJECT"
    }

    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action != ACTION_REJECT) return
        val callId = intent.getStringExtra("call_id") ?: return
        if (callId.isEmpty()) return

        val payload = JSONObject().apply {
            put("type", "call_reject")
            put("data", JSONObject().put("call_id", callId))
        }.toString()

        try {
            ImForegroundService.sendRaw(payload)
        } catch (_: Throwable) {
        }

        ImCallNotifications.cancelCall(ctx, callId)
        ImBus.emit(mapOf("type" to "call_action", "action" to "reject", "call_id" to callId))
    }
}