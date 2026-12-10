package com.yingxun.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat

/**
 * 来电通知：锁屏也能亮起来，带接听和拒绝。
 * 通话必须靠 WebRTC，所以"接听"要把 App 拉到前台；"拒绝"不用，后台直接回给对方。
 */
object ImCallNotifications {

    const val CHANNEL_CALL = "im_calls"
    const val CALL_NOTIFICATION_ID = 2001

    fun createChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val ch = NotificationChannel(
            CHANNEL_CALL,
            "语音通话",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "有人打语音电话给你时提醒"
            enableLights(true)
            enableVibration(true)
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        nm.createNotificationChannel(ch)
    }

    fun showIncoming(ctx: Context, callId: String, fromName: String, fromId: Long) {
        if (callId.isEmpty()) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        // 点通知本体或接听都拉起 App
        val open = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("call_action", "accept")
            putExtra("call_id", callId)
        }
        val fullScreen = PendingIntent.getActivity(
            ctx, 0, open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val acceptIntent = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("call_action", "accept")
            putExtra("call_id", callId)
        }
        val acceptPi = PendingIntent.getActivity(
            ctx, 1, acceptIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val rejectIntent = Intent(ctx, CallActionReceiver::class.java).apply {
            action = CallActionReceiver.ACTION_REJECT
            putExtra("call_id", callId)
        }
        val rejectPi = PendingIntent.getBroadcast(
            ctx, 2, rejectIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val n = NotificationCompat.Builder(ctx, CHANNEL_CALL)
            .setSmallIcon(R.drawable.ic_stat_yingxun)
            .setContentTitle("$fromName 来电")
            .setContentText("语音通话")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setAutoCancel(false)
            .setFullScreenIntent(fullScreen, true)
            .setContentIntent(fullScreen)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .addAction(R.drawable.ic_stat_yingxun, "拒绝", rejectPi)
            .addAction(R.drawable.ic_stat_yingxun, "接听", acceptPi)
            .build()

        try {
            nm.notify(CALL_NOTIFICATION_ID, n)
        } catch (_: SecurityException) {
        }
        ImBus.emit(
            mapOf(
                "type" to "call_ringing_ui",
                "call_id" to callId,
                "from" to fromId,
                "from_name" to fromName
            )
        )
    }

    fun cancelCall(ctx: Context) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(CALL_NOTIFICATION_ID)
    }
}