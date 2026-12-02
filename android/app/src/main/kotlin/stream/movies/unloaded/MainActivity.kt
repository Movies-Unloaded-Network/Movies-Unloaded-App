package stream.movies.unloaded

import android.app.PictureInPictureParams
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.math.abs
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private var pipChannel: MethodChannel? = null
    private var autoPip = false
    private var lastW = 16f
    private var lastH = 9f

    // Live-TV brightness/volume override. The values captured here are
    // restored when the player route is popped (or the activity dies).
    private var avActive = false
    private var previousVolume = -1
    private var previousBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Media notification: Dart owns the player, this channel owns the
        // foreground service + MediaSession (lock screen / headset keys).
        val mediaChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stream.movies.unloaded/media"
        )
        PlaybackService.channel = mediaChannel
        mediaChannel.setMethodCallHandler { call, result ->
            val args = (call.arguments as? Map<*, *>)?.entries?.associate {
                it.key.toString() to it.value
            } ?: emptyMap()
            when (call.method) {
                "show" -> {
                    PlaybackService.show(this, args)
                    result.success(true)
                }
                "update" -> {
                    PlaybackService.update(args)
                    result.success(true)
                }
                "hide" -> {
                    PlaybackService.hide(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stream.movies.unloaded/storage"
        ).setMethodCallHandler { call, result ->
            if (call.method == "stats") {
                try {
                    val stat = StatFs(Environment.getDataDirectory().path)
                    result.success(
                        mapOf(
                            "total" to stat.totalBytes,
                            "free" to stat.availableBytes
                        )
                    )
                } catch (e: Exception) {
                    result.error("statfs", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }
        // Live-TV system brightness/volume. Window brightness needs no
        // WRITE_SETTINGS permission, and the music stream volume is
        // restored when the player leaves.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stream.movies.unloaded/av"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "enter" -> result.success(enterAvOverride())
                "state" -> result.success(readAvState())
                "setBrightness" -> {
                    val value = (call.arguments as? Number)?.toFloat() ?: 1f
                    result.success(setAvBrightness(value))
                }
                "setVolume" -> {
                    val value = (call.arguments as? Number)?.toFloat() ?: 1f
                    result.success(setAvVolume(value))
                }
                "restore" -> {
                    restoreAvOverride()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        // Native share: hard-link the finished download into the share
        // provider cache and fire ACTION_SEND. Copying a multi-GB movie
        // (what share_plus does) leaves the sheet blank for seconds.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stream.movies.unloaded/share"
        ).setMethodCallHandler { call, result ->
            if (call.method != "shareFile") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val path = call.argument<String>("path")
            if (path.isNullOrBlank()) {
                result.error("bad_args", "path is required", null)
                return@setMethodCallHandler
            }
            val text = call.argument<String>("text")
            val mime = call.argument<String>("mime") ?: "application/octet-stream"
            Thread {
                var uri: Uri? = null
                try {
                    uri = prepareShareUri(path)
                } catch (_: Throwable) {
                    uri = null
                }
                runOnUiThread {
                    val ready = uri
                    if (ready == null) {
                        result.success(false)
                        return@runOnUiThread
                    }
                    try {
                        launchShare(ready, text, mime)
                        result.success(true)
                    } catch (_: Throwable) {
                        result.success(false)
                    }
                }
            }.start()
        }
        // Picture-in-Picture: the activity keeps rendering the player in
        // the system PiP window. Dart only requests entry and toggles the
        // "auto-enter when leaving the app while a video plays" flag.
        pipChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stream.movies.unloaded/pip"
        )
        pipChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "enter" -> {
                    lastW = (call.argument<Number>("width") ?: 16).toFloat()
                    lastH = (call.argument<Number>("height") ?: 9).toFloat()
                    result.success(enterPip())
                }
                "setAutoEnter" -> {
                    autoPip = call.argument<Boolean>("enabled") ?: false
                    applyAutoPip()
                    result.success(true)
                }
                "isSupported" -> result.success(supportsPip())
                else -> result.notImplemented()
            }
        }
        // Self-update: hand the downloaded APK to the system installer.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "stream.movies.unloaded/update"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "canInstall" -> result.success(
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                        packageManager.canRequestPackageInstalls()
                )
                "settings" -> {
                    try {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            )
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("settings", e.message, null)
                    }
                }
                "install" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("bad_args", "path is required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.update_provider",
                            File(path)
                        )
                        startActivity(
                            Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(
                                    uri,
                                    "application/vnd.android.package-archive"
                                )
                                addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_ACTIVITY_NEW_TASK
                                )
                            }
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("install", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun audioManager(): AudioManager? =
        getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    /**
     * Starts an immersive AV session. Called once when the live player
     * opens; captures the current values so [restoreAvOverride] can undo
     * every brightness/volume change the player makes.
     */
    private fun enterAvOverride(): Map<String, Double> {
        if (!avActive) {
            val am = audioManager()
            val max = am?.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                ?.coerceAtLeast(1) ?: 1
            previousVolume = am?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: max
            previousBrightness = window.attributes.screenBrightness
            avActive = true
        }
        return readAvState()
    }

    /**
     * Current values the player should mirror. While a gesture has set
     * the window brightness we report that override (it is what the
     * screen is actually showing); otherwise we report the live system
     * brightness, so changing it from Quick Settings updates the HUD.
     * Volume is always the real music stream, including hardware-key
     * changes.
     */
    private fun readAvState(): Map<String, Double> {
        val am = audioManager()
        val max = am?.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            ?.coerceAtLeast(1) ?: 1
        val current = am?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: max
        val windowLevel = window.attributes.screenBrightness
        val level = if (windowLevel >= 0f) {
            windowLevel.toDouble()
        } else {
            systemBrightnessLevel()
        }
        return mapOf(
            "volume" to (current.toDouble() / max).coerceIn(0.0, 1.0),
            "brightness" to level.coerceIn(0.01, 1.0)
        )
    }

    /** Reads the brightness slider as 0..1, respecting OEM max values. */
    private fun systemBrightnessLevel(): Double {
        return try {
            val id = resources.getIdentifier(
                "config_screenBrightnessSettingMaximum",
                "integer",
                "android"
            )
            val max = if (id > 0) {
                resources.getInteger(id).coerceAtLeast(1)
            } else {
                255
            }
            val value = Settings.System.getInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
                max / 2
            )
            (value.toDouble() / max).coerceIn(0.01, 1.0)
        } catch (_: Exception) {
            0.5
        }
    }

    private fun setAvBrightness(value: Float): Boolean {
        if (!avActive) enterAvOverride()
        return try {
            val attrs = window.attributes
            attrs.screenBrightness = value.coerceIn(0.01f, 1f)
            window.attributes = attrs
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun setAvVolume(value: Float): Boolean {
        if (!avActive) enterAvOverride()
        val am = audioManager() ?: return false
        return try {
            val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val target = (value.coerceIn(0f, 1f) * max).roundToInt().coerceIn(0, max)
            am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun restoreAvOverride() {
        if (!avActive) return
        avActive = false
        try {
            val attrs = window.attributes
            attrs.screenBrightness = previousBrightness
            window.attributes = attrs
        } catch (_: Exception) {
        }
        if (previousVolume >= 0) {
            try {
                audioManager()?.setStreamVolume(
                    AudioManager.STREAM_MUSIC,
                    previousVolume,
                    0
                )
            } catch (_: Exception) {
            }
        }
        previousVolume = -1
    }

    override fun onDestroy() {
        restoreAvOverride()
        super.onDestroy()
    }

    private fun supportsPip(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun aspectRational(w: Float, h: Float): Rational {
        var r = if (w > 0f && h > 0f) w / h else 16f / 9f
        r = r.coerceIn(1f / 2.39f, 2.39f)
        val known = listOf(
            1f to Rational(1, 1),
            4f / 3f to Rational(4, 3),
            16f / 9f to Rational(16, 9),
            18f / 9f to Rational(18, 9),
            21f / 9f to Rational(21, 9),
            2f to Rational(2, 1)
        )
        for ((target, rational) in known) {
            if (abs(target - r) < 0.06f) return rational
        }
        return Rational((r * 1000).toInt().coerceAtLeast(1), 1000)
    }

    private fun pipParams(auto: Boolean): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(aspectRational(lastW, lastH))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(auto)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun applyAutoPip() {
        if (!supportsPip()) return
        try {
            setPictureInPictureParams(pipParams(autoPip))
        } catch (_: Exception) {
        }
    }

    private fun enterPip(): Boolean {
        if (!supportsPip()) return false
        return try {
            enterPictureInPictureMode(pipParams(false))
        } catch (_: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        // Pre-Android 12 params cannot carry the auto-enter flag, so enter
        // PiP manually when the user goes home with a video running.
        if (autoPip && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            enterPip()
        }
        super.onUserLeaveHint()
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("onPipChanged", isInPictureInPictureMode)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Android 12+ forces a system splash (black + launcher icon) with a
        // fade-out veil. Remove it instantly on first frame so there is no
        // faded flash before the full-brightness Flutter art takes over.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            splashScreen.setOnExitAnimationListener { it.remove() }
        }
        super.onCreate(savedInstanceState)
    }

    /**
     * Exposes [path] through the share provider's cache folder.
     *
     * A hard link is an O(1) metadata operation, so a 2 GB movie is
     * share-ready instantly; a real copy (the old behaviour, and the
     * fallback when the link cannot be created) is what made the sheet
     * appear seconds late.
     */
    private fun prepareShareUri(path: String): Uri? {
        val src = File(path)
        if (!src.isFile) return null
        val dir = File(cacheDir, "share_plus")
        if (!dir.exists() && !dir.mkdirs()) return null
        // Drop links left by earlier shares so the folder cannot grow.
        val staleBefore = System.currentTimeMillis() - 24L * 60L * 60L * 1000L
        dir.listFiles()?.forEach { if (it.lastModified() < staleBefore) it.delete() }

        val base = src.name.take(80)
        val link = File(dir, "s${System.currentTimeMillis()}_$base")
        var linked = false
        try {
            android.system.Os.link(src.absolutePath, link.absolutePath)
            linked = true
        } catch (_: Throwable) {
            linked = false
        }
        if (!linked) {
            try {
                src.inputStream().use { input ->
                    link.outputStream().use { output ->
                        input.copyTo(output, 1 shl 16)
                    }
                }
            } catch (_: Throwable) {
                link.delete()
                return null
            }
        }
        return FileProvider.getUriForFile(
            this,
            "$packageName.flutter.share_provider",
            link
        )
    }

    private fun launchShare(uri: Uri, text: String?, mime: String) {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            if (!text.isNullOrBlank()) putExtra(Intent.EXTRA_TEXT, text)
            clipData = ClipData.newRawUri("", uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(send, null).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(chooser)
    }
}
