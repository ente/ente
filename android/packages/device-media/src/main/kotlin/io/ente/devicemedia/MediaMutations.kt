package io.ente.devicemedia

import android.app.Activity
import android.app.PendingIntent
import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.MediaStore
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

public enum class MediaMutationAction {
    DELETE,
    MOVE_TO_TRASH,
    RESTORE_FROM_TRASH,
    WRITE,
    MARK_FAVORITE,
    UNMARK_FAVORITE,
}

public data class MutationTarget(
    public val identity: DeviceAssetIdentity,
    public val expectedMediaType: DeviceMediaType? = null,
    public val expectedVolumeVersion: String? = identity.mediaStoreVersion,
    public val expectedGenerationModified: Long? = null,
    public val expectedSizeBytes: Long? = null,
    public val expectedDateModifiedSeconds: Long? = null,
)

public data class FreeUpSpaceTarget(
    public val identity: DeviceAssetIdentity,
    public val expectedMediaType: DeviceMediaType,
    public val expectedGenerationModified: Long,
    public val expectedSizeBytes: Long,
) {
    internal fun toMutationTarget(): MutationTarget =
        MutationTarget(
            identity = identity,
            expectedMediaType = expectedMediaType,
            expectedVolumeVersion = identity.mediaStoreVersion,
            expectedGenerationModified = expectedGenerationModified,
            expectedSizeBytes = expectedSizeBytes,
        )
}

public sealed interface PreparedMediaMutation {
    public data class RequiresUserConfirmation(
        public val batchId: String,
        public val action: MediaMutationAction,
        public val pendingIntent: PendingIntent,
        public val plannedTargets: List<MutationTarget>,
        public val missingIdentities: List<DeviceAssetIdentity>,
        public val skippedDrifted: List<DeviceAssetIdentity>,
        public val skippedMissingEvidence: List<DeviceAssetIdentity>,
        public val skippedOffline: List<DeviceAssetIdentity>,
        public val remainingTargets: List<MutationTarget>,
    ) : PreparedMediaMutation

    public data class NothingToMutate(
        public val action: MediaMutationAction,
        public val missingIdentities: List<DeviceAssetIdentity>,
        public val skippedDrifted: List<DeviceAssetIdentity>,
        public val skippedMissingEvidence: List<DeviceAssetIdentity>,
        public val skippedOffline: List<DeviceAssetIdentity>,
    ) : PreparedMediaMutation
}

public enum class ReconciledItemOutcome {
    CONFIRMED_APPLIED,
    ABSENT_AFTER_DELETE,
    WRITE_GRANT_APPROVED,
    USER_CANCELLED_STILL_PRESENT,
    DISAPPEARED_INDEPENDENTLY,
    REPLACED_BY_NEW_INCARNATION,
    UNCHANGED,
    VOLUME_OFFLINE,
    VOLUME_VERSION_CHANGED,
    VOLUME_VERSION_UNAVAILABLE,
    ACCESS_LOST,
}

public data class ReconciledMutationItem(
    public val identity: DeviceAssetIdentity,
    public val outcome: ReconciledItemOutcome,
)

public data class MutationReconciliation(
    public val action: MediaMutationAction,
    public val userApproved: Boolean,
    public val items: List<ReconciledMutationItem>,
) {
    public val confirmedApplied: List<DeviceAssetIdentity>
        get() =
            items
                .filter { it.outcome == ReconciledItemOutcome.CONFIRMED_APPLIED }
                .map { it.identity }

    public val absentAfterDelete: List<DeviceAssetIdentity>
        get() =
            items
                .filter { it.outcome == ReconciledItemOutcome.ABSENT_AFTER_DELETE }
                .map { it.identity }

    public val writeGrantApproved: List<DeviceAssetIdentity>
        get() =
            items
                .filter { it.outcome == ReconciledItemOutcome.WRITE_GRANT_APPROVED }
                .map { it.identity }
}

