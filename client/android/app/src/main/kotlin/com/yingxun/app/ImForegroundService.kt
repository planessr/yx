package com.yingxun.app

import android.app.NotificationManager
import android.app.Service
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/**
 * 前台服务：App 退到后台后由它持有唯一一条长连接。
 * 收到消息时，App 在后台就发通知，App 在前台就把事件交给 Flutter 刷新界面。
 */
class ImForegroundService : Service() {

    companion object {
        private const val TAG = "ImService"
        const val PREFS = "im_prefs"
        private const val K_BASE_URL = "base_url"
        private const val K_TOKEN = "token"
        private const val K_USER_ID = "user_id"
        private const val K_ENABLED = "enabled"

        @Volatile
        var running: Boolean = false

        /** 长连接当前状态：null 未知、true 已连上、false 断开。
            用来在 Flutter 重启订阅后补发状态，否则界面会一直停在"连接中"。 */
        @Volatile
        var connected: Boolean? = null
            private set

        @Volatile
        private var instance: ImForegroundService? = null

        /** Flutter 侧要发已读、正在输入等指令时，交给当前连接发出去 */
        fun sendRaw(raw: String) {
            instance?.sendText(raw)
        }

        /** 记录参数并启动服务 */
        fun start(ctx: Context, baseUrl: String, token: String, userId: Long) {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString(K_BASE_URL, baseUrl)
                .putString(K_TOKEN, token)
                .putLong(K_USER_ID, userId)
                .putBoolean(K_ENABLED, true)
                .apply()
            val intent = Intent(ctx, ImForegroundService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(intent)
                } else {
                    ctx.startService(intent)
                }
            } catch (e: Exception) {
                Log.w(TAG, "启动服务失败: ${e.message}")
            }
        }

        fun stop(ctx: Context) {
            ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putBoolean(K_ENABLED, false).apply()
            ctx.stopService(Intent(ctx, ImForegroundService::class.java))
        }

