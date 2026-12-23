package io.ente.devicemedia

import org.json.JSONException
import org.json.JSONObject

public data class AndroidVolumeCheckpoint(
    public val volumeName: String,
    public val mediaStoreVersion: String,
    public val lastGeneration: Long,
    public val imageAccess: MediaAccessLevel,
    public val videoAccess: MediaAccessLevel,
    public val filter: MediaFilter = MediaFilter(),
    public val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
) {
    public fun encodeToBytes(): ByteArray {
        val json =
            JSONObject().apply {
                put("schemaVersion", schemaVersion)
                put("volumeName", volumeName)
                put("mediaStoreVersion", mediaStoreVersion)
                put("lastGeneration", lastGeneration)
                put("imageAccess", imageAccess.name)
                put("videoAccess", videoAccess.name)
                put("includeImages", filter.includeImages)
                put("includeVideos", filter.includeVideos)
            }
        return json.toString().toByteArray(Charsets.UTF_8)
    }

    public companion object {
        public const val CURRENT_SCHEMA_VERSION: Int = 2

        public fun decodeFromBytes(bytes: ByteArray): AndroidVolumeCheckpoint {
            try {
                val json = JSONObject(bytes.toString(Charsets.UTF_8))
                val version = json.getInt("schemaVersion")
                if (version != CURRENT_SCHEMA_VERSION) {
                    throw DeviceMediaException.InvalidCheckpoint(
                        "Unsupported schemaVersion=$version"
                    )
                }
                return AndroidVolumeCheckpoint(
                    volumeName = json.getString("volumeName"),
                    mediaStoreVersion = json.getString("mediaStoreVersion"),
                    lastGeneration = json.getLong("lastGeneration"),
                    imageAccess = MediaAccessLevel.valueOf(json.getString("imageAccess")),
                    videoAccess = MediaAccessLevel.valueOf(json.getString("videoAccess")),
                    filter =
                        MediaFilter(
                            includeImages = json.getBoolean("includeImages"),
                            includeVideos = json.getBoolean("includeVideos"),
                        ),
                    schemaVersion = version,
                )
            } catch (error: DeviceMediaException.InvalidCheckpoint) {
                throw error
            } catch (error: JSONException) {
                throw DeviceMediaException.InvalidCheckpoint(
                    error.message ?: "Malformed JSON",
                    error,
                )
            } catch (error: IllegalArgumentException) {
                throw DeviceMediaException.InvalidCheckpoint(
                    error.message ?: "Invalid enum value",
                    error,
                )
            }
        }
    }
}

public enum class VolumeSyncStatus {
    MOUNTED_READY,
    MOUNTED_NEEDS_RESCAN,
    OFFLINE,
}

public enum class VolumeResetReason {
    VOLUME_NEW_OR_REMOUNTED,
    MEDIA_STORE_VERSION_CHANGED,
    MEDIA_STORE_VERSION_UNAVAILABLE,
    PERMISSION_SCOPE_CHANGED,
    PARTIAL_ACCESS_REQUIRES_FULL_RECONCILIATION,
    FILTER_SCOPE_CHANGED,
    VISIBILITY_CHANGED_MID_SCAN,
    VOLUME_UNMOUNTED_MID_SCAN,
    MEDIA_STORE_CHANGED_MID_SCAN,
}

public data class VolumeInspection(
    public val volumeName: String,
    public val status: VolumeSyncStatus,
    public val currentMediaStoreVersion: String?,
    public val resetReason: VolumeResetReason? = null,
)

public enum class VolumeUnseenPolicy {
    MARK_ABSENT_FROM_INDEX,
    MARK_ACCESS_LOST,
}

public data class VolumeAssetBatch(
    public val scanId: String,
    public val volumeName: String,
    public val assets: List<DeviceAsset>,
)

public sealed interface VolumeFullScanOutcome {
    public data class Completed(
        public val scanId: String,
        public val checkpoint: AndroidVolumeCheckpoint,
        public val unseenPolicy: VolumeUnseenPolicy,
        public val scannedAssetCount: Int,
        public val albums: List<DeviceAlbum>,
    ) : VolumeFullScanOutcome

    public data class AccessLost(
        public val scanId: String,
        public val permissions: MediaPermissions,
    ) : VolumeFullScanOutcome

    public data class VolumeOffline(public val scanId: String, public val volumeName: String) :
        VolumeFullScanOutcome

    public data class Invalidated(public val scanId: String, public val reason: VolumeResetReason) :
        VolumeFullScanOutcome
}

public sealed interface VolumeIncrementalOutcome {
    /**
     * Generation deltas omit removals and hidden items. Pair with reconcileHints or
     * streamLiveIdentities.
     */
    public data class Applied(
        public val checkpoint: AndroidVolumeCheckpoint,
        public val changedAssetCount: Int,
    ) : VolumeIncrementalOutcome

    public data class RequiresFullRescan(public val reason: VolumeResetReason) :
        VolumeIncrementalOutcome

    public data class VolumeOffline(public val volumeName: String) : VolumeIncrementalOutcome

    public data class AccessLost(public val permissions: MediaPermissions) :
        VolumeIncrementalOutcome
}

public sealed interface IdentitySweepOutcome {
    public data class Completed(
        public val volumeName: String,
        public val mediaStoreVersion: String,
        public val liveIdentityCount: Int,
    ) : IdentitySweepOutcome

    public data class RequiresFullRescan(public val reason: VolumeResetReason) :
        IdentitySweepOutcome

    public data class VolumeOffline(public val volumeName: String) : IdentitySweepOutcome

    public data class AccessLost(public val permissions: MediaPermissions) : IdentitySweepOutcome
}

public sealed interface HintReconciliationState {
    public data class Present(public val asset: DeviceAsset) : HintReconciliationState

    public data class Replaced(public val asset: DeviceAsset) : HintReconciliationState

    public data object Missing : HintReconciliationState

    public data object VolumeOffline : HintReconciliationState

    public data object VolumeVersionChanged : HintReconciliationState

    public data object VolumeVersionUnavailable : HintReconciliationState

    public data object AccessLost : HintReconciliationState
}
