package com.yingxun.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat

/** 通知渠道与消息通知的创建，集中放这里便于统一改样式 */
object ImNotifications {

    const val CHANNEL_SERVICE = "im_service"
    // Android 8 之后渠道的铃声改不了，所以每种提示音各用一个渠道，
    // 切换时只保留选中的那个，系统设置里始终只有一个"新消息"
    private const val CHANNEL_PREFIX = "im_msg_v4_"
    const val SERVICE_NOTIFICATION_ID = 1001

    /** 可选的新消息提示音：id 与 res/raw 里的文件名一致 */
    val MESSAGE_SOUNDS = listOf("bell", "drop", "wood", "pop", "wechat")

    private const val KEY_SOUND = "message_sound"
    private const val KEY_VIBRATE = "message_vibrate"

    fun messageSound(ctx: Context): String {
        val s = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_SOUND, "bell") ?: "bell"
        return if (MESSAGE_SOUNDS.contains(s)) s else "bell"
    }

    fun setMessageSound(ctx: Context, id: String) {
        if (!MESSAGE_SOUNDS.contains(id)) return
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_SOUND, id).apply()
        createChannels(ctx)
    }

    /** 新消息要不要震（默认震） */
    fun messageVibrate(ctx: Context): Boolean {
        return ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getBoolean(KEY_VIBRATE, true)
    }

    fun setMessageVibrate(ctx: Context, on: Boolean) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_VIBRATE, on).apply()
    }

    fun channelFor(ctx: Context): String {
        val id = CHANNEL_PREFIX + messageSound(ctx)
        ensureMessageChannel(ctx, id, messageSound(ctx))
        return id
    }

    private const val PREFS = "im_prefs"
    private const val KEY_NOTIFY = "notify_enabled"
    private const val KEY_UNREAD_PREFIX = "unread_"

    /** 用户有没有在设置里打开消息通知 */
    fun notifyEnabled(ctx: Context): Boolean {
        val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        return sp.getBoolean(KEY_NOTIFY, true)
    }

    fun setNotifyEnabled(ctx: Context, on: Boolean) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putBoolean(KEY_NOTIFY, on).apply()
    }

    /** 同一会话累计未读数，用来在通知上显示"3 条新消息" */
    fun bumpUnread(ctx: Context, chatId: Long): Int {
        val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val key = KEY_UNREAD_PREFIX + chatId
        val n = sp.getInt(key, 0) + 1
        sp.edit().putInt(key, n).apply()
        return n
    }

    fun resetUnread(ctx: Context, chatId: Long) {
        val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        sp.edit().remove(KEY_UNREAD_PREFIX + chatId).apply()
    }

    fun resetAllUnread(ctx: Context) {
        val sp = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val ed = sp.edit()
        for (k in sp.all.keys) {
            if (k.startsWith(KEY_UNREAD_PREFIX)) ed.remove(k)
        }
        ed.apply()
    }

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
            setSound(null, null)
        }

        nm.createNotificationChannel(service)

        // 只保留当前选中音色的渠道，其余清掉，避免设置页堆一堆"新消息"
        val keep = channelFor(ctx)
        try {
            for (ch in nm.notificationChannels) {
                val legacy = ch.id.startsWith(CHANNEL_PREFIX) || ch.id.startsWith("im_msg_")
                if (legacy && ch.id != keep) {
                    nm.deleteNotificationChannel(ch.id)
                }
            }
            nm.deleteNotificationChannel("im_messages")
            nm.deleteNotificationChannel("im_messages_v2")
        } catch (_: Exception) {
        }
    }

    /** 按音色建渠道：声音取自 res/raw，响一次就停，不循环 */
    fun ensureMessageChannel(ctx: Context, id: String, soundId: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val existing = nm.getNotificationChannel(id)
        if (existing != null) {
            // 渠道一旦建好，声音和震动就锁死在系统里，代码再改也没用。
            // 如果这个渠道现在是哑的（sound 为空），删掉重建，否则用户怎么调设置都不响。
            if (existing.sound != null) return
            try {
                nm.deleteNotificationChannel(id)
            } catch (_: Exception) {
            }
        }
        // 直接引用资源，别用 getIdentifier：动态查名字会被资源压缩当成没用到删掉
        val resId = when (soundId) {
            "drop" -> R.raw.msg_drop
            "wood" -> R.raw.msg_wood
            "pop" -> R.raw.msg_pop
            "wechat" -> R.raw.msg_wechat
            else -> R.raw.msg_bell
        }
        val uri = if (resId != 0) {
            Uri.parse("android.resource://" + ctx.packageName + "/" + resId)
        } else {
            RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        }
        val ch = NotificationChannel(id, "新消息", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "收到新聊天消息时弹横幅、响铃并震动"
            enableLights(true)
            lightColor = 0xFFC6F04D.toInt()
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 180, 120, 180)
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setSound(
                uri,
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .build()
            )
        }
        nm.createNotificationChannel(ch)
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
    fun showMessage(
        ctx: Context,
        chatId: Long,
        title: String,
        body: String,
        count: Int = 1,
        avatarUrl: String? = null
    ) {
        if (!notifyEnabled(ctx)) return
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

        val text = if (count > 1) "$body（共 $count 条未读）" else body
        val channel = channelFor(ctx)
        val builder = NotificationCompat.Builder(ctx, channel)
            .setSmallIcon(R.drawable.ic_stat_yingxun)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setNumber(count)
            .setAutoCancel(true)
            .setContentIntent(pi)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(false)
            .setGroup("im_chat_" + chatId)
            .setDefaults(NotificationCompat.DEFAULT_ALL)

        try {
            nm.notify(notifId(chatId), builder.build())
            // 小米系机型上渠道里的自定义铃声会被系统吞掉，这里自己补一声
            SoundPlayer.playMessage(ctx, messageSound(ctx))
        } catch (_: SecurityException) {
            // 用户没给通知权限，静默失败即可
        }

        // 头像下载好了再补一张大图上去：不阻塞收消息，下载失败也不影响通知
        if (!avatarUrl.isNullOrBlank()) {
            Thread {
                val bmp = loadAvatar(avatarUrl) ?: return@Thread
                if (!notifyEnabled(ctx)) return@Thread
                try {
                    val withAvatar = NotificationCompat.Builder(ctx, channelFor(ctx))
                        .setSmallIcon(R.drawable.ic_stat_yingxun)
                        .setLargeIcon(bmp)
                        .setContentTitle(title)
                        .setContentText(text)
                        .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                        .setNumber(count)
                        .setAutoCancel(true)
                        .setContentIntent(pi)
                        .setPriority(NotificationCompat.PRIORITY_HIGH)
                        .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                        .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                        .setOnlyAlertOnce(true)
                        .setGroup("im_chat_" + chatId)
                        .build()
                    nm.notify(notifId(chatId), withAvatar)
                } catch (_: Exception) {
                }
            }.start()
        }
    }

    /** 拉对方头像，限制大小，失败就当没有 */
    private fun loadAvatar(url: String): android.graphics.Bitmap? {
        var conn: java.net.HttpURLConnection? = null
        return try {
            conn = (java.net.URL(url).openConnection() as java.net.HttpURLConnection).apply {
                connectTimeout = 5000
                readTimeout = 5000
                instanceFollowRedirects = true
            }
            if (conn.responseCode != 200) return null
            val bytes = conn.inputStream.use { it.readBytes() }
            if (bytes.isEmpty() || bytes.size > 3 * 1024 * 1024) return null
            val bmp = android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                ?: return null
            // 通知栏用不到大图，缩到 256 省内存
            val side = 256
            android.graphics.Bitmap.createScaledBitmap(bmp, side, side, true)
        } catch (_: Exception) {
            null
        } finally {
            conn?.disconnect()
        }
    }

    // 通知 id 用 chatId 的低位，避免和前台服务那条 1001 撞上
    private fun notifId(chatId: Long): Int {
        val v = (chatId % 100000L).toInt()
        return 2000 + v
    }

    fun cancelMessage(ctx: Context, chatId: Long) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(notifId(chatId))
        resetUnread(ctx, chatId)
    }

    fun cancelAllMessages(ctx: Context) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val all = nm.activeNotifications
        for (n in all) {
            if (n.id != SERVICE_NOTIFICATION_ID) nm.cancel(n.id)
        }
        resetAllUnread(ctx)
    }
}