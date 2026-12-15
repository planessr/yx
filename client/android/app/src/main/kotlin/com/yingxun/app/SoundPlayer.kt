package com.yingxun.app

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log

/**
 * 兜底播放器。
 *
 * 通知渠道里的声音是靠 URI 交给系统去播的，`android.resource://` 这种写法在 MIUI / HyperOS
 * 上经常被静默丢弃：渠道读出来"有铃声、级别 4"，实际一点声都没有。模拟器（原生 AOSP）正常，
 * 一到小米就哑，表现完全一致。
 *
 * 所以小米系机型上由我们自己用 MediaPlayer 播一遍：音频来自同一份 res/raw，
 * 走 AudioAttributes.USAGE_NOTIFICATION，受通知音量控制，不打断正在放的音乐。
 */
object SoundPlayer {

    private const val TAG = "YingxunRing"

    private var msg: MediaPlayer? = null

    @Volatile
    private var ring: MediaPlayer? = null
    private var ringGuard: Runnable? = null
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())

    /** 只有这几家在通知渠道上不可靠，其它 ROM 交给系统播，避免双响 */
    private val needsManual: Boolean by lazy {
        val m = (android.os.Build.MANUFACTURER ?: "").lowercase()
        val b = (android.os.Build.BRAND ?: "").lowercase()
        listOf("xiaomi", "redmi", "poco").any { m.contains(it) || b.contains(it) }
    }

    private fun notificationsOn(ctx: Context): Boolean {
        return try {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE)
                as android.app.NotificationManager
            nm.areNotificationsEnabled()
        } catch (_: Exception) {
            true
        }
    }

    private fun build(ctx: Context, resId: Int, usage: Int, loop: Boolean): MediaPlayer? {
        if (resId == 0) return null
        var afd: android.content.res.AssetFileDescriptor? = null
        return try {
            afd = ctx.resources.openRawResourceFd(resId)
            if (afd == null) return null
            val p = MediaPlayer()
            p.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(usage)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            p.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
            p.isLooping = loop
            p.prepare()
            p.start()
            p
        } catch (_: Exception) {
            null
        } finally {
            try {
                afd?.close()
            } catch (_: Exception) {
            }
        }
    }

    /** 收到新消息时"叮"一声 */
    fun playMessage(ctx: Context, sound: String) {
        if (!needsManual || !notificationsOn(ctx)) return
        val res = when (sound) {
            "drop" -> R.raw.msg_drop
            "wood" -> R.raw.msg_wood
            "pop" -> R.raw.msg_pop
            "wechat" -> R.raw.msg_wechat
            else -> R.raw.msg_bell
        }
        try {
            msg?.release()
        } catch (_: Exception) {
        }
        msg = build(ctx, res, AudioAttributes.USAGE_NOTIFICATION, false)?.apply {
            setOnCompletionListener {
                try {
                    it.release()
                } catch (_: Exception) {
                }
            }
        }
        vibrate(ctx)
    }

    /** 消息震动：两下短的，跟铃声一起出现 */
    private fun vibrate(ctx: Context) {
        if (!ImNotifications.messageVibrate(ctx)) return
        try {
            val v: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = ctx.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                ctx.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (v == null || !v.hasVibrator()) return
            val pattern = longArrayOf(0, 140, 90, 140)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                v.vibrate(VibrationEffect.createWaveform(pattern, -1))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(pattern, -1)
            }
        } catch (_: Throwable) {
        }
    }

    /** 现在有没有铃声在响：通话页诊断用，能直接看出是不是"停铃没生效" */
    fun isRinging(): Boolean = ring != null

    /** 来电响铃，循环直到接通或挂断 */
    fun startRing(ctx: Context, ringtone: String) {
        Log.i(TAG, "startRing ringtone=$ringtone manual=$needsManual ringing=${ring != null}")
        if (!needsManual || !notificationsOn(ctx)) return
        val res = when (ringtone) {
            "uke" -> R.raw.ring_uke
            "edm" -> R.raw.ring_edm
            "wechat" -> R.raw.ring_wechat
            else -> R.raw.ring_wood
        }
        stopRing()
        ring = build(ctx, res, AudioAttributes.USAGE_NOTIFICATION_RINGTONE, true)
        // 兜底：任何原因没收到"挂断"，60 秒后也必须闭嘴
        ringGuard = Runnable {
            try {
                ring?.stop()
            } catch (_: Exception) {
            }
        }.also { handler.postDelayed(it, 60000) }
    }

    fun stopRing() {
        val had = ring != null
        Log.i(TAG, "stopRing had=$had")
        ringGuard?.let { handler.removeCallbacks(it) }
        ringGuard = null
        val p = ring
        ring = null
        if (p == null) return
        // 先把引用摘掉再停：这样即使 stop 抛异常，也不会留下一个停不掉的实例
        try {
            p.setVolume(0f, 0f)
        } catch (_: Exception) {
        }
        try {
            p.isLooping = false
        } catch (_: Exception) {
        }
        try {
            if (p.isPlaying) p.stop()
        } catch (_: Exception) {
        }
        try {
            p.reset()
        } catch (_: Exception) {
        }
        try {
            p.release()
        } catch (_: Exception) {
        }
    }
}