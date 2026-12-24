package io.ente.photos.platform.flutter

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.ente.photos.platform.localmedia.LocalMediaMutationAction
import io.ente.photos.platform.localmedia.LocalMediaMutationResult
import io.ente.photos.platform.localmedia.LocalMediaMutationService
import io.ente.photos.platform.localmedia.LocalMediaMutationStatus
import io.ente.photos.platform.localmedia.LocalMediaOriginStager
import io.ente.photos.platform.localmedia.LocalMediaQueryService
import io.ente.photos.platform.localmedia.PreparedMediaMutation
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.util.concurrent.Executors

internal class LocalMediaChannelAdapter :
    MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener {
    private data class PendingMutation(
        val result: MethodChannel.Result,
        var affectedIds: List<String>? = null,
        var missingIds: List<String>? = null,
        var launched: Boolean = false,
    )

    private lateinit var methodChannel: MethodChannel
    private lateinit var queryService: LocalMediaQueryService
    private lateinit var mutationService: LocalMediaMutationService
    private lateinit var originStager: LocalMediaOriginStager
    private val executor = Executors.newSingleThreadExecutor()
    private val stageExecutor = Executors.newFixedThreadPool(STAGE_EXECUTOR_THREADS)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var activity: Activity? = null
    private var pendingMutation: PendingMutation? = null

    @Volatile
    private var isClosed = false

    fun attach(binding: FlutterPlugin.FlutterPluginBinding) {
        isClosed = false
        val appContext = binding.applicationContext
        queryService = LocalMediaQueryService(appContext)
        mutationService = LocalMediaMutationService(appContext.contentResolver)
        originStager = LocalMediaOriginStager(appContext.contentResolver)
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)
    }

    fun attachActivity(activity: Activity) {
        this.activity = activity
    }

    fun detachActivity(forConfigChanges: Boolean) {
        activity = null
        if (!forConfigChanges) {
            failPendingMutation(
                code = "local_media_activity_detached",
                message = "Activity detached before media mutation completed",
            )
        }
    }

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "localMedia.assetExists" -> handleAssetExists(call, result)
            "localMedia.stageOriginFile" -> handleStageOriginFile(call, result)
            "localMedia.deleteAssets" ->
                handleMutation(LocalMediaMutationAction.DELETE, call, result)

            "localMedia.moveToTrash" ->
                handleMutation(LocalMediaMutationAction.MOVE_TO_TRASH, call, result)

            "localMedia.restoreFromTrash" ->
                handleMutation(LocalMediaMutationAction.RESTORE_FROM_TRASH, call, result)

            else -> result.notImplemented()
        }
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ): Boolean {
        if (requestCode != MEDIA_MUTATION_REQUEST_CODE) {
            return false
        }
        val pending = pendingMutation ?: return false
        if (!pending.launched) {
            return false
        }
        pendingMutation = null
        val mutationResult = if (resultCode == Activity.RESULT_OK) {
            LocalMediaMutationResult(
                status = LocalMediaMutationStatus.COMPLETED,
                affectedIds = pending.affectedIds.orEmpty(),
                missingIds = pending.missingIds.orEmpty(),
            )
        } else {
            LocalMediaMutationResult(
                status = LocalMediaMutationStatus.CANCELLED,
                affectedIds = emptyList(),
                missingIds = pending.missingIds.orEmpty(),
            )
        }
        pending.result.success(mutationResult.toChannelMap())
        return true
    }

    fun detach() {
        isClosed = true
        methodChannel.setMethodCallHandler(null)
        failPendingMutation(
            code = "local_media_activity_detached",
            message = "Plugin detached before media mutation completed",
        )
        activity = null
        executor.shutdownNow()
        stageExecutor.shutdownNow()
        mainHandler.removeCallbacksAndMessages(null)
    }

    private fun handleStageOriginFile(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.success(null)
            return
        }
        val localId = call.argument<String>("localID")
        val targetPath = call.argument<String>("targetPath")
        if (localId.isNullOrBlank() || targetPath.isNullOrBlank()) {
            result.error(
                "local_media_stage_failed",
                "localID and targetPath must be non-empty strings",
                null,
            )
            return
        }
        stageExecutor.execute {
            try {
                val stagedPath = originStager.stageOriginFile(localId, targetPath)
                mainHandler.post {
                    if (!isClosed) result.success(stagedPath)
                }
            } catch (error: Exception) {
                mainHandler.post {
                    if (!isClosed) {
                        result.error(
                            "local_media_stage_failed",
                            "${error.javaClass.simpleName}: ${error.message}",
                            null,
                        )
                    }
                }
            }
        }
    }

    private fun handleAssetExists(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val localId = call.argument<String>("localID")
        if (localId == null) {
            result.error("local_media_query_failed", "Missing localID", null)
            return
        }
        executor.execute {
            try {
                val exists = queryService.assetExists(localId)
                mainHandler.post {
                    if (!isClosed) result.success(exists)
                }
            } catch (error: Exception) {
                mainHandler.post {
                    if (!isClosed) {
                        result.error("local_media_query_failed", error.message, null)
                    }
                }
            }
        }
    }

    private fun handleMutation(
        action: LocalMediaMutationAction,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.error("local_media_unsupported", null, null)
            return
        }
        val rawIds = call.argument<List<*>>("localIDs")
        val localIds = rawIds?.mapNotNull { it as? String }
        if (rawIds == null || localIds == null || localIds.size != rawIds.size) {
            result.error("local_media_invalid_args", "localIDs must be a list of strings", null)
            return
        }
        if (pendingMutation != null) {
            result.error(
                "local_media_operation_in_progress",
                "Another local media mutation is already in progress",
                null,
            )
            return
        }
        if (activity == null) {
            result.error(
                "local_media_activity_unavailable",
                "No active Activity available for media mutation",
                null,
            )
            return
        }

        val reserved = PendingMutation(result = result)
        pendingMutation = reserved

        executor.execute {
            try {
                val prepared = mutationService.prepareMutation(action, localIds)
                mainHandler.post {
                    if (isClosed || pendingMutation !== reserved) {
                        return@post
                    }
                    when (prepared) {
                        is PreparedMediaMutation.NoOp -> {
                            pendingMutation = null
                            result.success(prepared.result.toChannelMap())
                        }

                        is PreparedMediaMutation.RequiresConfirmation -> {
                            val currentActivity = activity
                            if (currentActivity == null) {
                                pendingMutation = null
                                result.error(
                                    "local_media_activity_unavailable",
                                    "No active Activity available for media mutation",
                                    null,
                                )
                                return@post
                            }
                            reserved.affectedIds = prepared.affectedIds
                            reserved.missingIds = prepared.missingIds
                            reserved.launched = true
                            try {
                                currentActivity.startIntentSenderForResult(
                                    prepared.pendingIntent.intentSender,
                                    MEDIA_MUTATION_REQUEST_CODE,
                                    null,
                                    0,
                                    0,
                                    0,
                                )
                            } catch (error: Exception) {
                                pendingMutation = null
                                result.error("local_media_mutation_failed", error.message, null)
                            }
                        }
                    }
                }
            } catch (error: Exception) {
                mainHandler.post {
                    if (isClosed || pendingMutation !== reserved) {
                        return@post
                    }
                    pendingMutation = null
                    result.error("local_media_mutation_failed", error.message, null)
                }
            }
        }
    }

    private fun failPendingMutation(
        code: String,
        message: String,
    ) {
        val pending = pendingMutation ?: return
        pendingMutation = null
        pending.result.error(code, message, null)
    }

    private fun LocalMediaMutationResult.toChannelMap(): Map<String, Any> =
        mapOf(
            "status" to when (status) {
                LocalMediaMutationStatus.COMPLETED -> "completed"
                LocalMediaMutationStatus.CANCELLED -> "cancelled"
            },
            "affectedIDs" to affectedIds,
            "missingIDs" to missingIds,
        )

    private companion object {
        const val METHOD_CHANNEL = "io.ente.photos.platform/local_media"
        const val MEDIA_MUTATION_REQUEST_CODE = 40169
        const val STAGE_EXECUTOR_THREADS = 4
    }
}
