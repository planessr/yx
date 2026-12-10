package com.yunxin.yunxin_client

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat

/** 通知渠道与消息通知的创建，集中放这里便于统一改样式 */
object ImNotifications {

    const val CHANNEL_SERVICE = "im_service"
    const val CHANNEL_MESSAGES = "im_messages"
    const val SERVICE_NOTIFICATION_ID = 1001

    fun createChannels(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        // 常驻通知：前台服务用，优先级最低，不响不震
        val service = NotificationChannel(
            CHANNEL_SERVICE,
            "消息服务",
            NotificationManager.IMPORTANCE_MIN
        ).apply {
            description = "保持消息实时接收的常驻通知"
            setShowBadge(false)
            enableLights(false)
            enableVibration(false)
        }

        // 消息通知：正常优先级，响铃震动
        val messages = NotificationChannel(
            CHANNEL_MESSAGES,
            "新消息",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "收到新聊天消息时提醒"
            enableLights(true)
            enableVibration(true)
        }

        nm.createNotificationChannel(service)
        nm.createNotificationChannel(messages)
    }

    /** 前台服务的常驻通知 */
    fun buildServiceNotification(ctx: Context, text: String): Notification {
        val intent = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pi = PendingIntent.getActivity(
            ctx, 0, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(ctx, CHANNEL_SERVICE)
            .setSmallIcon(R.drawable.ic_stat_yingxun)
            .setContentTitle("萤讯")
            .setContentText(text)
            .setContentIntent(pi)
            .setOngoing(true)
            .setShowWhen(false)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    /** 一条新消息通知，同一个会话复用同一个通知 id，后到的消息覆盖前面的 */
    fun showMessage(ctx: Context, chatId: Long, title: String, body: String) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val intent = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("chat_id", chatId)
        }
        val pi = PendingIntent.getActivity(
            ctx,
            chatId.toInt(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notification = NotificationCompat.Builder(ctx, CHANNEL_MESSAGES)
            .setSmallIcon(R.drawable.ic_stat_yingxun)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pi)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .build()

        try {
            nm.notify(chatId.toInt(), notification)
        } catch (_: SecurityException) {
            // 用户没给通知权限，静默失败即可
        }
    }

    fun cancelMessage(ctx: Context, chatId: Long) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(chatId.toInt())
    }

    fun cancelAllMessages(ctx: Context) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancelAll()
    }
}