        /** 开机或进程被杀后，按上次保存的参数恢复 */
        fun restartIfEnabled(ctx: Context) {
            val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (!p.getBoolean(K_ENABLED, false)) return
            val base = p.getString(K_BASE_URL, null) ?: return
            val token = p.getString(K_TOKEN, null) ?: return
            start(ctx, base, token, p.getLong(K_USER_ID, 0))
        }
    }

    private val httpClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .pingInterval(20, TimeUnit.SECONDS)
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .retryOnConnectionFailure(true)
            .build()
    }

    /** 长连接断着的时候用它拉消息：WebSocket 走不通也能收到通知 */
    private val pollClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .build()
    }
    private var pollRunnable: Runnable? = null

    private val handler = Handler(Looper.getMainLooper())
    private var socket: WebSocket? = null
    private var reconnectTask: Runnable? = null
    private var retryCount = 0
    /** 连续失败次数：太多就别再无限自旋，免得通知栏一直闪"正在连接" */
    private var failCount = 0
    private var lastCallUiAt = 0L
    private var lastCallUiId = ""
    private var paused = false
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var myUserId = 0L
    private var wsUrl: String? = null
    private var destroyed = false

    override fun onCreate() {
        super.onCreate()
        destroyed = false
        instance = this
        ImNotifications.createChannels(this)
        ImCallNotifications.createChannel(this)
        startForegroundCompat("正在连接…")
        running = true
        registerNetworkWatcher()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val base = intent?.getStringExtra("base_url") ?: prefs.getString(K_BASE_URL, null)
        val token = intent?.getStringExtra("token") ?: prefs.getString(K_TOKEN, null)
        myUserId = prefs.getLong(K_USER_ID, 0)

        if (base.isNullOrBlank() || token.isNullOrBlank()) {
            Log.w(TAG, "缺少服务器地址或令牌，停止服务")
            stopSelf()
            return START_NOT_STICKY
        }

        // 用户回到 App 就算手动恢复，之前暂停的自旋重新开始
        paused = false
        failCount = 0

        val newUrl = buildWsUrl(base, token)
        val urlChanged = wsUrl != null && wsUrl != newUrl
        wsUrl = newUrl

        // 已经在连且地址没变：绝不重建。以前这里会把正在重连的连接再掐一次，
        // 来电时界面一拉起就断线，断了服务端又补推来电，来回死循环。
        if (socket != null && !urlChanged) {
            if (connected == true) {
                ImBus.emit(mapOf("type" to "_connected"))
            } else {
                // 断着的话，把排队等退避的那次重连提前做一次就行，不动现有连接
                reconnectTask?.let { handler.removeCallbacks(it) }
                retryCount = 0
                if (reconnectTask == null) scheduleReconnect()
            }
            return START_STICKY
        }

        socket?.close(1000, "restart")
        socket = null
        connect()
        startPolling()
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTaskRemoved(rootIntent: Intent?) {
        // 用户把 App 从最近任务里划掉：服务已经被系统停掉的话，用闹钟拉一次
        try {
            val restart = Intent(applicationContext, ImForegroundService::class.java)
            // 用 getForegroundService：安卓 8 以后后台起普通服务会被拒，前台服务才允许
            val pi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                PendingIntent.getForegroundService(
                    this, 1001, restart,
                    PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE
                )
            } else {
                PendingIntent.getService(
                    this, 1001, restart,
                    PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE
                )
            }
            val am = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            am.set(AlarmManager.RTC, System.currentTimeMillis() + 1500, pi)
        } catch (_: Exception) {
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        destroyed = true
        running = false
        connected = null
        if (instance === this) instance = null
        reconnectTask?.let { handler.removeCallbacks(it) }
        pollRunnable?.let { handler.removeCallbacks(it) }
        pollRunnable = null
        handler.removeCallbacksAndMessages(null)
        try {
            netCallback?.let {
                (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
                    .unregisterNetworkCallback(it)
            }
        } catch (_: Exception) {
        }
        netCallback = null
        socket?.close(1000, "service destroyed")
        socket = null
        super.onDestroy()
    }

    /** 给 Flutter 用的发送入口，指令走同一条连接 */
    fun sendText(raw: String) {
        val s = socket
        if (s == null) {
            Log.w(TAG, "连接未就绪，指令丢弃")
            return
        }
        s.send(raw)
    }

    // ---------------- 连接 ----------------

    private fun buildWsUrl(base: String, token: String): String {
        var b = base.trim().trimEnd('/')
        b = when {
            b.startsWith("https://") -> "wss://" + b.removePrefix("https://")
            b.startsWith("http://") -> "ws://" + b.removePrefix("http://")
            b.startsWith("wss://") || b.startsWith("ws://") -> b
            else -> "ws://$b"
        }
        return "$b/ws?token=$token"
    }

    private fun connect() {
        if (destroyed) return
        val url = wsUrl ?: return
        updateServiceNotification("消息接收中")

        val request = Request.Builder().url(url).build()
        socket = httpClient.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                retryCount = 0
                failCount = 0
                paused = false
                connected = true
                ImBus.emit(mapOf("type" to "_connected"))
                updateServiceNotification("消息服务运行中")
                Log.i(TAG, "长连接已建立")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                handleServerMessage(text)
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                onDisconnected("连接已关闭 ($code)")
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                onDisconnected("连接失败: ${t.message}")
            }
        })

        // 卡在握手阶段（隧道没起来最常见）：20 秒还没连上就掐掉重来
        val thisSocket = socket
        handler.postDelayed({
            if (!destroyed && connected != true && socket != null && socket === thisSocket) {
                Log.w(TAG, "握手超时，重新连接")
                thisSocket?.cancel()
            }
        }, 30000)
    }

    private fun onDisconnected(reason: String) {
        Log.w(TAG, reason)
        connected = false
        ImBus.emit(mapOf("type" to "_disconnected"))

        if (!isOnline()) {
            // 没网就别自旋，等系统广播回来再连
            updateServiceNotification("无网络，恢复后自动连接")
            return
        }
        failCount++
        if (failCount >= 20) {
            // 连着失败二十次：先别自旋耗电，只留轮询保底，五分钟后再悄悄试一次实时连接
            paused = true
            updateServiceNotification("消息靠定时检查接收 · 打开应用恢复实时")
            handler.postDelayed({
                if (destroyed) return@postDelayed
                paused = false
                failCount = 0
                retryCount = 0
                connect()
            }, 5 * 60 * 1000L)
            return
        }
        updateServiceNotification(if (failCount <= 2) "正在连接…" else "连接不稳定，正在重试")
        scheduleReconnect()
    }

    private fun isOnline(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val n = cm.activeNetwork ?: return false
            val cap = cm.getNetworkCapabilities(n) ?: return false
            cap.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        } catch (_: Exception) {
            true
        }
    }

    /** 网络恢复立刻重连，不用等退避计时走完 */
    private fun registerNetworkWatcher() {
        if (netCallback != null) return
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    handler.post {
                        if (destroyed) return@post
                        paused = false
                        failCount = 0
                        retryCount = 0
                        if (connected == true && socket != null) return@post
                        reconnectTask?.let { handler.removeCallbacks(it) }
                        socket?.cancel()
                        socket = null
                        connect()
                    }
                }

                override fun onLost(network: Network) {
                    handler.post {
                        if (!destroyed && connected != true) {
                            updateServiceNotification("无网络，恢复后自动连接")
                        }
                    }
                }
            }
            cm.registerDefaultNetworkCallback(cb)
            netCallback = cb
        } catch (_: Exception) {
        }
    }

    /** 来电时尝试把界面直接顶到最前（同一通电话只拉一次，避免疯狂弹） */
    private fun bringCallUi(callId: String, fromId: Long, fromName: String) {
        // App 就在前台，界面自己会弹，不用再拉一次
        if (ImBus.appInForeground) return
        val now = android.os.SystemClock.elapsedRealtime()
        if (callId == lastCallUiId && now - lastCallUiAt < 30000) return
        lastCallUiId = callId
        lastCallUiAt = now
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            !android.provider.Settings.canDrawOverlays(this)
        ) {
            return
        }
        try {
            startActivity(Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("call_action", "open")
                putExtra("from_call", true)
                putExtra("call_id", callId)
                putExtra("from_id", fromId)
                putExtra("from_name", fromName)
            })
        } catch (_: Exception) {
        }
    }

    /** 通知栏大图用的头像地址：完整地址直接用，否则按用户编号拼一个 */
    private fun avatarUrlFor(data: org.json.JSONObject): String {
        val saved = data.optString("sender_avatar")
        if (saved.startsWith("http")) return saved
        if (saved.isNotEmpty() && saved.startsWith("/")) {
            return baseHttp() + saved
        }
        val sid = data.optLong("sender_id")
        if (sid <= 0) return ""
        return baseHttp() + "/api/v1/avatar/" + sid
    }

    private fun baseHttp(): String {
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        return (p.getString(K_BASE_URL, "") ?: "").trimEnd('/')
    }

    private fun scheduleReconnect() {
        if (destroyed || paused) return
        if (!isOnline()) return
        reconnectTask?.let { handler.removeCallbacks(it) }
        retryCount = (retryCount + 1).coerceAtMost(8)
        val delays = longArrayOf(1000, 2000, 3000, 5000, 8000, 13000, 20000, 30000)
        val delay = delays[retryCount - 1]
        val task = Runnable { connect() }
        reconnectTask = task
        handler.postDelayed(task, delay)
    }

    // ---------------- 兜底轮询 ----------------

    /** 长连接正常时不轮询，断开了才每 15 秒拉一次，尽量少走流量 */
    private fun startPolling() {
        if (pollRunnable != null) return
        val r = object : Runnable {
            override fun run() {
                try {
                    pollOnce()
                } catch (_: Exception) {
                }
                handler.postDelayed(this, 15000)
            }
        }
        pollRunnable = r
        handler.postDelayed(r, 8000)
    }

    private fun pollOnce() {
        if (connected == true) return
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        val base = p.getString(K_BASE_URL, null) ?: return
        val token = p.getString(K_TOKEN, null) ?: return
        if (base.isBlank() || token.isBlank()) return

        val req = Request.Builder()
            .url(base.trimEnd('/') + "/api/v1/chats")
            .header("Authorization", "Bearer $token")
            .build()

        pollClient.newCall(req).enqueue(object : okhttp3.Callback {
            override fun onFailure(call: okhttp3.Call, e: java.io.IOException) {}

            override fun onResponse(call: okhttp3.Call, response: Response) {
                response.use { r ->
                    if (!r.isSuccessful) return
                    val body = r.body?.string() ?: return
                    handlePolledChats(body)
                    if (connected != true) {
                        updateServiceNotification("连接不稳，消息靠轮询接收中")
                    }
                }
            }
        })
    }

    private fun handlePolledChats(body: String) {
        val root = try {
            JSONObject(body)
        } catch (_: Exception) {
            return
        }
        val arr = root.optJSONArray("data") ?: return
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        val first = !prefs.getBoolean("poll_inited", false)
        val editor = prefs.edit()

        for (i in 0 until arr.length()) {
            val chat = arr.optJSONObject(i) ?: continue
            val chatId = chat.optLong("id")
            val lastObj = chat.optJSONObject("last_message") ?: continue
            val msgId = lastObj.optLong("id")
            val sender = lastObj.optLong("sender_id")
            val key = "seen_$chatId"
            val seen = prefs.getLong(key, 0)

            if (first) {
                editor.putLong(key, msgId)
                continue
            }
            if (msgId <= seen) continue
            editor.putLong(key, msgId)

            if (sender == myUserId) continue
            if (ImBus.appInForeground) continue

            val nick = chat.optJSONObject("peer")?.optString("nickname").orEmpty()
                .ifBlank { chat.optString("title").ifBlank { "新消息" } }
            val text = notificationText(lastObj)

            try {
                val n = ImNotifications.bumpUnread(this, chatId)
                ImNotifications.showMessage(this, chatId, nick, text, n)
            } catch (_: Exception) {
            }
        }

        editor.putBoolean("poll_inited", true)
        editor.apply()
    }

    /** 通知栏里显示的文案：附件消息给个占位，文字消息用正文 */
    private fun notificationText(data: JSONObject): String {
        val t = data.optString("type")
        val placeholder = when (t) {
            "image" -> "[图片]"
            "video" -> "[视频]"
            "audio" -> "[语音]"
            "file" -> "[文件]"
            else -> ""
        }
        if (placeholder.isNotEmpty()) return placeholder
        return data.optString("text").ifBlank { "发来一条消息" }
    }

    // ---------------- 消息处理 ----------------

    private fun handleServerMessage(text: String) {
        val obj = try {
            JSONObject(text)
        } catch (e: Exception) {
            return
        }
        val type = obj.optString("type")
        if (type.isEmpty() || type == "pong") return

        // 原样交给 Flutter 层
        ImBus.emit(mapOf("type" to type, "raw" to text))

        // 来电：无论前后台都弹通知，锁屏时直接亮屏
        if (type == "call_incoming") {
            val data = obj.optJSONObject("data") ?: return
            val callId = data.optString("call_id")
            val fromId = data.optLong("from")
            val nick = data.optString("from_name").ifBlank { "有人" }
            if (callId.isNotEmpty() && fromId != myUserId) {
                // 只有真的是新来电才拉起界面：已经接听过的这通会被服务端补推，
                // 以前照样 bringCallUi，把正在通话的界面顶成来电页，看着就是"卡住"
                if (ImCallNotifications.showIncoming(this, callId, nick, fromId)) {
                    // 有"显示在其他应用上层"权限的机型，直接把来电界面拉到最前面，
                    // 锁屏、桌面、别的 App 里都能弹出来，不用等系统那条横幅
                    bringCallUi(callId, fromId, nick)
                }
            }
        }

        // 通话结束/被取消：把来电通知收掉
        if (type == "call_ended" || type == "call_canceled" ||
            type == "call_rejected" || type == "call_failed"
        ) {
            ImCallNotifications.cancelCall(this)
        }

        if (type == "message.new" && !ImBus.appInForeground) {
            val data = obj.optJSONObject("data") ?: return
            if (data.optLong("sender_id") == myUserId) return
            val chatId = data.optLong("chat_id")
            val nick = data.optString("sender_nickname").ifBlank { "新消息" }
            val body = notificationText(data)
            if (body.isNotBlank()) {
                val n = ImNotifications.bumpUnread(this, chatId)
                ImNotifications.showMessage(
                    this, chatId, nick, body, n, avatarUrlFor(data)
                )
            }
        }
    }

    // ---------------- 通知 ----------------

    private fun startForegroundCompat(text: String) {
        val notification = ImNotifications.buildServiceNotification(this, text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                ImNotifications.SERVICE_NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(ImNotifications.SERVICE_NOTIFICATION_ID, notification)
        }
    }

    private fun updateServiceNotification(text: String) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(
                ImNotifications.SERVICE_NOTIFICATION_ID,
                ImNotifications.buildServiceNotification(this, text)
            )
        } catch (_: Exception) {
            // 通知权限被拒时忽略
        }
    }
}