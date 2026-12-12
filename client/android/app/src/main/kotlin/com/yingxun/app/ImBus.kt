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

    fun emit(event: Map<String, Any?>) {
        for (l in listeners) {
            try {
                l(event)
            } catch (_: Throwable) {
                // 单个订阅者异常不影响其他人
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