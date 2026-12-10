package com.yunxin.yunxin_client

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