package stream.movies.unloaded

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/**
 * Foreground media service backing background playback.
 *
 * A notification with play/pause, seek back/forward, previous, next and
 * close is posted for the player, and a MediaSession exposes the same
 * controls to the lock screen / Bluetooth / headset buttons. Every control
 * is forwarded to Dart over [channel] (`onMediaAction`), which owns the
 * actual player and pushes state back through [show]/[update].
 */
class PlaybackService : Service() {
    companion object {
        const val CHANNEL_ID = "playback_controls"
        const val NOTIF_ID = 7412
        private const val ACTION_START = "stream.movies.unloaded.media.START"
        private const val ACTION_PLAY = "stream.movies.unloaded.media.PLAY"
        private const val ACTION_PAUSE = "stream.movies.unloaded.media.PAUSE"
        private const val ACTION_NEXT = "stream.movies.unloaded.media.NEXT"
        private const val ACTION_PREV = "stream.movies.unloaded.media.PREV"
        private const val ACTION_SEEK_BACK = "stream.movies.unloaded.media.SEEK_BACK"
        private const val ACTION_SEEK_FWD = "stream.movies.unloaded.media.SEEK_FWD"
        private const val ACTION_STOP = "stream.movies.unloaded.media.STOP"

        /** Set once by MainActivity; carries events to the Dart side. */
        var channel: MethodChannel? = null

        private var instance: PlaybackService? = null
        private var pending: Map<String, Any?>? = null

        fun show(context: Context, state: Map<String, Any?>) {
            pending = state
            val intent = Intent(context, PlaybackService::class.java)
                .setAction(ACTION_START)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Exception) {
            }
        }

        fun update(state: Map<String, Any?>) {
            pending = state
            instance?.applyState(state)
        }

