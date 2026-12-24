package com.emp0ry.mirushin

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.session.MediaSession
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * A Chromecast reads the video through this phone, so the app has to go on
 * behind a locked screen for as long as the TV plays.
 */
class TvPlaybackService : Service() {

    companion object {
        private const val CHANNEL = "tv_playback"
        private const val ID = 7301

        private var running: TvPlaybackService? = null
        private var wanted = false
        private var starting = false
        private var title = ""
        private var text = ""
        private var channelName = ""

        /** The controls of the player, once there are any. */
        var controls: MediaSession.Token? = null
            set(value) {
                if (field == value) return
                field = value
                running?.show()
            }

        fun bind(context: Context, messenger: BinaryMessenger) {
            MethodChannel(messenger, "mirushin/tv").setMethodCallHandler { call, result ->
                when (call.method) {
                    "hold" -> {
                        title = call.argument<String>("title").orEmpty()
                        text = call.argument<String>("text").orEmpty()
                        channelName = call.argument<String>("channel").orEmpty()
                        start(context)
                        result.success(null)
                    }
                    "release" -> {
                        stop(context)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        private fun start(context: Context) {
            wanted = true
            running?.let { return it.show() }
            if (starting) return
            val intent = Intent(context, TvPlaybackService::class.java)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                starting = true
            } catch (error: IllegalStateException) {
                // Android refuses while the app is not visible. The TV still
                // plays, only not for long behind a locked screen.
                Log.w("MiruShin", "TV service refused", error)
            }
        }

        fun stop(context: Context) {
            wanted = false
            // Android ends the app when a service stops before it was shown.
            // One that still starts goes away by itself.
            if (starting) return
            running = null
            context.stopService(Intent(context, TvPlaybackService::class.java))
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    @SuppressLint("WakelockTimeout")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        starting = false
        val notification = notification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(ID, notification)
        }
        if (!wanted) {
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        if (wake == null) {
            wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MiruShin:tv")
                .apply { setReferenceCounted(false); acquire() }
            @Suppress("DEPRECATION")
            wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "MiruShin:tv")
                .apply { setReferenceCounted(false); acquire() }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (running === this) running = null
        wake?.release()
        wifi?.release()
        wake = null
        wifi = null
        super.onDestroy()
    }

    private fun show() {
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
            .notify(ID, notification())
    }

    private fun notification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .createNotificationChannel(
                    NotificationChannel(
                        CHANNEL,
                        channelName.ifEmpty { "MiruShin" },
                        NotificationManager.IMPORTANCE_LOW,
                    )
                )
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java)
                .setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        controls?.let { builder.setStyle(Notification.MediaStyle().setMediaSession(it)) }
        return builder
            .setSmallIcon(R.drawable.ic_tv_playback)
            .setContentTitle(title.ifEmpty { "MiruShin" })
            .setContentText(text)
            .setContentIntent(open)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setShowWhen(false)
            .build()
    }
}
