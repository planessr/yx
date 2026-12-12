package com.yingxun.app

import java.util.concurrent.CopyOnWriteArrayList

/**
 * 原生层到 Flutter 层的事件总线。
 * 服务在后台收到消息后往这里丢，MainActivity 的 EventChannel 转发给 Dart 层。
 */
object ImBus {

    private val listeners = CopyOnWriteArrayList<(Map<String, Any?>) -> Unit>()

    @Volatile
    var appInForeground: Boolean = false

    /** 待处理的"打开某个会话"请求（App 冷启动时通知点击早于 Flutter 就绪） */
    @Volatile
    var pendingChatId: Long = 0L

    fun subscribe(listener: (Map<String, Any?>) -> Unit) {
        if (!listeners.contains(listener)) listeners.add(listener)
    }

    fun unsubscribe(listener: (Map<String, Any?>) -> Unit) {
        listeners.remove(listener)
    }

    /** 待处理的通话动作（冷启动时 Flutter 还没就绪） */
    @Volatile
    var pendingCallAction: Map<String, Any?>? = null

    fun emitCallAction(
        action: String,
        callId: String,
        fromId: Long = 0L,
        fromName: String = ""
    ) {
        val payload = mapOf(
            "type" to "call_action",
            "action" to action,
            "call_id" to callId,
            "from" to fromId,
            "from_name" to fromName
        )
        if (listeners.isEmpty()) {
            pendingCallAction = payload
            return
        }
        emit(payload)
    }

    fun consumePendingCallAction(): Map<String, Any?>? {
        val p = pendingCallAction
        pendingCallAction = null
        return p
    }

    /**
     * 界面临时没起来的时候（比如来电把 App 拉起来、Flutter 还在重建），
     * 通话信令不能就这么丢掉，先存着，等界面订阅上来再补发。
     * 这是"别人一打给我就接不通、我自己打出去却正常"的关键：被叫要靠这条通路收协商请求。
     */
    private class PendingSignal(val at: Long, val event: Map<String, Any?>)

    private val pendingSignals = CopyOnWriteArrayList<PendingSignal>()

    fun emit(event: Map<String, Any?>) {
        if (listeners.isEmpty()) {
            val t = event["type"] as? String ?: ""
            if (t.startsWith("call") || t.startsWith("webrtc_")) {
                val now = System.currentTimeMillis()
                pendingSignals.removeAll { now - it.at > 120000 }
                pendingSignals.add(PendingSignal(now, event))
                while (pendingSignals.size > 30) pendingSignals.removeAt(0)
            }
            return
        }
        for (l in listeners) {
            try {
                l(event)
            } catch (_: Throwable) {
                // 单个订阅者异常不影响其他人
            }
        }
    }

    /** 还有没有没送出去的 */
    fun hasPending(): Boolean = pendingSignals.isNotEmpty()

    /** 界面订阅上来后，把之前没送到的通话信令补发一遍 */
    fun flushPendingSignals(send: (Map<String, Any?>) -> Unit) {
        val now = System.currentTimeMillis()
        val list = pendingSignals.toList()
        pendingSignals.clear()
        for (p in list) {
            if (now - p.at > 120000) continue
            try {
                send(p.event)
            } catch (_: Throwable) {
            }
        }
    }

    fun emitOpenChat(chatId: Long) {
        if (chatId <= 0) return
        if (listeners.isEmpty()) {
            pendingChatId = chatId
        } else {
            emit(mapOf("type" to "open_chat", "chat_id" to chatId))
        }
    }

    fun consumePendingChatId(): Long {
        val v = pendingChatId
        pendingChatId = 0L
        return v
    }
}