        fun hide(context: Context?) {
            pending = null
            instance?.stopAndQuit()
            context?.stopService(
                Intent(context, PlaybackService::class.java)
            )
        }
    }

    private var session: MediaSession? = null
    private var title = ""
    private var subtitle = ""
    private var playing = false
    private var canNext = false
    private var canPrev = false
    private var canSeek = true
    private var position = 0L
    private var duration = 0L
    private var foreground = false
    private var artUrl = ""
    private var art: Bitmap? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        createChannel()
        session = MediaSession(this, "MoviesUnloaded").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = send("play")
                override fun onPause() = send("pause")
                override fun onSkipToNext() = send("next")
                override fun onSkipToPrevious() = send("previous")
                override fun onFastForward() = send("seekFwd")
                override fun onRewind() = send("seekBack")
                override fun onStop() = send("stop")
                override fun onSeekTo(pos: Long) = send("seek:$pos")
            })
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                pending?.let { applyState(it) }
                goForeground()
            }
            ACTION_PLAY -> send("play")
            ACTION_PAUSE -> send("pause")
            ACTION_NEXT -> send("next")
            ACTION_PREV -> send("previous")
            ACTION_SEEK_BACK -> send("seekBack")
            ACTION_SEEK_FWD -> send("seekFwd")
            ACTION_STOP -> {
                send("stop")
                stopAndQuit()
            }
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        send("stop")
        stopAndQuit()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        try {
            session?.isActive = false
            session?.release()
        } catch (_: Exception) {
        }
        session = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Playback",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Playback controls for the video player"
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        nm?.createNotificationChannel(channel)
    }

    private fun send(action: String) {
        Handler(Looper.getMainLooper()).post {
            channel?.invokeMethod("onMediaAction", action)
        }
    }

    private fun applyState(state: Map<String, Any?>) {
        title = state["title"] as? String ?: ""
        subtitle = state["subtitle"] as? String ?: ""
        playing = state["playing"] as? Boolean ?: false
        canNext = state["canNext"] as? Boolean ?: false
        canPrev = state["canPrev"] as? Boolean ?: false
        canSeek = state["canSeek"] as? Boolean ?: true
        position = (state["position"] as? Number)?.toLong() ?: 0L
        duration = (state["duration"] as? Number)?.toLong() ?: 0L
        val url = state["art"] as? String ?: ""
        if (url != artUrl) {
            artUrl = url
            art = null
            loadArt(url)
        }
        updateSession()
        if (foreground) {
            val nm = getSystemService(NotificationManager::class.java)
            nm?.notify(NOTIF_ID, buildNotification())
        } else {
            goForeground()
        }
    }

    private fun updateSession() {
        val s = session ?: return
        val builder = PlaybackState.Builder()
            .setActions(
                PlaybackState.ACTION_PLAY or
                    PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_STOP or
                    PlaybackState.ACTION_SEEK_TO or
                    (if (canNext) PlaybackState.ACTION_SKIP_TO_NEXT else 0L) or
                    (if (canPrev) PlaybackState.ACTION_SKIP_TO_PREVIOUS else 0L) or
                    (if (canSeek) {
                        PlaybackState.ACTION_FAST_FORWARD or
                            PlaybackState.ACTION_REWIND
                    } else 0L)
            )
            .setState(
                if (playing) PlaybackState.STATE_PLAYING
                else PlaybackState.STATE_PAUSED,
                position,
                if (playing) 1f else 0f
            )
        s.setPlaybackState(builder.build())
        val md = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, subtitle)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, duration)
        art?.let {
            md.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it)
            md.putBitmap(MediaMetadata.METADATA_KEY_ART, it)
        }
        s.setMetadata(md.build())
    }

    /** Downloads the poster once and refreshes card + lock screen art. */
    private fun loadArt(url: String) {
        if (url.isEmpty()) return
        Thread {
            var bitmap: Bitmap? = null
            try {
                val conn = java.net.URL(url).openConnection()
                    as java.net.HttpURLConnection
                conn.connectTimeout = 8000
                conn.readTimeout = 8000
                conn.instanceFollowRedirects = true
                conn.setRequestProperty("User-Agent", "MoviesUnloaded/2.0")
                conn.inputStream.use { input ->
                    bitmap = BitmapFactory.decodeStream(input)
                }
            } catch (_: Throwable) {
            }
            Handler(Looper.getMainLooper()).post {
                if (artUrl != url) return@post
                art = bitmap
                updateSession()
                if (foreground) {
                    getSystemService(NotificationManager::class.java)
                        ?.notify(NOTIF_ID, buildNotification())
                }
            }
        }.start()
    }

    private fun serviceIntent(action: String): PendingIntent {
        val i = Intent(this, PlaybackService::class.java).setAction(action)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        return PendingIntent.getService(this, action.hashCode(), i, flags)
    }

    private fun action(
        action: String,
        icon: Int,
        label: String
    ): Notification.Action {
        return Notification.Action.Builder(
            icon,
            label,
            serviceIntent(action)
        ).build()
    }

    private fun contentIntent(): PendingIntent? {
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val i = packageManager.getLaunchIntentForPackage(packageName)
            ?: return null
        i.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(this, 1, i, flags)
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setSmallIcon(R.drawable.ic_stat_notification)
            .setContentTitle(title.ifEmpty { "Now playing" })
            .setContentText(subtitle)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            // Swiping the notification away also stops playback, so the
            // foreground service can never outlive its notification.
            .setDeleteIntent(serviceIntent(ACTION_STOP))

        art?.let { builder.setLargeIcon(it) }

        contentIntent()?.let {
            builder.setContentIntent(it)
            session?.setSessionActivity(it)
        }

        val actions = mutableListOf<Notification.Action>()
        // Compact (3-wide) row: ±10s around play/pause on video, channel
        // prev/next around play/pause on live.
        val compact = mutableListOf<Int>()
        if (canPrev) {
            if (!canSeek) compact += actions.size
            actions += action(
                ACTION_PREV,
                R.drawable.ic_mn_previous,
                "Previous"
            )
        }
        if (canSeek) {
            compact += actions.size
            actions += action(
                ACTION_SEEK_BACK,
                R.drawable.ic_mn_replay_10,
                "Back 10s"
            )
        }
        compact += actions.size
        actions += if (playing) {
            action(ACTION_PAUSE, R.drawable.ic_mn_pause, "Pause")
        } else {
            action(ACTION_PLAY, R.drawable.ic_mn_play, "Play")
        }
        if (canSeek) {
            compact += actions.size
            actions += action(
                ACTION_SEEK_FWD,
                R.drawable.ic_mn_forward_10,
                "Forward 10s"
            )
        }
        if (canNext) {
            if (!canSeek) compact += actions.size
            actions += action(ACTION_NEXT, R.drawable.ic_mn_next, "Next")
        }
        actions += action(
            ACTION_STOP,
            R.drawable.ic_mn_close,
            "Close"
        )
        for (a in actions) builder.addAction(a)

        // MediaStyle: the big now-playing card with poster, seek bar and
        // system controls. Actions still ride along for renderers that show
        // them, and the delete intent (swipe) is the "off" gesture.
        val style = Notification.MediaStyle()
            .setShowActionsInCompactView(
                *compact.take(3).toIntArray()
            )
        session?.let { style.setMediaSession(it.sessionToken) }
        builder.setStyle(style)

        return builder.build()
    }

    private fun goForeground() {
        try {
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIF_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIF_ID, notification)
            }
            foreground = true
        } catch (_: Exception) {
        }
    }

    private fun stopAndQuit() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
        }
        foreground = false
        stopSelf()
    }
}

