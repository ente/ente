package io.ente.photos.lab

import android.graphics.Bitmap
import android.util.Size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.ente.devicemedia.AccessStateSnapshot
import io.ente.devicemedia.DeviceAssetIdentity
import io.ente.devicemedia.DeviceMediaException
import io.ente.devicemedia.DeviceMediaLibrary
import io.ente.devicemedia.MediaAccessLevel
import io.ente.devicemedia.MediaChangeSignal
import io.ente.localmedia.bindings.AssetLocator
import io.ente.localmedia.bindings.DeviceAlbumSummary
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.TimelineCursor
import io.ente.localmedia.bindings.VisibleAsset
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal class LocalGalleryModel(
    val library: DeviceMediaLibrary,
    private val store: RustLocalGalleryStore,
) : ViewModel() {
    var active by mutableStateOf(false)
        private set

    var permissions by mutableStateOf(library.permissions.currentPermissions())
        private set

    var permissionPermanentlyDenied by mutableStateOf(false)
        private set

    var items by mutableStateOf<List<VisibleAsset>>(emptyList())
        private set

    var albums by mutableStateOf<List<DeviceAlbumSummary>>(emptyList())
        private set

    var nextCursor by mutableStateOf<TimelineCursor?>(null)
        private set

    var lastSync by mutableStateOf<AndroidSyncMetrics?>(null)
        private set

    var errorMessage by mutableStateOf<String?>(null)
        private set

    private val syncEngine =
        AndroidLocalGallerySync(store, library) {
            withContext(Dispatchers.Main.immediate) { clearGallery() }
        }
    private var lastVisibilityRevision = library.permissions.currentVisibilityRevision()
    private var activeGeneration = 0L
    private var sessionJob: Job? = null
    private var observerJob: Job? = null
    private var syncJob: Job? = null
    private var syncRequests: Channel<Unit>? = null
    private var pendingSweep = false
    private var pendingQuarantine = false

    fun start() {
        if (active) return
        val generation = ++activeGeneration
        val requests = Channel<Unit>(Channel.CONFLATED)
        syncRequests = requests
        active = true
        sessionJob = viewModelScope.launch {
            while (isActive) {
                requests.receive()
                val sweep = pendingSweep
                pendingSweep = false
                val job = launch { syncOnce(generation, sweep) }
                syncJob = job
                job.join()
                if (activeGeneration != generation) break
                syncJob = null
                val state = library.permissions.currentState()
                if (state.visibilityRevision != lastVisibilityRevision) {
                    onAccess(state, sweep = true)
                }
            }
        }
        onAccess(library.refreshOnForegroundResume(), sweep = true)
    }

    fun stop() {
        if (!active) return
        active = false
        activeGeneration += 1L
        observerJob?.cancel()
        observerJob = null
        sessionJob?.cancel()
        sessionJob = null
        syncJob = null
        syncRequests = null
        pendingSweep = false
    }

    fun onPermissionResult(grants: Map<String, Boolean>, canShowRationale: Boolean) {
        val state = library.permissions.markVisibilityChanged()
        if (state.permissions.hasAnyReadAccess) {
            permissionPermanentlyDenied = false
        } else if (grants.isNotEmpty()) {
            permissionPermanentlyDenied = !canShowRationale
        }
        onAccess(state, sweep = true)
    }

    private fun onAccess(state: AccessStateSnapshot, sweep: Boolean) {
        val next = state.permissions
        val narrowed =
            !next.hasAnyReadAccess ||
                (permissions.images != next.images && next.images == MediaAccessLevel.DENIED) ||
                (permissions.videos != next.videos && next.videos == MediaAccessLevel.DENIED) ||
                (next.isPartialAccess && state.visibilityRevision != lastVisibilityRevision)
        permissions = next
        if (next.hasAnyReadAccess) {
            permissionPermanentlyDenied = false
        }
        lastVisibilityRevision = state.visibilityRevision
        if (narrowed) {
            syncJob?.cancel()
            pendingQuarantine = true
            clearGallery()
            library.clearCaches()
        }
        if (!active) return
        ensureObserver(activeGeneration)
        syncNow(sweep)
    }

    private fun ensureObserver(generation: Long) {
        if (!active || !permissions.hasAnyReadAccess) {
            observerJob?.cancel()
            observerJob = null
            return
        }
        if (observerJob?.isActive == true) return
        observerJob = viewModelScope.launch {
            try {
                library.observer.changes().collect { signal ->
                    if (activeGeneration != generation) return@collect
                    onAccess(
                        library.permissions.currentState(),
                        sweep = signal.requiresIdentitySweep(),
                    )
                }
            } catch (_: DeviceMediaException.PermissionDenied) {
                if (activeGeneration == generation)
                    onAccess(library.permissions.currentState(), sweep = true)
            } catch (_: DeviceMediaException) {
                if (activeGeneration == generation)
                    errorMessage = Strings.somethingWentWrongPleaseTryAgain
            }
        }
    }

    private fun clearGallery() {
        items = emptyList()
        albums = emptyList()
        nextCursor = null
        errorMessage = null
    }

    fun syncNow(sweep: Boolean = true) {
        if (!active) return
        pendingSweep = pendingSweep || sweep
        syncRequests?.trySend(Unit)
    }

    private suspend fun syncOnce(generation: Long, sweep: Boolean) {
        val revision = lastVisibilityRevision
        nextCursor = null
        errorMessage = null
        try {
            if (pendingQuarantine) {
                syncEngine.notifyPermissionNarrowedOrRevoked()
                if (activeGeneration == generation && lastVisibilityRevision == revision) {
                    pendingQuarantine = false
                }
            }
            if (activeGeneration != generation || !permissions.hasAnyReadAccess) return
            val metrics = syncEngine.syncAllVolumes(runIdentitySweep = sweep)
            val (page, listedAlbums) =
                withContext(Dispatchers.IO) {
                    store.queryVisiblePage(null, null, 120u) to store.listAlbums(null)
                }
            if (
                activeGeneration != generation ||
                    library.permissions.currentVisibilityRevision() != revision
            ) {
                return
            }
            lastSync = metrics
            items = page.items
            nextCursor = page.nextCursor
            albums = listedAlbums
            if (metrics.hasPartialFailure) {
                pendingSweep = pendingSweep || sweep
                errorMessage = Strings.somethingWentWrongPleaseTryAgain
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: DeviceMediaException.PermissionDenied) {
            if (activeGeneration == generation) {
                val state = library.permissions.currentState()
                if (
                    !state.permissions.hasAnyReadAccess ||
                        state.visibilityRevision != lastVisibilityRevision
                ) {
                    onAccess(state, sweep = true)
                } else {
                    pendingSweep = pendingSweep || sweep
                    errorMessage = Strings.somethingWentWrongPleaseTryAgain
                }
            }
        } catch (_: Exception) {
            if (activeGeneration == generation) {
                pendingSweep = pendingSweep || sweep
                errorMessage = Strings.somethingWentWrongPleaseTryAgain
            }
        }
    }

    suspend fun loadMore(cursor: TimelineCursor) {
        if (!active) return
        val generation = activeGeneration
        val revision = lastVisibilityRevision
        try {
            val page = withContext(Dispatchers.IO) { store.queryVisiblePage(null, cursor, 120u) }
            if (activeGeneration != generation || nextCursor != cursor) return
            val state = library.permissions.currentState()
            if (state.visibilityRevision != revision) {
                onAccess(state, sweep = true)
                return
            }
            items = items + page.items
            nextCursor = page.nextCursor
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            if (activeGeneration == generation) {
                errorMessage = Strings.somethingWentWrongPleaseTryAgain
            }
        }
    }

    suspend fun loadVisibleThumbnail(asset: VisibleAsset): Bitmap? {
        if (!active) return null
        val identity = (asset.locator as? AssetLocator.MediaStore)?.identity ?: return null
        return withContext(Dispatchers.IO) {
            if (!store.checkAssetVisible(asset.sourceId, asset.visibilityEpoch)) {
                return@withContext null
            }
            val version =
                store.scopeState(asset.scopeKey)?.mediaStoreVersion ?: return@withContext null
            val deviceIdentity =
                DeviceAssetIdentity(
                    volumeName = identity.volumeName,
                    mediaStoreId = identity.mediaStoreId,
                    generationAdded = identity.generationAdded,
                    mediaStoreVersion = version,
                )
            try {
                val deviceAsset =
                    library.reader.fetchAsset(
                        deviceIdentity,
                        includeTrashed = false,
                        includePending = false,
                    ) ?: return@withContext null
                val bitmap = library.thumbnails.loadThumbnail(deviceAsset, Size(250, 250))
                bitmap.takeIf { store.checkAssetVisible(asset.sourceId, asset.visibilityEpoch) }
            } catch (_: DeviceMediaException) {
                null
            }
        }
    }
}

internal fun MediaChangeSignal.requiresIdentitySweep(): Boolean =
    requiresVolumeRefresh || isDeleteHint || (!isInsertHint && !isUpdateHint)
