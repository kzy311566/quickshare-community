package com.quickshare.quickshare_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log

/**
 * 房间会话保活前台服务（Flutter 版本）。
 *
 * 目标：App 退到后台后不被冻结/回收，WebSocket 心跳与 WebRTC 媒体持续。
 *  - 常驻通知（点击回 App）；
 *  - PARTIAL_WAKE_LOCK 2h + 每 100 分钟续期；WIFI_MODE_FULL_HIGH_PERF WifiLock；
 *  - START_STICKY + stopWithTask=false；
 *  - 类型 microphone|mediaPlayback；房主共享屏幕时额外带上 mediaProjection
 *    （Android 14+ 在采集期间要求前台服务声明该类型）。
 */
class SessionService : Service() {

    companion object {
        private const val TAG = "QsSession"
        private const val CHANNEL_ID = "quickshare_session"
        private const val NOTIFICATION_ID = 4201
        private const val WAKE_LOCK_TIMEOUT_MS = 2 * 60 * 60 * 1000L
        private const val RENEW_MS = 100 * 60 * 1000L

        const val ACTION_START = "com.quickshare.app.action.SESSION_START"
        const val ACTION_STOP = "com.quickshare.app.action.SESSION_STOP"
        const val EXTRA_TITLE = "title"
        const val EXTRA_SCREEN_CAPTURE = "screenCapture"

        @Volatile
        var isRunning: Boolean = false
            private set

        fun start(context: Context, title: String, screenCapture: Boolean = false) {
            val intent = Intent(context, SessionService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_SCREEN_CAPTURE, screenCapture)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, SessionService::class.java))
            } catch (e: Exception) {
                Log.w(TAG, "stop: ${e.message}")
            }
            isRunning = false
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private val handler = Handler(Looper.getMainLooper())
    private var title: String = "正在共享"
    private var screenCapture: Boolean = false
    private val renew = object : Runnable {
        override fun run() {
            try {
                wakeLock?.let { lock ->
                    if (lock.isHeld) lock.release()
                    lock.acquire(WAKE_LOCK_TIMEOUT_MS)
                }
            } catch (_: Exception) {
            }
            handler.postDelayed(this, RENEW_MS)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent != null) {
            intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }?.let { title = it }
            screenCapture = intent.getBooleanExtra(EXTRA_SCREEN_CAPTURE, false)
        }
        startForegroundCompat()
        acquireLocks()
        isRunning = true
        handler.removeCallbacks(renew)
        handler.postDelayed(renew, RENEW_MS)
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // 从最近任务划掉 App 不停服务：房间会话继续
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        isRunning = false
        handler.removeCallbacksAndMessages(null)
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
        try {
            wifiLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        wifiLock = null
        super.onDestroy()
    }

    private fun startForegroundCompat() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val attempts = mutableListOf<Int>()
            if (screenCapture) {
                attempts.add(
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
                attempts.add(
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            }
            attempts.add(
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
            attempts.add(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            for (type in attempts) {
                try {
                    startForeground(NOTIFICATION_ID, notification, type)
                    return
                } catch (e: Exception) {
                    Log.w(TAG, "startForeground type=$type failed: ${e.message}")
                }
            }
        }
        startForeground(NOTIFICATION_ID, notification)
    }

    private fun acquireLocks() {
        try {
            if (wakeLock == null) {
                val power = getSystemService(Context.POWER_SERVICE) as? PowerManager
                val lock = power?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "quickshare:session")
                lock?.setReferenceCounted(false)
                lock?.acquire(WAKE_LOCK_TIMEOUT_MS)
                wakeLock = lock
            }
            if (wifiLock == null) {
                val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                val lock = wifi?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "quickshare:session-wifi")
                lock?.setReferenceCounted(false)
                lock?.acquire()
                wifiLock = lock
            }
        } catch (e: Exception) {
            Log.w(TAG, "acquireLocks: ${e.message}")
        }
    }

    @Suppress("DEPRECATION")
    private fun buildNotification(): Notification {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pending = PendingIntent.getActivity(this, 0, intent, flags)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setContentTitle("快享 · $title")
            .setContentText("点按回到快享（保持后台运行时请勿强行停止）")
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentIntent(pending)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
        return builder.build()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) == null) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    getString(R.string.session_channel),
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = getString(R.string.session_channel_desc)
                    setShowBadge(false)
                }
            )
        }
    }
}
