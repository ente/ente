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
    var permissions by mutableStateOf(library.permissions.currentPermissions())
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
    private var syncJob: Job? = null
    private val syncRequests = Channel<Unit>(Channel.CONFLATED)
    private var pendingSweep = false
    private var pendingQuarantine = false

    init {
        viewModelScope.launch {
            while (isActive) {
                syncRequests.receive()
                val sweep = pendingSweep
                pendingSweep = false
                val job = launch { syncOnce(sweep) }
                syncJob = job
                job.join()
                syncJob = null
                val state = library.permissions.currentState()
                if (state.visibilityRevision != lastVisibilityRevision) {
                    onAccess(state, sweep = true)
                }
            }
        }
        viewModelScope.launch {
            library.observer.changes().collect { signal ->
                onAccess(
                    library.permissions.currentState(),
                    sweep = signal.isDeleteHint || signal.requiresVolumeRefresh,
                )
            }
        }
    }

    fun onForegroundResume() = onAccess(library.refreshOnForegroundResume(), sweep = true)

    fun onPermissionResult() = onAccess(library.permissions.markVisibilityChanged(), sweep = true)

    private fun onAccess(state: AccessStateSnapshot, sweep: Boolean) {
        val next = state.permissions
        val narrowed =
            !next.hasAnyReadAccess ||
                (permissions.images != next.images && next.images == MediaAccessLevel.DENIED) ||
                (permissions.videos != next.videos && next.videos == MediaAccessLevel.DENIED) ||
                (next.isPartialAccess && state.visibilityRevision != lastVisibilityRevision)
        permissions = next
        lastVisibilityRevision = state.visibilityRevision
        if (narrowed) {
            syncJob?.cancel()
            pendingQuarantine = true
            clearGallery()
            library.clearCaches()
        }
        syncNow(sweep)
    }

    private fun clearGallery() {
        items = emptyList()
        albums = emptyList()
        nextCursor = null
    }

    fun syncNow(sweep: Boolean = true) {
        pendingSweep = pendingSweep || sweep
        syncRequests.trySend(Unit)
    }

    private suspend fun syncOnce(sweep: Boolean) {
        val revision = lastVisibilityRevision
        nextCursor = null
        errorMessage = null
        try {
            if (pendingQuarantine) {
                syncEngine.notifyPermissionNarrowedOrRevoked()
                pendingQuarantine = false
            }
            if (!permissions.hasAnyReadAccess) return
            val metrics = syncEngine.syncAllVolumes(runIdentitySweep = sweep)
            val (page, listedAlbums) =
                withContext(Dispatchers.IO) {
                    store.queryVisiblePage(null, null, 120u) to store.listAlbums(null)
                }
            if (library.permissions.currentVisibilityRevision() != revision) return
            lastSync = metrics
            items = page.items
            nextCursor = page.nextCursor
            albums = listedAlbums
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            pendingSweep = pendingSweep || sweep
            errorMessage = error.message ?: error.javaClass.simpleName
        }
    }

    suspend fun loadMore(cursor: TimelineCursor) {
        try {
            val page = withContext(Dispatchers.IO) { store.queryVisiblePage(null, cursor, 120u) }
            if (nextCursor != cursor) return
            val state = library.permissions.currentState()
            if (state.visibilityRevision != lastVisibilityRevision) {
                onAccess(state, sweep = true)
                return
            }
            items = items + page.items
            nextCursor = page.nextCursor
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            errorMessage = error.message ?: error.javaClass.simpleName
        }
    }

    suspend fun loadVisibleThumbnail(asset: VisibleAsset): Bitmap? {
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
