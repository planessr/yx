package com.yingxun.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import android.util.Log
import androidx.core.app.Person

/**
 * 来电通知：锁屏也能亮起来，带接听和拒绝。
 * 通话必须靠 WebRTC，所以"接听"要把 App 拉到前台；"拒绝"不用，后台直接回给对方。
 */
object ImCallNotifications {

    const val CALL_NOTIFICATION_ID = 2001

    private const val PREFS = "im_prefs"
    private const val KEY_RING = "call_ring"
    private const val CHANNEL_PREFIX = "im_call_v4_"

    /** 可选来电铃声，id 对应 res/raw/ring_<id> */
    val RING_SOUNDS = listOf("wood", "uke", "edm", "wechat")

    fun ringtone(ctx: Context): String {
        val s = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_RING, "wood") ?: "wood"
        return if (RING_SOUNDS.contains(s)) s else "wood"
    }

    fun setRingtone(ctx: Context, id: String) {
        if (!RING_SOUNDS.contains(id)) return
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(KEY_RING, id).apply()
        createChannel(ctx)
    }

    private fun resOf(id: String): Int = when (id) {
        "uke" -> R.raw.ring_uke
        "edm" -> R.raw.ring_edm
        "wechat" -> R.raw.ring_wechat
        else -> R.raw.ring_wood
    }

    /** 每个铃声一个渠道，切换时只留当前那个 */
    fun channelFor(ctx: Context): String {
        val id = CHANNEL_PREFIX + ringtone(ctx)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val existing = nm.getNotificationChannel(id)
            if (existing != null && existing.sound == null) {
                try {
                    nm.deleteNotificationChannel(id)
                } catch (_: Exception) {
                }
            }
            if (nm.getNotificationChannel(id) == null) {
                val uri = Uri.parse("android.resource://" + ctx.packageName + "/" + resOf(ringtone(ctx)))
                val ch = NotificationChannel(id, "语音通话", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "有人打语音电话给你时提醒"
                    enableLights(true)
                    lightColor = 0xFFC6F04D.toInt()
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 260, 200, 260)
                    setShowBadge(true)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    setSound(
                        uri,
                        AudioAttributes.Builder()
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                            .build()
                    )
                }
                nm.createNotificationChannel(ch)
            }
        }
        return id
    }

    private var previewer: android.media.MediaPlayer? = null

    /** 设置页试听：直接播 res/raw，跟真正响铃是同一个文件 */
    fun preview(ctx: Context, id: String) {
        try {
            previewer?.release()
            previewer = android.media.MediaPlayer.create(ctx, resOf(id))?.apply {
                setVolume(1f, 1f)
                setOnCompletionListener { it.release() }
                start()
            }
        } catch (_: Exception) {
        }
    }

    fun stopPreview() {
        try {
            previewer?.release()
        } catch (_: Exception) {
        }
        previewer = null
    }

    fun createChannel(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val keep = channelFor(ctx)
        try {
            for (ch in nm.notificationChannels) {
                val legacy = ch.id.startsWith(CHANNEL_PREFIX) || ch.id.startsWith("im_call_")
                if (legacy && ch.id != keep) {
                    nm.deleteNotificationChannel(ch.id)
                }
            }
            nm.deleteNotificationChannel("im_calls")
        } catch (_: Exception) {
        }
    }

    /** @return 真的要展示这通来电才返回 true；已接听/已处理的返回 false，调用方别再拉起界面 */
    fun showIncoming(ctx: Context, callId: String, fromName: String, fromId: Long): Boolean {
        if (deadCalls.contains(callId)) return false
        if (callId.isEmpty()) return false
        // 同一通电话重复推送（App 回前台时服务端会补推一次）：已经响着就不再起一次铃声。
        // 以前这里会重新 notify + 重新 startRing，App 回前台补推一下，铃声就又从头响一遍，
        // 而这通电话可能已经接听了，Flutter 那边状态不是"响铃中"，没人再去停它 —— 一直响到 60 秒兜底。
        if (ringingCallId == callId) return false
        // 已经接听过的这通：不管谁再推一次来电，都绝不重新响铃、也不再弹来电界面
        if (answeredRecently(ctx, callId)) {
            Log.i(TAG, "showIncoming 跳过：这通已接听 id=$callId")
            return false
        }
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

        val builder = NotificationCompat.Builder(ctx, channelFor(ctx))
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
            ringingCallId = callId
            nm.notify(CALL_NOTIFICATION_ID, n)
            // 同上：MIUI/HyperOS 不认 android.resource:// 的渠道铃声，自己循环播
            SoundPlayer.startRing(ctx, ringtone(ctx))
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
        return true
    }

    /** 已经处理过的通话：服务端偶尔会重推 call_incoming，不能让它把铃声又拉起来 */
    private val deadCalls = java.util.Collections.synchronizedSet(mutableSetOf<String>())

    /** 当前正在响铃的那通（铃声只能有一份，重复推送不再起铃） */
    @Volatile
    private var ringingCallId: String = ""

    private const val TAG = "YingxunRing"
    private const val KEY_ANSWERED_ID = "call_answered_id"
    private const val KEY_ANSWERED_AT = "call_answered_at"

    /**
     * 记下"这通已经接听了"。写进 SharedPreferences 而不是只放内存：
     * 小米在后台会冻进程、甚至杀掉重启，内存里的标记一没，服务端补推一次来电
     * 就又能把铃声拉起来 —— 接通了还在响，就是这么来的。
     */
    fun markAnswered(ctx: Context, callId: String) {
        Log.i(TAG, "markAnswered id=$callId")
        if (callId.isEmpty()) return
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString(KEY_ANSWERED_ID, callId)
            .putLong(KEY_ANSWERED_AT, System.currentTimeMillis())
            .apply()
    }

    /** 这通是不是已经接过电话了（6 小时内有效，跨进程/重启都记得） */
    private fun answeredRecently(ctx: Context, callId: String): Boolean {
        val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val id = p.getString(KEY_ANSWERED_ID, "") ?: ""
        if (id.isEmpty() || id != callId) return false
        val at = p.getLong(KEY_ANSWERED_AT, 0L)
        return System.currentTimeMillis() - at < 6 * 3600_000L
    }

    /**
     * 只把顶部那条来电横幅撤掉，铃声继续响。
     * 用户已经看着全屏来电界面了，再顶一条横幅纯属遮挡。
     */
    fun dismissBanner(ctx: Context) {
        try {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(CALL_NOTIFICATION_ID)
        } catch (_: Exception) {
        }
    }

    fun cancelCall(ctx: Context, callId: String? = null) {
        val target = callId?.takeIf { it.isNotBlank() } ?: ringingCallId
        if (target.isNotEmpty()) {
            deadCalls.add(target)
            if (deadCalls.size > 32) deadCalls.clear()
            if (target == ringingCallId) ringingCallId = ""
        }
        Log.i(TAG, "cancelCall target=$target ringing=$ringingCallId")
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(CALL_NOTIFICATION_ID)
        SoundPlayer.stopRing()
    }
}