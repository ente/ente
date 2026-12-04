package io.ente.photos.pip

import android.app.Activity
import android.app.AppOpsManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Base64
import android.view.ViewTreeObserver
import android.view.WindowManager
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class EntePipPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var activity: Activity? = null
    private val handler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        PipActivity.release(this)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(isSupported())
            "start" -> start(call, result)
            "finishRestore" -> result.success(null)
            "stop" -> {
                PipActivity.stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun isSupported(): Boolean {
        val hasFeature =
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
        @Suppress("DEPRECATION")
        val mode =
            context.getSystemService(AppOpsManager::class.java).checkOpNoThrow(
                AppOpsManager.OPSTR_PICTURE_IN_PICTURE,
                Process.myUid(),
                context.packageName,
            )
        return hasFeature && mode == AppOpsManager.MODE_ALLOWED
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val positionMs = call.argument<Number>("positionMs")?.toLong()
        val muted = call.argument<Boolean>("muted")
        val speed = call.argument<Double>("speed")?.toFloat()
        val loop = call.argument<Boolean>("loop")
        if (path == null || positionMs == null || muted == null || speed == null || loop == null) {
            result.error("INVALID_ARGS", null, null)
            return
        }
        if (!isSupported()) {
            result.error("UNSUPPORTED", null, null)
            return
        }
        val playlist = call.argument<String>("hlsPlaylist")
        val mediaItem =
            if (playlist != null) {
                val encoded = Base64.encodeToString(playlist.toByteArray(), Base64.NO_WRAP)
                MediaItem.Builder()
                    .setUri("data:${MimeTypes.APPLICATION_M3U8};base64,$encoded")
                    .setMimeType(MimeTypes.APPLICATION_M3U8)
                    .build()
            } else {
                val file = File(path)
                if (!file.exists()) {
                    result.error("FILE_MISSING", null, null)
                    return
                }
                MediaItem.fromUri(Uri.fromFile(file))
            }
        val secureFlag = WindowManager.LayoutParams.FLAG_SECURE
        val isSecure = activity?.window?.attributes?.flags?.and(secureFlag) == secureFlag
        PipActivity.start(
            context,
            PipVideo(this, path, mediaItem, positionMs, muted, speed, loop, isSecure),
            result,
        )
    }

    internal fun reportHeld(paths: List<String>) {
        channel.invokeMethod("held", mapOf("paths" to paths))
    }

    internal fun restore(
        path: String,
        positionMs: Long,
        isPlaying: Boolean,
    ) {
        val arguments =
            mapOf("path" to path, "positionMs" to positionMs, "isPlaying" to isPlaying)
        whenHostFocused { channel.invokeMethod("restore", arguments) }
    }

    private fun whenHostFocused(action: () -> Unit) {
        val view = activity?.window?.decorView
        if (view == null || view.hasWindowFocus()) {
            action()
            return
        }
        val listener =
            object : ViewTreeObserver.OnWindowFocusChangeListener {
                override fun onWindowFocusChanged(hasFocus: Boolean) {
                    if (!hasFocus) return
                    view.viewTreeObserver.removeOnWindowFocusChangeListener(this)
                    view.post(action)
                }
            }
        view.viewTreeObserver.addOnWindowFocusChangeListener(listener)
        handler.postDelayed({
            view.viewTreeObserver.removeOnWindowFocusChangeListener(listener)
        }, RESTORE_TIMEOUT_MS)
    }

    private companion object {
        const val CHANNEL = "io.ente.photos/pip"
        const val RESTORE_TIMEOUT_MS = 2_000L
    }
}
