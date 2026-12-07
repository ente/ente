package io.ente.auth

import android.os.Build
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import io.ente.auth.watch.PhoneCompanion
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

internal object WatchBridge {
    fun register(activity: MainActivity, engine: FlutterEngine) {
        if (Build.VERSION.SDK_INT < 26) return
        val owner = PhoneCompanion(activity.applicationContext)
        val messenger = engine.dartExecutor.binaryMessenger
        val methods = MethodChannel(messenger, "io.ente.auth/watch").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> owner.state { result.complete(it.map(PhoneCompanion.State::asMap)) }
                    "store" -> owner.store(call.argument("record"), call.argument("envelope"),
                        call.argument("enrollmentID")) { result.complete(it.map { null }) }
                    "clear" -> owner.clear { result.complete(it.map { null }) }
                    "install" -> owner.install { result.complete(it.map { null }) }
                    else -> result.notImplemented()
                }
            }
        }
        val events = EventChannel(messenger, "io.ente.auth/watch/state").also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                    owner.onChange = { sink.success(null) }
                }
                override fun onCancel(arguments: Any?) {
                    owner.onChange = null
                }
            })
        }
        activity.lifecycle.addObserver(LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> owner.setForeground(true)
                Lifecycle.Event.ON_PAUSE -> owner.setForeground(false)
                Lifecycle.Event.ON_DESTROY -> {
                    methods.setMethodCallHandler(null)
                    events.setStreamHandler(null)
                    owner.close()
                }
                else -> Unit
            }
        })
    }
}

private fun PhoneCompanion.State.asMap(): Map<String, Any?> = mapOf(
    "available" to available, "vaultEpoch" to vaultEpoch, "record" to record,
    "statuses" to statuses.map { mapOf("connected" to it.connected, "data" to it.data) }, "device" to device)

private fun MethodChannel.Result.complete(outcome: Result<Any?>) =
    outcome.fold(this::success) { error("watchUnavailable", "Could not update the watch.", null) }
