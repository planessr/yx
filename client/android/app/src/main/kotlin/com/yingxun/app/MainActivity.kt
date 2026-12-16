package com.yingxun.app

import android.Manifest
import android.content.Context
import android.media.AudioManager
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import java.io.File
import android.provider.MediaStore
import android.os.Environment
import android.content.ContentValues
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL_METHOD = "com.yingxun.im/service"
        private const val CHANNEL_EVENT = "com.yingxun.im/events"
        private const val REQ_NOTIFICATION = 2001
        private const val REQ_MIC = 2002
        private const val REQ_CAMERA = 2004
        private const val REQ_LOCATION = 2003
    }

    private var eventSink: EventChannel.EventSink? = null

    /** 正在通话：决定用户按 Home / 返回桌面时要不要缩成小窗 */
    private var callActive = false
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingMicResult: MethodChannel.Result? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private var pendingLocateResult: MethodChannel.Result? = null

    private val busListener: (Map<String, Any?>) -> Unit = { event ->
        runOnUiThread {
            try {
                eventSink?.success(event)
            } catch (_: Throwable) {
                // Flutter 侧可能已销毁
            }
        }
    }

    private val flushHandler = Handler(Looper.getMainLooper())
    private var flushTick: Runnable? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleNotificationIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_EVENT)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    ImBus.subscribe(busListener)
                    // 顺序很重要：先告诉界面"有人打进来了"，再补发连接请求。
                    // 反过来会让界面先收到一份还不认识是谁发来的连接请求，只能丢掉，
                    // 然后就一直卡在"正在接通"——这就是被叫接不通的直接原因。
                    val pending = ImBus.consumePendingChatId()
                    if (pending > 0) {
                        events?.success(mapOf("type" to "open_chat", "chat_id" to pending))
                    }
                    // 冷启动时点了"接听"，等 Flutter 起来再补发
                    ImBus.consumePendingCallAction()?.let { events?.success(it) }
                    // 连接状态补发：服务可能早就连上了，事件在订阅前就发过了
                    when (ImForegroundService.connected) {
                        true -> events?.success(mapOf("type" to "_connected"))
                        false -> events?.success(mapOf("type" to "_disconnected"))
                        null -> {}
                    }
                    // 最后再把 App 不在前台期间收到的通话信令补发一遍
                    ImBus.flushPendingSignals { ev -> events?.success(ev) }
                    // 少数机型上"订阅还在但界面收不到"，补一个兜底轮询，别让信令烂在队列里
                    flushTick?.let { flushHandler.removeCallbacks(it) }
                    val tick = object : Runnable {
                        override fun run() {
                            if (ImBus.hasPending()) {
                                ImBus.flushPendingSignals { ev -> eventSink?.success(ev) }
                            }
                            flushHandler.postDelayed(this, 400)
                        }
                    }
                    flushTick = tick
                    flushHandler.postDelayed(tick, 400)
                }

                override fun onCancel(arguments: Any?) {
                    ImBus.unsubscribe(busListener)
                    flushTick?.let { flushHandler.removeCallbacks(it) }
                    flushTick = null
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startService" -> {
                        val baseUrl = call.argument<String>("baseUrl") ?: ""
                        val token = call.argument<String>("token") ?: ""
                        val userId = (call.argument<Number>("userId") ?: 0).toLong()
                        if (baseUrl.isBlank() || token.isBlank()) {
                            result.error("bad_args", "缺少服务器地址或登录令牌", null)
                        } else {
                            ImForegroundService.start(this, baseUrl, token, userId)
                            result.success(true)
                        }
                    }

                    "stopService" -> {
                        ImForegroundService.stop(this)
                        result.success(true)
                    }

                    "isRunning" -> result.success(ImForegroundService.running)

                    "isConnected" -> result.success(ImForegroundService.connected == true)

                    "hasMicPermission" -> result.success(hasMic())

                    "hasCameraPermission" -> result.success(hasCamera())

                    "requestCameraPermission" -> {
                        if (hasCamera()) {
                            result.success(true)
                        } else {
                            pendingCameraResult = result
                            ActivityCompat.requestPermissions(
                                this, arrayOf(Manifest.permission.CAMERA), REQ_CAMERA
                            )
                        }
                    }

                    "requestMicPermission" -> {
                        if (hasMic()) {
                            result.success(true)
                        } else {
                            pendingMicResult = result
                            ActivityCompat.requestPermissions(
                                this, arrayOf(Manifest.permission.RECORD_AUDIO), REQ_MIC
                            )
                        }
                    }

                    // 发「我在哪」用的单次定位：不跟踪、不常驻
                    "locate" -> {
                        if (!Locating.hasPermission(this)) {
                            pendingLocateResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(
                                    Manifest.permission.ACCESS_FINE_LOCATION,
                                    Manifest.permission.ACCESS_COARSE_LOCATION
                                ),
                                REQ_LOCATION
                            )
                        } else {
                            Locating.current(this) { loc, err ->
                                if (loc == null) {
                                    result.error("locate_failed", err ?: "定位失败", null)
                                } else {
                                    result.success(
                                        mapOf(
                                            "lat" to loc.latitude,
                                            "lng" to loc.longitude,
                                            "acc" to loc.accuracy.toDouble()
                                        )
                                    )
                                }
                            }
                        }
                    }

                    // 打开地图看位置：有地图 App 就深链，没有就退回浏览器
                    "openMap" -> {
                        val lat = call.argument<Double>("lat") ?: 0.0
                        val lng = call.argument<Double>("lng") ?: 0.0
                        val label = call.argument<String>("label") ?: "位置"
                        result.success(openMapAt(lat, lng, label))
                    }

                    // 小游戏音效：音色是本地现合成的，单纯按名字播一下就完事
                    "sfxWarm" -> {
                        Sfx.warm(this)
                        result.success(true)
                    }

                    "sfxPlay" -> {
                        Sfx.play(this, call.argument<String>("name").orEmpty())
                        result.success(true)
                    }

                    "sfxMute" -> {
                        Sfx.setMuted(call.argument<Boolean>("muted") ?: false)
                        result.success(true)
                    }

                    "setCallActive" -> {
                        callActive = call.argument<Boolean>("active") ?: false
                        // ringing=true 表示界面还停在"来电响铃"，这期间绝不能停铃，
                        // 否则电话刚响就被掐掉（上一版把两者混在一起，铃声直接不响了）。
                        val ringing = call.argument<Boolean>("ringing") ?: false
                        val cid = call.argument<String>("callId").orEmpty()
                        if (!ringing) {
                            // 接通/挂断都要闭嘴：铃声是原生 MediaPlayer（小米系）
                            // 加系统通知渠道两路起的，全指望 Dart 那一次 stopCallRing 会漏。
                            if (callActive) {
                                // 记死这通：写盘，进程被小米冻死重启也还记得，补推不会再响
                                ImCallNotifications.markAnswered(this, cid)
                            }
                            ImCallNotifications.cancelCall(this, cid.ifBlank { null })
                            SoundPlayer.stopRing()
                        }
                        result.success(true)
                    }

                    "dismissCallBanner" -> {
                        ImCallNotifications.dismissBanner(this)
                        result.success(true)
                    }

                    "stopCallRing" -> {
                        val cid = call.argument<String>("callId").orEmpty()
                        ImCallNotifications.cancelCall(this, cid.ifBlank { null })
                        // 关键：铃声是原生 MediaPlayer 起的，只撤通知不会闭嘴。
                        // Dart 侧每 700ms 补的这一枪以前只撤通知，所以一旦铃声
                        // 被（补推来电）重新拉起，就再没人能停 —— 接通后一直响。
                        SoundPlayer.stopRing()
                        result.success(true)
                    }

                    "diagAudio" -> result.success(diagAudio())

                    "hasNotificationPermission" -> result.success(hasNotificationPermission())

                    "requestNotificationPermission" -> requestNotificationPermission(result)

                    "isIgnoringBatteryOptimizations" -> result.success(isIgnoringBatteryOptimizations())

                    "requestIgnoreBatteryOptimizations" -> {
                        openBatteryOptimizationRequest()
                        result.success(true)
                    }

                    "openAutoStartSettings" -> result.success(openAutoStartSettings())

                    "cancelNotification" -> {
                        val chatId = (call.argument<Number>("chatId") ?: 0).toLong()
                        if (chatId > 0) ImNotifications.cancelMessage(this, chatId)
                        result.success(true)
                    }

                    "clearLockScreenFlag" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            setShowWhenLocked(false)
                            setTurnScreenOn(false)
                        }
                        result.success(true)
                    }

                    "canDrawOverlays" -> {
                        val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            Settings.canDrawOverlays(this)
                        } else true
                        result.success(ok)
                    }

                    "openOverlaySetting" -> {
                        var ok = false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            try {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                        Uri.parse("package:$packageName")
                                    )
                                )
                                ok = true
                            } catch (_: Exception) {
                                ok = false
                            }
                        } else {
                            ok = true
                        }
                        result.success(ok)
                    }

                    "canUseFullScreenIntent" -> {
                        val ok = if (Build.VERSION.SDK_INT >= 34) {
                            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager)
                                .canUseFullScreenIntent()
                        } else true
                        result.success(ok)
                    }

                    "openFullScreenIntentSetting" -> {
                        var ok = false
                        if (Build.VERSION.SDK_INT >= 34) {
                            try {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                                        Uri.parse("package:$packageName")
                                    )
                                )
                                ok = true
                            } catch (_: Exception) {
                                ok = false
                            }
                        } else {
                            ok = true
                        }
                        result.success(ok)
                    }

                    "setCallRing" -> {
                        ImCallNotifications.setRingtone(this, call.argument<String>("id") ?: "wave")
                        result.success(true)
                    }

                    "callRing" -> result.success(ImCallNotifications.ringtone(this))

                    "previewCallRing" -> {
                        ImCallNotifications.preview(this, call.argument<String>("id") ?: "wave")
                        result.success(true)
                    }

                    "stopPreviewCallRing" -> {
                        ImCallNotifications.stopPreview()
                        result.success(true)
                    }

                    "setMessageSound" -> {
                        ImNotifications.setMessageSound(this, call.argument<String>("id") ?: "bell")
                        result.success(true)
                    }

                    "messageSound" -> result.success(ImNotifications.messageSound(this))

                    "cancelAllNotifications" -> {
                        ImNotifications.cancelAllMessages(this)
                        result.success(true)
                    }

                    "setMessageVibrate" -> {
                        ImNotifications.setMessageVibrate(
                            this, call.argument<Boolean>("enabled") ?: true
                        )
                        result.success(true)
                    }

                    "getMessageVibrate" -> result.success(ImNotifications.messageVibrate(this))

                    "setMessageNotify" -> {
                        val on = call.argument<Boolean>("enabled") ?: true
                        ImNotifications.setNotifyEnabled(this, on)
                        result.success(true)
                    }

                    "getMessageNotify" -> result.success(ImNotifications.notifyEnabled(this))

                    // 用户把通知权限关掉之后，只能引导去系统设置里打开
                    "openNotificationSettings" -> {
                        try {
                            val i = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            startActivity(i)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    "sendCommand" -> {
                        val payload = call.argument<String>("payload")
                        if (payload != null) ImForegroundService.sendRaw(payload)
                        result.success(true)
                    }

                    "canInstallPackages" -> result.success(canInstallPackages())

                    "openInstallSetting" -> {
                        openInstallSetting()
                        result.success(true)
                    }

                    "installApk" -> {
                        val path = call.argument<String>("path")
                        result.success(installApk(path))
                    }

                    "openFile" -> {
                        val path = call.argument<String>("path")
                        val mime = call.argument<String>("mime") ?: "*/*"
                        result.success(openLocalFile(path, mime))
                    }

                    "saveFileToDownloads" -> {
                        val path = call.argument<String>("path")
                        val name = call.argument<String>("name") ?: "file"
                        result.success(saveFileToDownloads(path, name))
                    }

                    // 节日挂件：按后台开关切换桌面图标（activity-alias 动态启用/禁用）
                    "setFestivalIcon" -> {
                        val mode = call.argument<String>("mode").orEmpty()
                        result.success(applyFestivalIcon(mode))
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleNotificationIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        ImBus.appInForeground = true
    }

    override fun onPause() {
        ImBus.appInForeground = false
        super.onPause()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_MIC) {
            pendingMicResult?.success(
                grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            )
            pendingMicResult = null
        }
        if (requestCode == REQ_CAMERA) {
            pendingCameraResult?.success(
                grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
            )
            pendingCameraResult = null
        }
        if (requestCode == REQ_LOCATION) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            val r = pendingLocateResult
            pendingLocateResult = null
            if (!granted) {
                r?.error("locate_denied", "你拒绝了定位权限，没法发位置", null)
            } else {
                Locating.current(this) { loc, err ->
                    if (loc == null) {
                        r?.error("locate_failed", err ?: "定位失败", null)
                    } else {
                        r?.success(
                            mapOf(
                                "lat" to loc.latitude,
                                "lng" to loc.longitude,
                                "acc" to loc.accuracy.toDouble()
                            )
                        )
                    }
                }
            }
        }
        if (requestCode == REQ_NOTIFICATION) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    // ---------------- 通知点击 ----------------

    /** 用系统地图打开一个坐标；没有装地图 App 就走网页版高德 */
    private fun openMapAt(lat: Double, lng: Double, label: String): Boolean {
        val flagged = Intent.FLAG_ACTIVITY_NEW_TASK
        val geo = Uri.parse("geo:$lat,$lng?q=$lat,$lng(" + Uri.encode(label) + ")")
        try {
            startActivity(Intent(Intent.ACTION_VIEW, geo).addFlags(flagged))
            return true
        } catch (_: Exception) {
        }
        val web = Uri.parse(
            "https://uri.amap.com/marker?position=$lng,$lat&name=" + Uri.encode(label)
        )
        return try {
            startActivity(Intent(Intent.ACTION_VIEW, web).addFlags(flagged))
            true
        } catch (_: Exception) {
            false
        }
    }

    /** 来电时要盖在锁屏上并点亮屏幕，否则全屏界面会被锁屏挡住 */
    private fun showOverLockScreen() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
    }

    private fun handleNotificationIntent(intent: Intent?) {
        val chatId = intent?.getLongExtra("chat_id", 0L) ?: 0L
        if (chatId > 0) {
            ImBus.emitOpenChat(chatId)
            intent?.removeExtra("chat_id")
            ImNotifications.cancelMessage(this, chatId)
        }

        // 从通话通知点进来的：把接听动作交给 Dart 层处理
        val fromCall = intent?.getBooleanExtra("from_call", false) ?: false
        if (fromCall) showOverLockScreen()
        val callAction = intent?.getStringExtra("call_action")
        if (!callAction.isNullOrEmpty()) {
            val callId = intent.getStringExtra("call_id") ?: ""
            intent.removeExtra("call_action")
            intent.removeExtra("call_id")
            if (callAction == "open") {
                // 把来电界面顶到锁屏上。冷启动时 Flutter 可能还没收到服务器推的来电事件，
                // 所以把来电人一起带过去，先在本地把界面立起来
                val fromName = intent.getStringExtra("from_name") ?: ""
                val fromId = intent.getLongExtra("from_id", 0L)
                ImBus.emitCallAction("open", callId, fromId, fromName)
                return
            }
            ImBus.emitCallAction(callAction, callId)
            ImCallNotifications.cancelCall(this)
            // 接听/拒绝要求界面可见，这里确保回到前台
            startActivity(Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_BROUGHT_TO_FRONT
            })
        }
    }

    // ---------------- 应用内更新 ----------------

    /** Android 8 起装 APK 需要用户单独授权「安装未知应用」 */
    private fun canInstallPackages(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return packageManager.canRequestPackageInstalls()
    }

    private fun openInstallSetting() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
            )
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES))
            } catch (_: Exception) {
            }
        }
    }

    /** 用 FileProvider 把下载好的 APK 交给系统安装器 */
    private fun installApk(path: String?): Boolean {
        if (path == null) return false
        // 覆盖安装不算"装新应用"，权限可能被系统收回，这里再确认一次，
        // 没有就先跳授权页，而不是直接调安装器然后什么都不发生
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !canInstallPackages()) {
            openInstallSetting()
            return false
        }
        return try {
            val f = File(path)
            if (!f.exists() || f.length() <= 0) return false
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", f)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    // ---------------- 权限 ----------------

    private fun hasMic(): Boolean = ContextCompat.checkSelfPermission(
        this, Manifest.permission.RECORD_AUDIO
    ) == PackageManager.PERMISSION_GRANTED

    private fun hasCamera(): Boolean = ContextCompat.checkSelfPermission(
        this, Manifest.permission.CAMERA
    ) == PackageManager.PERMISSION_GRANTED

    // 通话小窗改由 Flutter 侧自绘浮层，系统画中画已彻底移除

    /** 声音自检：把系统真实状态读出来，别让用户自己瞎猜 */
    private fun diagAudio(): String {
        val out = org.json.JSONObject()
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            out.put("volume", am.getStreamVolume(AudioManager.STREAM_NOTIFICATION))
            out.put("max", am.getStreamMaxVolume(AudioManager.STREAM_NOTIFICATION))
            out.put("music", am.getStreamVolume(AudioManager.STREAM_MUSIC))
            out.put("ringer", am.ringerMode)
            out.put("ringing", SoundPlayer.isRinging())
        } catch (e: Exception) {
            out.put("volume", -1)
            out.put("max", -1)
            out.put("music", -1)
            out.put("ringer", -1)
        }
        var dnd = false
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                dnd = nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL
            }
            val arr = org.json.JSONArray()
            val ids = arrayListOf(ImNotifications.channelFor(this), ImCallNotifications.channelFor(this))
            for (id in ids) {
                val o = org.json.JSONObject()
                o.put("id", id)
                val ch = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    nm.getNotificationChannel(id)
                } else null
                o.put("exists", ch != null)
                if (ch != null) {
                    o.put("importance", ch.importance)
                    o.put("hasSound", ch.sound != null)
                    o.put("vibrate", ch.shouldVibrate())
                }
                arr.put(o)
            }
            out.put("channels", arr)
        } catch (e: Exception) {
            out.put("channels", org.json.JSONArray())
        }
        out.put("dnd", dnd)
        return out.toString()
    }


    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            this, Manifest.permission.POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        if (hasNotificationPermission()) {
            result.success(true)
            return
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQ_NOTIFICATION
        )
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        val pm = getSystemService(POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(packageName)
    }

    private fun openBatteryOptimizationRequest() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
            intent.data = Uri.parse("package:$packageName")
            startActivity(intent)
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
            } catch (_: Exception) {
            }
        }
    }

    /** 逐个尝试各家厂商的自启动管理页，找不到就退回应用详情页 */
    private fun openAutoStartSettings(): Boolean {
        val candidates = listOf(
            "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
            "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            "com.huawei.systemmanager" to "com.huawei.systemmanager.optimize.process.ProtectActivity",
            "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
            "com.oppo.safe" to "com.oppo.safe.permission.startup.StartupAppListActivity",
            "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
            "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager",
            "com.oneplus.security" to "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity",
            "com.samsung.android.lool" to "com.samsung.android.sm.ui.battery.BatteryActivity",
            "com.meizu.safe" to "com.meizu.safe.security.SHOW_APPSEC"
        )
        for ((pkg, cls) in candidates) {
            try {
                val intent = Intent()
                intent.component = ComponentName(pkg, cls)
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Exception) {
                // 该机型没有这个页面，试下一个
            }
        }
        return try {
            val intent = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            )
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    /// 把应用私有目录里的文件复制到系统下载目录
    /// 交给系统里的对应应用打开：安装包走安装器，文档走阅读器
    private fun openLocalFile(path: String?, mime: String): Boolean {
        if (path == null) return false
        return try {
            val f = File(path)
            if (!f.exists()) return false
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", f)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    /// 返回保存后的位置，给界面提示用；失败返回空串
    private fun saveFileToDownloads(path: String?, name: String): String {
        if (path == null) return ""
        return try {
            val src = File(path)
            if (!src.exists()) return ""
            val safeName = name.replace("/", "_").ifBlank { "file" }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                    put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI, values
                ) ?: return ""
                val out = contentResolver.openOutputStream(uri) ?: return ""
                out.use { o -> src.inputStream().use { it.copyTo(o) } }
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
            } else {
                val dir = Environment.getExternalStoragePublicDirectory(
                    Environment.DIRECTORY_DOWNLOADS
                )
                if (!dir.exists()) dir.mkdirs()
                val dest = File(dir, safeName)
                src.inputStream().use { input ->
                    dest.outputStream().use { o -> input.copyTo(o) }
                }
                return dest.absolutePath
            }
            "下载/$safeName"
        } catch (e: Exception) {
            ""
        }
    }

    /** 切换桌面图标：只启用目标 alias，其余全部禁用；未知或空 mode 恢复默认图标。
     *  返回是否真的发生了变更（没变就不碰，避免桌面无谓刷新）。 */
    private fun applyFestivalIcon(mode: String): Boolean {
        val known = listOf(
            "xmas", "national", "spring", "newyear", "midautumn",
            "dragonboat", "halloween", "valentine", "children", "yuanxiao"
        )
        val key = mode.trim().lowercase()
        val suffix = if (known.contains(key)) "LauncherF_$key" else "LauncherDefault"
        val pm = packageManager
        val want = ComponentName(this, "$packageName.$suffix")
        val all = mutableListOf(ComponentName(this, "$packageName.LauncherDefault"))
        for (k in known) all.add(ComponentName(this, "$packageName.LauncherF_$k"))
        var changed = false
        // 覆盖安装新版后，桌面启动器仍缓存着旧图标（alias 状态没变我们也不会去碰它）。
        // 这里按安装版本号判断：版本变了就把当前 alias 强制禁用再启用一次，逼桌面重新读取新图标资源。
        var forceRefresh = false
        try {
            val ver = pm.getPackageInfo(packageName, 0).lastUpdateTime.toString()
            val sp = getSharedPreferences("festival_icon", MODE_PRIVATE)
            if (sp.getString("ver", "") != ver) {
                sp.edit().putString("ver", ver).apply()
                forceRefresh = true
            }
        } catch (_: Throwable) {
            // 拿不到版本信息就按普通逻辑走
        }
        if (forceRefresh &&
            pm.getComponentEnabledSetting(want) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
        ) {
            pm.setComponentEnabledSetting(want, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
        }
        // 先启用目标，再禁用其它，尽量缩短桌面上没有图标的空窗
        if (pm.getComponentEnabledSetting(want) != PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
            pm.setComponentEnabledSetting(want, PackageManager.COMPONENT_ENABLED_STATE_ENABLED, PackageManager.DONT_KILL_APP)
            changed = true
        }
        for (c in all) {
            if (c == want) continue
            if (pm.getComponentEnabledSetting(c) != PackageManager.COMPONENT_ENABLED_STATE_DISABLED) {
                pm.setComponentEnabledSetting(c, PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
                changed = true
            }
        }
        return changed
    }

}
