package com.yingxun.app

import android.content.Context
import android.media.AudioAttributes
import android.media.SoundPool
import java.io.File
import java.io.FileOutputStream
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.sin
import kotlin.random.Random

/**
 * 游戏音效：全部现场合成，不带音频资源文件。
 *
 * 生成一串 44.1k/16bit 单声道 WAV 丢进 cache，用 SoundPool 放，
 * 这样点击到出声没有解码延迟，也不占用安装包体积、不依赖网络。
 */
object Sfx {
    private const val RATE = 44100

    private var pool: SoundPool? = null
    private val ids = HashMap<String, Int>()
    private var muted = false

    /** 静音开关，只影响游戏音效 */
    fun setMuted(v: Boolean) {
        muted = v
    }

    /** 提前把所有音效合成好、加载进 SoundPool（进游戏页面时调一次） */
    @Synchronized
    fun warm(ctx: Context) {
        if (pool != null) return
        val p = SoundPool.Builder()
            .setMaxStreams(6)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_GAME)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            .build()
        pool = p
        val dir = File(ctx.cacheDir, "sfx")
        if (!dir.exists()) dir.mkdirs()

        for (name in NAMES) {
            try {
                val f = File(dir, "$name.wav")
                if (!f.exists() || f.length() < 100) {
                    val samples = synth(name)
                    FileOutputStream(f).use { it.write(wav(samples)) }
                }
                val input = f.inputStream()
                val id = p.load(input.fd, 0, f.length(), 1)
                input.close()
                if (id > 0) ids[name] = id
            } catch (_: Throwable) {
                // 某个音效坏了不影响玩
            }
        }
    }

    fun play(ctx: Context, name: String) {
        if (muted) return
        if (pool == null) warm(ctx)
        val p = pool ?: return
        val id = ids[name] ?: return
        val v = if (name == "rope") 0.34f else 0.85f
        try {
            p.play(id, v, v, 1, 0, 1f)
        } catch (_: Throwable) {
        }
    }

    private val NAMES = listOf(
        "jump", "pass", "fall", "save", "lose", "rope",
        "dice", "step", "good", "bad", "trap", "task", "win", "restart"
    )

    // ---------------------------------------------------------------- 合成

    private fun synth(name: String): FloatArray = when (name) {
        "jump" -> mix(
            sweep(300f, 640f, 120, 0.42f, 6.5f),
            noise(60, 0.10f, 14f, 1600f)
        )

        // 跳过一下：两个音往上叠，像"叮"的一下
        "pass" -> mix(
            place(bell(880f, 110, 0.34f), 0, 260),
            place(bell(1320f, 150, 0.26f), 60, 260)
        )

        // 绊倒：闷响 + 一下摩擦
        "fall" -> mix(
            sweep(170f, 58f, 200, 0.60f, 4.2f),
            noise(150, 0.34f, 9f, 900f)
        )

        // 拉起来：往上扫的一段，带点颤
        "save" -> mix(
            sweepVib(300f, 980f, 280, 0.40f, 3.4f, 26f),
            place(sweep(600f, 1500f, 160, 0.16f, 5f), 40, 320)
        )

        // 两个人都摔了：三个音往下走
        "lose" -> mix(
            place(sweep(660f, 520f, 130, 0.40f, 3.2f), 0, 520),
            place(sweep(520f, 470f, 130, 0.40f, 3.2f), 150, 520),
            place(sweep(392f, 300f, 220, 0.42f, 2.4f), 310, 520)
        )

        // 绳子划过空气，很轻
        "rope" -> whoosh(250, 0.34f, 1500f)

        // 骰子落桌：几下叠在一起的清脆木声
        "dice" -> mix(
            place(noise(35, 0.42f, 22f, 2600f), 0, 620),
            place(noise(30, 0.34f, 24f, 2200f), 90, 620),
            place(noise(30, 0.30f, 24f, 2400f), 180, 620),
            place(noise(26, 0.26f, 26f, 2800f), 270, 620),
            place(noise(22, 0.22f, 28f, 3000f), 360, 620),
            place(bell(1320f, 60, 0.22f), 470, 620),
            place(bell(1760f, 70, 0.18f), 490, 620)
        )

        // 走一格：很轻的一下
        "step" -> mix(
            place(sweep(720f, 520f, 70, 0.30f, 7f), 0, 90),
            place(noise(40, 0.12f, 22f, 3200f), 0, 90)
        )

        // 前进 / 好事：两个音往上
        "good" -> mix(
            place(bell(784f, 180, 0.30f), 0, 420),
            place(bell(1047f, 240, 0.28f), 110, 420)
        )

        // 后退 / 倒霉：两个音往下
        "bad" -> mix(
            place(sweep(620f, 480f, 150, 0.34f, 3.5f), 0, 400),
            place(sweep(480f, 360f, 200, 0.34f, 3.0f), 140, 400)
        )

        // 踩到陷阱：闷响 + 低音
        "trap" -> mix(
            place(sweep(190f, 70f, 220, 0.55f, 4.0f), 0, 460),
            place(noise(160, 0.26f, 10f, 700f), 0, 460),
            place(sweep(160f, 110f, 260, 0.28f, 3.0f), 180, 460)
        )

        // 指令格：温柔的小铃铛琶音
        "task" -> mix(
            place(bell(880f, 200, 0.24f), 0, 560),
            place(bell(1175f, 220, 0.22f), 90, 560),
            place(bell(1568f, 260, 0.20f), 180, 560)
        )

        // 回到起点：一路往下滑
        "restart" -> mix(
            place(sweep(660f, 180f, 420, 0.42f, 2.4f), 0, 560),
            place(noise(200, 0.16f, 8f, 1100f), 100, 560)
        )

        // 胜利：明亮的小号角
        "win" -> mix(
            place(bell(523f, 200, 0.34f), 0, 1200),
            place(bell(659f, 200, 0.34f), 120, 1200),
            place(bell(784f, 220, 0.34f), 240, 1200),
            place(bell(1047f, 460, 0.40f), 370, 1200),
            place(bell(1319f, 520, 0.26f), 520, 1200),
            place(bell(1568f, 620, 0.22f), 640, 1200)
        )

        else -> FloatArray(0)
    }

    private fun mix(vararg parts: FloatArray): FloatArray {
        var len = 0
        for (p in parts) if (p.size > len) len = p.size
        val out = FloatArray(len)
        for (p in parts) for (i in p.indices) out[i] += p[i]
        for (i in out.indices) out[i] = out[i].coerceIn(-0.92f, 0.92f)
        return out
    }

    private fun place(src: FloatArray, atMs: Int, total: Int): FloatArray {
        val out = FloatArray(total)
        val off = RATE * atMs / 1000
        for (i in src.indices) {
            val k = off + i
            if (k < total) out[k] += src[i]
        }
        return out
    }

    private fun attack(i: Int): Float {
        val a = RATE * 0.003f
        return if (i < a) i / a else 1f
    }

    private fun sweep(f0: Float, f1: Float, ms: Int, gain: Float, decay: Float): FloatArray {
        val n = maxOf(1, RATE * ms / 1000)
        val out = FloatArray(n)
        var ph = 0.0
        for (i in 0 until n) {
            val t = i.toFloat() / n
            val f = f0 + (f1 - f0) * t
            ph += 2 * PI * f / RATE
            val e = exp(-decay * t) * attack(i)
            out[i] = (sin(ph) * e).toFloat() * gain
        }
        return out
    }

    private fun sweepVib(
        f0: Float,
        f1: Float,
        ms: Int,
        gain: Float,
        decay: Float,
        vibHz: Float
    ): FloatArray {
        val n = maxOf(1, RATE * ms / 1000)
        val out = FloatArray(n)
        var ph = 0.0
        for (i in 0 until n) {
            val t = i.toFloat() / n
            val vib = 1f + 0.03f * sin(2 * PI * vibHz * i / RATE).toFloat()
            val f = (f0 + (f1 - f0) * t) * vib
            ph += 2 * PI * f / RATE
            val e = exp(-decay * t) * attack(i)
            out[i] = (sin(ph) * e).toFloat() * gain
        }
        return out
    }

    /** 带泛音的钟声 */
    private fun bell(f: Float, ms: Int, gain: Float): FloatArray {
        val n = maxOf(1, RATE * ms / 1000)
        val out = FloatArray(n)
        for (i in 0 until n) {
            val t = i.toFloat() / n
            val e = exp(-5.2f * t) * attack(i)
            val s = sin(2 * PI * f * i / RATE) +
                    0.42 * sin(2 * PI * f * 2.01 * i / RATE) +
                    0.16 * sin(2 * PI * f * 3.03 * i / RATE)
            out[i] = s.toFloat() * e * gain
        }
        return out
    }

    /** 噪声，做摩擦、风声 */
    private fun noise(ms: Int, gain: Float, decay: Float, lowpass: Float): FloatArray {
        val n = maxOf(1, RATE * ms / 1000)
        val out = FloatArray(n)
        val rnd = Random(7919)
        val a = min(0.99f, lowpass / RATE * 6.2f)
        var y = 0f
        for (i in 0 until n) {
            val t = i.toFloat() / n
            val x = rnd.nextFloat() * 2f - 1f
            y += a * (x - y)
            val e = exp(-decay * t) * attack(i)
            out[i] = y * e * gain
        }
        return out
    }

    /** 中间鼓起来的风声：绳子扫过去那一下 */
    private fun whoosh(ms: Int, gain: Float, lowpass: Float): FloatArray {
        val n = maxOf(1, RATE * ms / 1000)
        val out = FloatArray(n)
        val rnd = Random(104729)
        var y = 0f
        for (i in 0 until n) {
            val t = i.toFloat() / n
            val x = rnd.nextFloat() * 2f - 1f
            val a = (lowpass / RATE * 6.2f) * (0.35f + 0.65f * sin(PI * t).toFloat())
            y += a * (x - y)
            out[i] = y * sin(PI * t).toFloat() * gain
        }
        return out
    }

    private fun wav(samples: FloatArray): ByteArray {
        val dataLen = samples.size * 2
        val out = ByteArray(44 + dataLen)
        fun putStr(p: Int, s: String) {
            for (i in s.indices) out[p + i] = s[i].code.toByte()
        }
        fun putInt(p: Int, v: Int) {
            out[p] = (v and 0xFF).toByte()
            out[p + 1] = ((v shr 8) and 0xFF).toByte()
            out[p + 2] = ((v shr 16) and 0xFF).toByte()
            out[p + 3] = ((v shr 24) and 0xFF).toByte()
        }
        fun putShort(p: Int, v: Int) {
            out[p] = (v and 0xFF).toByte()
            out[p + 1] = ((v shr 8) and 0xFF).toByte()
        }
        putStr(0, "RIFF")
        putInt(4, 36 + dataLen)
        putStr(8, "WAVE")
        putStr(12, "fmt ")
        putInt(16, 16)
        putShort(20, 1) // PCM
        putShort(22, 1) // 单声道
        putInt(24, RATE)
        putInt(28, RATE * 2)
        putShort(32, 2)
        putShort(34, 16)
        putStr(36, "data")
        putInt(40, dataLen)
        var p = 44
        for (s in samples) {
            val v = (s.coerceIn(-1f, 1f) * 32767).toInt()
            out[p] = (v and 0xFF).toByte()
            out[p + 1] = ((v shr 8) and 0xFF).toByte()
            p += 2
        }
        return out
    }
}