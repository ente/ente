package io.ente.photos.platform

import io.ente.photos.platform.flutter.CountryNamesChannelAdapter
import io.ente.photos.platform.flutter.DeviceHealthChannelAdapter
import io.ente.photos.platform.flutter.DeviceTrashChannelAdapter
import io.ente.photos.platform.flutter.LocalMediaChannelAdapter
import io.ente.photos.platform.flutter.PipChannelAdapter
import io.ente.photos.platform.flutter.ProcessLockChannelAdapter
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

class PhotosPlatformPlugin : FlutterPlugin, ActivityAware {
    private val countryNamesAdapter = CountryNamesChannelAdapter()
    private val deviceHealthAdapter = DeviceHealthChannelAdapter()
    private val deviceTrashAdapter = DeviceTrashChannelAdapter()
    private val localMediaAdapter = LocalMediaChannelAdapter()
    private val pipAdapter = PipChannelAdapter()
    private val processLockAdapter = ProcessLockChannelAdapter()
    private var activityBinding: ActivityPluginBinding? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        countryNamesAdapter.attach(binding)
        deviceHealthAdapter.attach(binding)
        deviceTrashAdapter.attach(binding)
        localMediaAdapter.attach(binding)
        pipAdapter.attach(binding)
        processLockAdapter.attach(binding)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detachActivity(forConfigChanges = false)
        countryNamesAdapter.detach()
        deviceHealthAdapter.detach()
        deviceTrashAdapter.detach()
        localMediaAdapter.detach()
        pipAdapter.detach()
        processLockAdapter.detach()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        attachActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity(forConfigChanges = true)
    }

    override fun onDetachedFromActivity() {
        detachActivity(forConfigChanges = false)
    }

    private fun attachActivity(binding: ActivityPluginBinding) {
        activityBinding?.removeActivityResultListener(localMediaAdapter)
        activityBinding = binding
        binding.addActivityResultListener(localMediaAdapter)
        localMediaAdapter.attachActivity(binding.activity)
        pipAdapter.attachActivity(binding.activity)
    }

    private fun detachActivity(forConfigChanges: Boolean) {
        activityBinding?.removeActivityResultListener(localMediaAdapter)
        activityBinding = null
        localMediaAdapter.detachActivity(forConfigChanges = forConfigChanges)
        pipAdapter.detachActivity()
    }
}