public class MediaMutations(
    context: Context,
    private val reader: MediaLibraryReader,
    private val permissions: MediaPermissionManager,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val contentResolver: ContentResolver = context.applicationContext.contentResolver
    private val saver = MediaSaver(context, ioDispatcher)

    public suspend fun saveMedia(
        request: SaveMediaRequest,
        source: MediaSaveSource,
        onPendingCreated: (suspend (PendingSaveRecord) -> Unit)? = null,
    ): SavedMediaResult =
        saver.saveMedia(request = request, source = source, onPendingCreated = onPendingCreated)

    public suspend fun reconcilePendingSave(
        record: PendingSaveRecord,
        mediaType: DeviceMediaType,
    ): PendingSaveReconciliation =
        saver.reconcilePendingSave(record = record, mediaType = mediaType)

    public suspend fun deletePendingIfStillPending(record: PendingSaveRecord): Boolean =
        saver.deletePendingIfStillPending(record)

    public suspend fun prepareFreeUpSpaceDelete(
        targets: List<FreeUpSpaceTarget>,
        maxBatchSize: Int = MAX_MEDIA_STORE_BATCH_SIZE,
    ): PreparedMediaMutation {
        if (!IS_FREE_UP_SPACE_ENABLED) {
            throw DeviceMediaException.FreeUpSpaceNotEnabled()
        }
        return prepareMutation(
            action = MediaMutationAction.DELETE,
            targets = targets.map { it.toMutationTarget() },
            maxBatchSize = maxBatchSize,
            requireExpectedVolumeVersion = true,
        )
    }

    public suspend fun prepareFreeUpSpaceTrash(
        targets: List<FreeUpSpaceTarget>,
        maxBatchSize: Int = MAX_MEDIA_STORE_BATCH_SIZE,
    ): PreparedMediaMutation {
        if (!IS_FREE_UP_SPACE_ENABLED) {
            throw DeviceMediaException.FreeUpSpaceNotEnabled()
        }
        return prepareMutation(
            action = MediaMutationAction.MOVE_TO_TRASH,
            targets = targets.map { it.toMutationTarget() },
            maxBatchSize = maxBatchSize,
            requireExpectedVolumeVersion = true,
        )
    }

    public suspend fun prepareMutation(
        action: MediaMutationAction,
        targets: List<MutationTarget>,
        maxBatchSize: Int = MAX_MEDIA_STORE_BATCH_SIZE,
        requireExpectedVolumeVersion: Boolean = false,
    ): PreparedMediaMutation =
        withContext(ioDispatcher) {
            if (targets.isEmpty()) {
                return@withContext PreparedMediaMutation.NothingToMutate(
                    action = action,
                    missingIdentities = emptyList(),
                    skippedDrifted = emptyList(),
                    skippedMissingEvidence = emptyList(),
                    skippedOffline = emptyList(),
                )
            }

            val batchCap = maxBatchSize.coerceIn(1, MAX_MEDIA_STORE_BATCH_SIZE)
            val mounted = reader.mountedVolumes().toMutableSet()
            val orderedTargets =
                if (targets is DeduplicatedTargetSlice) {
                    targets
                } else {
                    val seen = HashSet<DeviceAssetIdentity>(targets.size)
                    val deduped = ArrayList<MutationTarget>(targets.size)
                    for (target in targets) {
                        if (seen.add(target.identity)) {
                            deduped.add(target)
                        }
                    }
                    DeduplicatedTargetSlice(deduped, startIndex = 0)
                }

            val missing = mutableListOf<DeviceAssetIdentity>()
            val drifted = mutableListOf<DeviceAssetIdentity>()
            val missingEvidence = mutableListOf<DeviceAssetIdentity>()
            val offline = mutableListOf<DeviceAssetIdentity>()
            val versionByVolume = HashMap<String, String?>(2)

            var cursorIndex = 0
            var activePairs: List<Pair<MutationTarget, Uri>> = emptyList()
            var didRecheckCurrentBatch = false

            while (activePairs.isNotEmpty() || cursorIndex < orderedTargets.size) {
                currentCoroutineContext().ensureActive()
                if (activePairs.isEmpty()) {
                    // Cap to one tail slice once nonempty to avoid single-ID query storms near
                    // batchCap.
                    val filled = mutableListOf<Pair<MutationTarget, Uri>>()
                    val fullSliceSize = minOf(ID_QUERY_CHUNK_SIZE, batchCap)
                    var didTailSlice = false
                    while (cursorIndex < orderedTargets.size) {
                        currentCoroutineContext().ensureActive()
                        val remainingNeeded = batchCap - filled.size
                        if (remainingNeeded <= 0) break
                        val available = orderedTargets.size - cursorIndex
                        val sliceSize =
                            if (filled.isNotEmpty() && remainingNeeded < fullSliceSize) {
                                if (didTailSlice) break
                                didTailSlice = true
                                minOf(remainingNeeded, available)
                            } else {
                                minOf(fullSliceSize, available)
                            }
                        val sliceEnd = cursorIndex + sliceSize
                        val slice = orderedTargets.subList(cursorIndex, sliceEnd)
                        cursorIndex = sliceEnd
                        validateTargets(
                            targets = slice,
                            mounted = mounted,
                            versionByVolume = versionByVolume,
                            requireExpectedVolumeVersion = requireExpectedVolumeVersion,
                            missing = missing,
                            drifted = drifted,
                            missingEvidence = missingEvidence,
                            offline = offline,
                            eligibleOut = filled,
                        )
                    }
                    if (filled.isEmpty()) break
                    activePairs = filled
                    didRecheckCurrentBatch = false
                }

                val pendingIntent =
                    try {
                        createMediaStoreRequest(action, activePairs.map { it.second })
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: SecurityException) {
                        throw DeviceMediaException.PermissionDenied(
                            permissions.currentReadState().permissions,
                            error,
                        )
                    } catch (error: Exception) {
                        if (error is IllegalArgumentException && !didRecheckCurrentBatch) {
                            didRecheckCurrentBatch = true
                            mounted.clear()
                            mounted.addAll(reader.mountedVolumes())
                            versionByVolume.clear()
                            val rechecked = ArrayList<Pair<MutationTarget, Uri>>(activePairs.size)
                            validateTargets(
                                targets = activePairs.map { it.first },
                                mounted = mounted,
                                versionByVolume = versionByVolume,
                                requireExpectedVolumeVersion = requireExpectedVolumeVersion,
                                missing = missing,
                                drifted = drifted,
                                missingEvidence = missingEvidence,
                                offline = offline,
                                eligibleOut = rechecked,
                            )
                            if (rechecked.size < activePairs.size) {
                                activePairs = rechecked
                                continue
                            }
                        }
                        throw DeviceMediaException.OsError(
                            "Failed to prepare MediaStore mutation: ${error.message}",
                            error,
                        )
                    }

                return@withContext PreparedMediaMutation.RequiresUserConfirmation(
                    batchId = UUID.randomUUID().toString(),
                    action = action,
                    pendingIntent = pendingIntent,
                    plannedTargets = activePairs.map { it.first },
                    missingIdentities = missing,
                    skippedDrifted = drifted,
                    skippedMissingEvidence = missingEvidence,
                    skippedOffline = offline,
                    remainingTargets = orderedTargets.tailFrom(cursorIndex),
                )
            }

            PreparedMediaMutation.NothingToMutate(
                action = action,
                missingIdentities = missing,
                skippedDrifted = drifted,
                skippedMissingEvidence = missingEvidence,
                skippedOffline = offline,
            )
        }

    public suspend fun reconcileMutation(
        action: MediaMutationAction,
        plannedTargets: List<MutationTarget>,
        activityResultCode: Int,
    ): MutationReconciliation =
        withContext(ioDispatcher) {
            val userApproved = activityResultCode == Activity.RESULT_OK
            if (plannedTargets.isEmpty()) {
                return@withContext MutationReconciliation(
                    action = action,
                    userApproved = userApproved,
                    items = emptyList(),
                )
            }

            val startState = permissions.currentReadState()
            val startPermissions = startState.permissions
            if (!startPermissions.hasAnyReadAccess) {
                return@withContext MutationReconciliation(
                    action = action,
                    userApproved = userApproved,
                    items =
                        plannedTargets.map {
                            ReconciledMutationItem(it.identity, ReconciledItemOutcome.ACCESS_LOST)
                        },
                )
            }

            val mounted = reader.mountedVolumes()
            val results = ArrayList<ReconciledMutationItem>(plannedTargets.size)

            for ((volumeName, volumeTargets) in plannedTargets.groupBy { it.identity.volumeName }) {
                if (volumeName !in mounted) {
                    for (target in volumeTargets) {
                        results.add(
                            ReconciledMutationItem(
                                target.identity,
                                ReconciledItemOutcome.VOLUME_OFFLINE,
                            )
                        )
                    }
                    continue
                }
                val startVersion = reader.mediaStoreVersion(volumeName)
                val liveById =
                    try {
                        reader.fetchAssetsByIdsCancellable(
                            volumeName = volumeName,
                            mediaStoreIds = volumeTargets.map { it.identity.mediaStoreId },
                            includeTrashed = true,
                            includePending = true,
                        )
                    } catch (_: DeviceMediaException.VolumeOffline) {
                        for (target in volumeTargets) {
                            results.add(
                                ReconciledMutationItem(
                                    target.identity,
                                    ReconciledItemOutcome.VOLUME_OFFLINE,
                                )
                            )
                        }
                        continue
                    } catch (_: DeviceMediaException.PermissionDenied) {
                        for (target in volumeTargets) {
                            results.add(
                                ReconciledMutationItem(
                                    target.identity,
                                    ReconciledItemOutcome.ACCESS_LOST,
                                )
                            )
                        }
                        continue
                    }

                val endState = permissions.currentReadState()
                val endPermissions = endState.permissions
                if (
                    !endPermissions.hasAnyReadAccess ||
                        endPermissions.images != startPermissions.images ||
                        endPermissions.videos != startPermissions.videos ||
                        endState.visibilityRevision != startState.visibilityRevision
                ) {
                    for (target in volumeTargets) {
                        results.add(
                            ReconciledMutationItem(
                                target.identity,
                                ReconciledItemOutcome.ACCESS_LOST,
                            )
                        )
                    }
                    continue
                }
                if (volumeName !in reader.mountedVolumes()) {
                    for (target in volumeTargets) {
                        results.add(
                            ReconciledMutationItem(
                                target.identity,
                                ReconciledItemOutcome.VOLUME_OFFLINE,
                            )
                        )
                    }
                    continue
                }
                val endVersion = reader.mediaStoreVersion(volumeName)
                if (startVersion == null || endVersion == null) {
                    for (target in volumeTargets) {
                        results.add(
                            ReconciledMutationItem(
                                target.identity,
                                ReconciledItemOutcome.VOLUME_VERSION_UNAVAILABLE,
                            )
                        )
                    }
                    continue
                }
                if (endVersion != startVersion) {
                    for (target in volumeTargets) {
                        results.add(
                            ReconciledMutationItem(
                                target.identity,
                                ReconciledItemOutcome.VOLUME_VERSION_CHANGED,
                            )
                        )
                    }
                    continue
                }

                for (target in volumeTargets) {
                    val outcome =
                        classifyReconciledTarget(
                            action = action,
                            target = target,
                            live = liveById[target.identity.mediaStoreId],
                            liveVersion = endVersion,
                            permissions = endPermissions,
                            userApproved = userApproved,
                        )
                    results.add(ReconciledMutationItem(target.identity, outcome))
                }
            }

            MutationReconciliation(
                action = action,
                userApproved = userApproved,
                items = results,
            )
        }

    private fun classifyReconciledTarget(
        action: MediaMutationAction,
        target: MutationTarget,
        live: DeviceAsset?,
        liveVersion: String,
        permissions: MediaPermissions,
        userApproved: Boolean,
    ): ReconciledItemOutcome {
        val expectedVersion = target.expectedVolumeVersion?.takeIf { it.isNotBlank() }
        if (expectedVersion != null && liveVersion != expectedVersion) {
            return ReconciledItemOutcome.VOLUME_VERSION_CHANGED
        }

        if (live == null) {
            val expectedType = target.expectedMediaType
            val hasFullReadForTarget =
                if (expectedType != null) {
                    when (expectedType) {
                        DeviceMediaType.IMAGE -> permissions.images == MediaAccessLevel.FULL
                        DeviceMediaType.VIDEO -> permissions.videos == MediaAccessLevel.FULL
                    }
                } else {
                    permissions.hasFullReadAccess
                }
            if (!hasFullReadForTarget) {
                return ReconciledItemOutcome.ACCESS_LOST
            }
            return if (userApproved && action == MediaMutationAction.DELETE) {
                ReconciledItemOutcome.ABSENT_AFTER_DELETE
            } else {
                ReconciledItemOutcome.DISAPPEARED_INDEPENDENTLY
            }
        }

        if (live.identity.generationAdded != target.identity.generationAdded) {
            return ReconciledItemOutcome.REPLACED_BY_NEW_INCARNATION
        }

        if (!userApproved) {
            return ReconciledItemOutcome.USER_CANCELLED_STILL_PRESENT
        }

        return when (action) {
            MediaMutationAction.DELETE -> ReconciledItemOutcome.UNCHANGED
            MediaMutationAction.MOVE_TO_TRASH ->
                if (live.status == DeviceAssetStatus.TRASHED) {
                    ReconciledItemOutcome.CONFIRMED_APPLIED
                } else {
                    ReconciledItemOutcome.UNCHANGED
                }

            MediaMutationAction.RESTORE_FROM_TRASH ->
                if (live.status == DeviceAssetStatus.AVAILABLE) {
                    ReconciledItemOutcome.CONFIRMED_APPLIED
                } else {
                    ReconciledItemOutcome.UNCHANGED
                }

            MediaMutationAction.MARK_FAVORITE ->
                if (live.isFavorite) {
                    ReconciledItemOutcome.CONFIRMED_APPLIED
                } else {
                    ReconciledItemOutcome.UNCHANGED
                }

            MediaMutationAction.UNMARK_FAVORITE ->
                if (!live.isFavorite) {
                    ReconciledItemOutcome.CONFIRMED_APPLIED
                } else {
                    ReconciledItemOutcome.UNCHANGED
                }

            MediaMutationAction.WRITE -> ReconciledItemOutcome.WRITE_GRANT_APPROVED
        }
    }

    private fun createMediaStoreRequest(
        action: MediaMutationAction,
        uris: List<Uri>,
    ): PendingIntent =
        when (action) {
            MediaMutationAction.DELETE -> MediaStore.createDeleteRequest(contentResolver, uris)
            MediaMutationAction.MOVE_TO_TRASH ->
                MediaStore.createTrashRequest(contentResolver, uris, true)

            MediaMutationAction.RESTORE_FROM_TRASH ->
                MediaStore.createTrashRequest(contentResolver, uris, false)

            MediaMutationAction.WRITE -> MediaStore.createWriteRequest(contentResolver, uris)
            MediaMutationAction.MARK_FAVORITE ->
                MediaStore.createFavoriteRequest(contentResolver, uris, true)

            MediaMutationAction.UNMARK_FAVORITE ->
                MediaStore.createFavoriteRequest(contentResolver, uris, false)
        }

    private suspend fun validateTargets(
        targets: List<MutationTarget>,
        mounted: MutableSet<String>,
        versionByVolume: MutableMap<String, String?>,
        requireExpectedVolumeVersion: Boolean,
        missing: MutableList<DeviceAssetIdentity>,
        drifted: MutableList<DeviceAssetIdentity>,
        missingEvidence: MutableList<DeviceAssetIdentity>,
        offline: MutableList<DeviceAssetIdentity>,
        eligibleOut: MutableList<Pair<MutationTarget, Uri>>,
    ) {
        val toQueryByVolume = LinkedHashMap<String, MutableList<MutationTarget>>()
        for (target in targets) {
            val expectedVersion = target.expectedVolumeVersion?.takeIf { it.isNotBlank() }
            if (requireExpectedVolumeVersion && expectedVersion == null) {
                missingEvidence.add(target.identity)
                continue
            }
            val volumeName = target.identity.volumeName
            if (volumeName !in mounted) {
                offline.add(target.identity)
                continue
            }
            val liveVolumeVersion =
                if (versionByVolume.containsKey(volumeName)) {
                    versionByVolume[volumeName]
                } else {
                    reader.mediaStoreVersion(volumeName).also { versionByVolume[volumeName] = it }
                }
            if (expectedVersion != null) {
                if (liveVolumeVersion == null) {
                    missingEvidence.add(target.identity)
                    continue
                }
                if (liveVolumeVersion != expectedVersion) {
                    drifted.add(target.identity)
                    continue
                }
            }
            toQueryByVolume.getOrPut(volumeName) { mutableListOf() }.add(target)
        }

        for ((volumeName, volumeTargets) in toQueryByVolume) {
            val liveById =
                try {
                    reader.fetchAssetsByIdsCancellable(
                        volumeName = volumeName,
                        mediaStoreIds = volumeTargets.map { it.identity.mediaStoreId },
                        includeTrashed = true,
                        includePending = true,
                    )
                } catch (_: DeviceMediaException.VolumeOffline) {
                    mounted.remove(volumeName)
                    offline.addAll(volumeTargets.map { it.identity })
                    continue
                }
            for (target in volumeTargets) {
                val expectedVersion = target.expectedVolumeVersion?.takeIf { it.isNotBlank() }
                val live = liveById[target.identity.mediaStoreId]
                when {
                    live == null -> missing.add(target.identity)
                    expectedVersion != null && live.identity.mediaStoreVersion == null ->
                        missingEvidence.add(target.identity)

                    expectedVersion != null && live.identity.mediaStoreVersion != expectedVersion ->
                        drifted.add(target.identity)

                    live.identity.generationAdded != target.identity.generationAdded ->
                        drifted.add(target.identity)

                    live.status == DeviceAssetStatus.PENDING ||
                        live.status == DeviceAssetStatus.UNKNOWN -> drifted.add(target.identity)

                    hasDrifted(live, target) -> drifted.add(target.identity)
                    else -> eligibleOut.add(target to live.contentUri)
                }
            }
        }
    }

    private fun hasDrifted(live: DeviceAsset, target: MutationTarget): Boolean {
        val expectedType = target.expectedMediaType
        if (expectedType != null && live.mediaType != expectedType) return true
        val expectedGen = target.expectedGenerationModified
        if (expectedGen != null && live.generationModified != expectedGen) return true
        val expectedSize = target.expectedSizeBytes
        if (expectedSize != null && live.sizeBytes != expectedSize) return true
        val expectedMod = target.expectedDateModifiedSeconds
        if (expectedMod != null && live.dateModifiedSeconds != expectedMod) return true
        return false
    }

    /** O(1)-sliced immutable view so multi-batch loops deduplicate targets once. */
    private class DeduplicatedTargetSlice(
        private val backing: List<MutationTarget>,
        private val startIndex: Int,
    ) : AbstractList<MutationTarget>(), RandomAccess {
        override val size: Int
            get() = backing.size - startIndex

        override fun get(index: Int): MutationTarget {
            if (index < 0 || index >= size) {
                throw IndexOutOfBoundsException("Index $index out of bounds for length $size")
            }
            return backing[startIndex + index]
        }

        fun tailFrom(relativeOffset: Int): List<MutationTarget> {
            val nextStart = startIndex + relativeOffset
            return if (nextStart >= backing.size) {
                emptyList()
            } else {
                DeduplicatedTargetSlice(backing, nextStart)
            }
        }
    }

    public companion object {
        public const val IS_FREE_UP_SPACE_ENABLED: Boolean = false
        /** Below Android 16's 2,000-URI MediaStore cap. */
        public const val MAX_MEDIA_STORE_BATCH_SIZE: Int = 1_900
        private const val ID_QUERY_CHUNK_SIZE: Int = 500
    }
}
