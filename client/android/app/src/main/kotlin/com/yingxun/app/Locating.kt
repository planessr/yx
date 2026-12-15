package com.yingxun.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat

/**
 * 单次定位：只为了发一条「我在哪」，不跟踪、不后台常驻。
 * 先看系统里缓存的最近位置，够新就直接用；不够新才现场定一次，最多等 8 秒，
 * 超时就用缓存的（可能旧一点，但总比没有强）。
 */
object Locating {

    fun hasPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    private fun lastKnown(lm: LocationManager): Location? = try {
        val gps = lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)
        val net = lm.getLastKnownLocation(LocationManager.NETWORK_PROVIDER)
        when {
            gps == null -> net
            net == null -> gps
            gps.time >= net.time -> gps
            else -> net
        }
    } catch (e: Exception) {
        null
    }

    fun current(ctx: Context, timeoutMs: Long = 8000L, cb: (Location?, String?) -> Unit) {
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (lm == null) {
            cb(null, "这台手机没有定位服务")
            return
        }
        val on = try {
            lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        } catch (e: Exception) {
            false
        }
        if (!on) {
            cb(null, "定位开关没打开，先去系统设置里打开定位")
            return
        }
        val known = lastKnown(lm)
        if (known != null && System.currentTimeMillis() - known.time < 120_000) {
            cb(known, null)
            return
        }

        val main = Handler(Looper.getMainLooper())
        var done = false
        val finish: (Location?, String?) -> Unit = { loc, err ->
            if (!done) {
                done = true
                cb(loc, err)
            }
        }

        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                if (done) return
                try {
                    lm.removeUpdates(this)
                } catch (_: Exception) {
                }
                main.removeCallbacksAndMessages(null)
                finish(location, null)
            }

            // 这几个回调在新系统里已经不用了，留着只是兼容老机器
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("老接口占位")
            override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
        }

        try {
            if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                lm.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER, 0L, 0f, listener, Looper.getMainLooper()
                )
            }
            if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                lm.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER, 0L, 0f, listener, Looper.getMainLooper()
                )
            }
        } catch (e: SecurityException) {
            finish(null, "没有定位权限")
            return
        } catch (e: Exception) {
            finish(null, "定位开不起来")
            return
        }

        main.postDelayed({
            if (done) return@postDelayed
            try {
                lm.removeUpdates(listener)
            } catch (_: Exception) {
            }
            val fallback = lastKnown(lm)
            if (fallback != null) {
                finish(fallback, null)
            } else {
                finish(null, "暂时定不到位置，走到窗边或空地再试一次")
            }
        }, timeoutMs)
    }
}