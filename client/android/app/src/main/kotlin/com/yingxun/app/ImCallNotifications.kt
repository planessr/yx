package com.yingxun.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.Person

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

        // 全屏拉起：只打开来电界面，绝不自动接听
        val open = Intent(ctx, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("call_action", "open")
            putExtra("call_id", callId)
            putExtra("from_call", true)
            putExtra("from_id", fromId)
            putExtra("from_name", fromName)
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

        val builder = NotificationCompat.Builder(ctx, CHANNEL_CALL)
            .setSmallIcon(R.drawable.ic_stat_yingxun)
            .setContentTitle("$fromName 来电")
            .setContentText("语音通话")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setAutoCancel(false)
            // 同一通电话被重复推送时不重复响铃、不重复震动，不然会像疯了一样一直弹
            .setOnlyAlertOnce(true)
            .setFullScreenIntent(fullScreen, true)
            .setContentIntent(fullScreen)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

        // Android 12 起用系统的通话样式：这样系统才当成"电话"对待，
        // 锁屏和息屏时才会真的把界面顶上来，而不是缩成一条横幅
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val person = Person.Builder().setName(fromName).setImportant(true).build()
            builder.setStyle(
                NotificationCompat.CallStyle.forIncomingCall(person, rejectPi, acceptPi)
            )
        } else {
            builder.addAction(R.drawable.ic_stat_yingxun, "拒绝", rejectPi)
            builder.addAction(R.drawable.ic_stat_yingxun, "接听", acceptPi)
        }
        val n = builder.build()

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