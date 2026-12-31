package io.ente.photos.lab.gallery

import android.app.Application
import android.app.PendingIntent
import android.graphics.ImageDecoder
import android.graphics.drawable.Drawable
import android.provider.MediaStore
import android.util.Log
import android.util.Size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.ente.devicemedia.AccessStateSnapshot
import io.ente.devicemedia.DeviceMediaException
import io.ente.devicemedia.DeviceMediaLibrary
import io.ente.devicemedia.MediaChangeSignal
import io.ente.devicemedia.MediaMutationAction
import io.ente.devicemedia.MutationTarget
import io.ente.devicemedia.PreparedMediaMutation
import io.ente.localmedia.bindings.DeviceAlbumSummary
import io.ente.localmedia.bindings.LocalStoreException
import io.ente.localmedia.bindings.RustLocalGalleryStore
import io.ente.localmedia.bindings.VisibleAsset
import io.ente.photos.lab.AndroidLocalGallerySync
import io.ente.photos.lab.Strings
import java.io.IOException
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

private const val CameraFolder = "DCIM/Camera/"

internal data class DecodedPicture(val drawable: Drawable, val canSharpen: Boolean)

internal sealed interface MediaLoad<out T> {
    data class Loaded<T>(val value: T) : MediaLoad<T>

    data object Unavailable : MediaLoad<Nothing>

    data object Failed : MediaLoad<Nothing>
}

internal class LocalGalleryModel(
    private val app: Application,
    private val library: DeviceMediaLibrary,
    private val store: RustLocalGalleryStore,
) : ViewModel() {
    var permissions by mutableStateOf(library.permissions.currentPermissions())
        private set

    /**
     * Null while nothing may be shown: before the first load and after access narrows or logout.
     */
    var timeline by mutableStateOf<Timeline?>(null)
        private set

    var albums by mutableStateOf<List<Album>>(emptyList())
        private set

    var kinds by mutableStateOf<List<Album>>(emptyList())
        private set

    var openAlbum by mutableStateOf<Album?>(null)
        private set

    var openTimeline by mutableStateOf<Timeline?>(null)
        private set

    var refreshing by mutableStateOf(true)
        private set

    var scannedSoFar by mutableStateOf<Int?>(null)
        private set

    var failed by mutableStateOf(false)
        private set

    var today: LocalDate by mutableStateOf(LocalDate.now())
        private set

    private val fence = VisibilityFence()
    private val syncEngine =
        AndroidLocalGallerySync(
            store = store,
            library = library,
            onVisibilityInvalidated = ::onSyncVisibilityInvalidated,
        )

    private val currentPictureGate = Semaphore(permits = 2)
    private val neighbourPictureGate = Semaphore(permits = 1)

    private var active = false
    private var activeGeneration = 0L
    private var lastAccess: AccessStateSnapshot? = null
    @Volatile private var loggedOut = false
    @Volatile private var pendingQuarantine = false
    private var snapshotVersion: Long? = null
    private var pendingSweep = false
    private var syncPending = false
    private var retriedStaleScan = false
    private var sessionJob: Job? = null
    private var observerJob: Job? = null
    private var syncJob: Job? = null
    private var loadJob: Job? = null
    private var openJob: Job? = null
    private var syncRequests: Channel<Unit>? = null
    private val tiles =
        GlideTiles(
            app = app,
            canDisplay = ::canDisplayThumbnail,
            isAssetVisible = ::isAssetVisible,
        )

    override fun onCleared() {
        stop()
        tiles.detach()
    }

    fun start() {
        if (active) return
        loggedOut = false
        active = true
        val generation = ++activeGeneration
        today = LocalDate.now()
        val zoneChanged = timeline?.zone?.equals(ZoneId.systemDefault()) == false
        val requests = Channel<Unit>(Channel.CONFLATED)
        syncRequests = requests
        sessionJob = viewModelScope.launch {
            while (isActive) {
                requests.receive()
                syncPending = false
                val sweep = pendingSweep
                pendingSweep = false
                refreshing = true
                val job = launch { syncOnce(generation, sweep) }
                syncJob = job
                job.join()
                if (activeGeneration != generation) break
                syncJob = null
                scannedSoFar = null
                val state = library.permissions.currentState()
                if (state.visibilityRevision != lastAccess?.visibilityRevision) {
                    onAccess(state, sweep = true)
                }
                if (!syncPending) {
                    refreshing = false
                } else {
                    delay(500)
                }
            }
        }
        onAccess(library.refreshOnForegroundResume(), sweep = true, forceReload = zoneChanged)
    }

    private fun stopSession() {
        active = false
        activeGeneration += 1L
        observerJob?.cancel()
        observerJob = null
        sessionJob?.cancel()
        sessionJob = null
        syncJob = null
        loadJob?.cancel()
        loadJob = null
        openJob?.cancel()
        openJob = null
        syncRequests = null
        pendingSweep = false
        syncPending = false
        retriedStaleScan = false
        scannedSoFar = null
    }

    fun stop() {
        if (!active) return
        stopSession()
        refreshing = false
        tiles.stopPreloading()
    }

    fun onLoggedOut() {
        loggedOut = true
        stopSession()
        pendingQuarantine = false
        lastAccess = null
        failed = false
        refreshing = true
        clearDisplayedState(cancelSync = false, clearAlbum = true)
    }

    fun onPermissionResult() {
        val state = library.permissions.markVisibilityChanged()
        onAccess(state, sweep = true)
    }

    fun retry() = syncNow(sweep = true)

    private fun onAccess(
        state: AccessStateSnapshot,
        sweep: Boolean,
        forceReload: Boolean = false,
    ) {
        if (loggedOut) return
        val narrowed = isAccessNarrowed(lastAccess, state)
        val starting = lastAccess == null
        permissions = state.permissions
        lastAccess = state
        if (narrowed) {
            pendingQuarantine = true
            clearDisplayedState(cancelSync = true, clearAlbum = !permissions.hasAnyReadAccess)
        } else if (active && permissions.hasAnyReadAccess) {
            if (starting || forceReload || (snapshotVersion == null && loadJob?.isActive != true)) {
                reload(activeGeneration, allowEmpty = false)
            } else {
                val pendingAlbum = openAlbum
                if (pendingAlbum != null && openTimeline == null) open(pendingAlbum)
            }
        }
        if (!active) return
        ensureObserver(activeGeneration)
        if (pendingQuarantine || permissions.hasAnyReadAccess) {
            syncNow(sweep)
        } else if (syncJob?.isActive != true && !syncPending) {
            refreshing = false
        }
    }

    private fun ensureObserver(generation: Long) {
        if (!active || loggedOut || !permissions.hasAnyReadAccess) {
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
                if (activeGeneration == generation) {
                    onAccess(library.permissions.currentState(), sweep = true)
                }
            } catch (error: DeviceMediaException) {
                if (activeGeneration == generation) fail("Observer failed", error)
            }
        }
    }

    private suspend fun onSyncVisibilityInvalidated() {
        fence.clear()
        withContext(Dispatchers.Main.immediate) {
            if (loggedOut) {
                clearDisplayedState(cancelSync = false, clearAlbum = true)
                return@withContext
            }
            val state = library.permissions.currentState()
            val accessChanged = state.visibilityRevision != lastAccess?.visibilityRevision
            permissions = state.permissions
            if (!permissions.hasAnyReadAccess) {
                observerJob?.cancel()
                observerJob = null
            }
            clearDisplayedState(
                cancelSync = accessChanged,
                clearAlbum = !permissions.hasAnyReadAccess,
            )
        }
    }

    private fun clearDisplayedState(cancelSync: Boolean, clearAlbum: Boolean) {
        fence.clear()
        if (cancelSync) syncJob?.cancel()
        loadJob?.cancel()
        loadJob = null
        openJob?.cancel()
        openJob = null
        tiles.clearMemory()
        timeline = null
        snapshotVersion = null
        openTimeline = null
        albums = emptyList()
        kinds = emptyList()
        scannedSoFar = null
        if (clearAlbum) openAlbum = null
        library.clearCaches()
    }

    private fun syncNow(sweep: Boolean) {
        if (!active || loggedOut) return
        pendingSweep = pendingSweep || sweep
        syncPending = true
        refreshing = true
        syncRequests?.trySend(Unit)
    }

    private suspend fun syncOnce(generation: Long, sweep: Boolean) = coroutineScope {
        val revision = lastAccess?.visibilityRevision
        val recovering = failed
        failed = false
        try {
            if (pendingQuarantine) {
                syncEngine.notifyPermissionNarrowedOrRevoked()
                if (activeGeneration != generation) return@coroutineScope
                if (
                    lastAccess?.visibilityRevision == revision &&
                        library.permissions.currentVisibilityRevision() == revision
                ) {
                    pendingQuarantine = false
                } else {
                    return@coroutineScope
                }
            }
            if (activeGeneration != generation || !permissions.hasAnyReadAccess) {
                return@coroutineScope
            }
            val scanned = MutableStateFlow(0)
            val progress = launch {
                var nextReload = 1
                scanned.collect { count ->
                    if (
                        activeGeneration != generation ||
                            pendingQuarantine ||
                            library.permissions.currentVisibilityRevision() != revision
                    ) {
                        return@collect
                    }
                    if (count >= nextReload) {
                        nextReload = count * 2
                        reload(generation, allowEmpty = false)
                    }
                    if (count > 0) scannedSoFar = count
                }
            }
            var sweepCompleted = false
            val metrics =
                try {
                    syncEngine
                        .syncAllVolumes(
                            runIdentitySweep = sweep,
                            onScanned = { scanned.value = it },
                        )
                        .also { sweepCompleted = true }
                } finally {
                    progress.cancel()
                    if (sweep && !sweepCompleted) pendingSweep = true
                }
            if (
                activeGeneration != generation ||
                    library.permissions.currentVisibilityRevision() != revision
            ) {
                return@coroutineScope
            }
            retriedStaleScan = false
            val changed = metrics.assetsUpserted > 0 || metrics.hardDeleted > 0L
            if (metrics.hasPartialFailure) {
                pendingSweep = pendingSweep || sweep
                failed = true
            }
            if (
                permissions.hasAnyReadAccess && (changed || recovering || metrics.hasPartialFailure)
            ) {
                reload(generation, allowEmpty = true)
            }
            loadJob?.join()
            if (
                activeGeneration == generation &&
                    permissions.hasAnyReadAccess &&
                    snapshotVersion != syncEngine.storeVersion
            ) {
                reload(generation, allowEmpty = true)
                loadJob?.join()
            }
            if (activeGeneration == generation && openTimeline?.photos?.isEmpty() == true) {
                closeAlbum()
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: LocalStoreException.StaleScan) {
            if (activeGeneration == generation) {
                val state = library.permissions.currentState()
                if (state.visibilityRevision != lastAccess?.visibilityRevision) {
                    onAccess(state, sweep = true)
                } else if (!retriedStaleScan) {
                    retriedStaleScan = true
                    syncNow(sweep = true)
                } else {
                    retriedStaleScan = false
                    pendingSweep = pendingSweep || sweep
                    fail("Sync stale", error)
                }
            }
        } catch (error: DeviceMediaException.PermissionDenied) {
            if (activeGeneration == generation) {
                val state = library.permissions.currentState()
                if (
                    !state.permissions.hasAnyReadAccess ||
                        state.visibilityRevision != lastAccess?.visibilityRevision
                ) {
                    onAccess(state, sweep = true)
                } else {
                    pendingSweep = pendingSweep || sweep
                    fail("Permission denied", error)
                }
            }
        } catch (error: Exception) {
            if (activeGeneration == generation) {
                pendingSweep = pendingSweep || sweep
                fail("Sync failed", error)
            }
        }
    }

    private data class LibrarySnapshot(
        val timeline: Timeline,
        val albums: List<Album>,
        val kinds: List<Album>,
        val openTimeline: Timeline?,
    )

    private fun reload(generation: Long, allowEmpty: Boolean) {
        snapshotVersion = null
        loadJob?.cancel()
        openJob?.cancel()
        val token = fence.beginTimelineLoad()
        val revision = lastAccess?.visibilityRevision
        val version = syncEngine.storeVersion
        loadJob = viewModelScope.launch {
            fun canPublish(): Boolean =
                !loggedOut &&
                    !pendingQuarantine &&
                    activeGeneration == generation &&
                    fence.canPublishTimeline(token) &&
                    library.permissions.currentVisibilityRevision() == revision

            if (!canPublish() || !permissions.hasAnyReadAccess) return@launch
            try {
                val loaded = loadTimeline(allowEmpty, ::canPublish) ?: return@launch
                val summaries =
                    if (loaded.photos.isEmpty()) emptyList()
                    else withContext(Dispatchers.IO) { store.listAlbums(null) }
                if (!canPublish()) return@launch
                val target = openAlbum
                val built = buildSnapshot(loaded, summaries, target)
                if (!canPublish()) return@launch
                publishSnapshot(built, target)
                snapshotVersion = version
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: LocalStoreException) {
                if (activeGeneration == generation) fail("Load failed", error)
            }
        }
    }

    private suspend fun loadTimeline(
        allowEmpty: Boolean,
        canPublish: () -> Boolean,
    ): Timeline? {
        suspend fun query(limit: UInt) =
            withContext(Dispatchers.IO) { store.queryVisiblePage(null, null, limit) }

        suspend fun build(items: List<VisibleAsset>) =
            withContext(Dispatchers.Default) { Timeline(items.map(VisibleAsset::toPhoto)) }

        if (timeline?.photos.isNullOrEmpty()) {
            val first = query(200u)
            if (!canPublish() || !allowEmpty && first.items.isEmpty()) return null
            val preview = build(first.items)
            if (!canPublish()) return null
            if (first.nextCursor == null) return preview
            timeline = preview
        }
        val all = query(UInt.MAX_VALUE)
        if (!canPublish()) return null
        return build(all.items).takeIf { canPublish() }
    }

    private suspend fun buildSnapshot(
        fullTimeline: Timeline,
        summaries: List<DeviceAlbumSummary>,
        target: Album?,
    ): LibrarySnapshot =
        withContext(Dispatchers.Default) {
            val photos = fullTimeline.photos
            val (listedAlbums, listedKinds) = buildAlbumsAndKinds(photos, summaries)
            val albumTimeline = target?.let { Timeline(filterPhotos(photos, it.filter)) }
            LibrarySnapshot(fullTimeline, listedAlbums, listedKinds, albumTimeline)
        }

    private fun publishSnapshot(snapshot: LibrarySnapshot, target: Album?) {
        timeline = snapshot.timeline
        albums = snapshot.albums
        kinds = snapshot.kinds
        val currentOpen = openAlbum
        if (currentOpen != null) {
            if (currentOpen == target) {
                openTimeline = snapshot.openTimeline
            } else {
                open(currentOpen)
            }
        }
    }

    fun open(album: Album) {
        openJob?.cancel()
        openAlbum = album
        openTimeline = null
        val photos = timeline?.photos ?: return
        val generation = activeGeneration
        val revision = lastAccess?.visibilityRevision
        val token = fence.beginAlbumLoad()
        openJob = viewModelScope.launch {
            if (loggedOut || pendingQuarantine || activeGeneration != generation) return@launch
            val built =
                withContext(Dispatchers.Default) { Timeline(filterPhotos(photos, album.filter)) }
            if (
                !loggedOut &&
                    !pendingQuarantine &&
                    activeGeneration == generation &&
                    fence.canPublishAlbum(token) &&
                    timeline?.photos === photos &&
                    openAlbum == album &&
                    library.permissions.currentVisibilityRevision() == revision
            ) {
                openTimeline = built
            }
        }
    }

    fun closeAlbum() {
        openJob?.cancel()
        openJob = null
        fence.cancelAlbumLoad()
        openAlbum = null
        openTimeline = null
    }

    /** The notice that offers to retry is on the home page, so nothing may cover it. */
    private fun fail(what: String, error: Exception) {
        Log.w("LocalGallery", what, error)
        failed = true
        closeAlbum()
    }

    private fun buildAlbumsAndKinds(
        photos: List<Photo>,
        summaries: List<DeviceAlbumSummary>,
    ): Pair<List<Album>, List<Album>> {
        val summaryByKey = summaries.associateBy { it.albumKey }
        val photoById = HashMap<Long, Photo>(photos.size)
        val albumCounts = LinkedHashMap<String, Int>()
        val albumFirst = LinkedHashMap<String, Photo>()
        val kindCounts = IntArray(MediaKind.entries.size)
        val kindCovers = arrayOfNulls<Photo>(MediaKind.entries.size)

        for (photo in photos) {
            photoById[photo.id] = photo
            val key = photo.albumKey
            if (key != null) {
                albumCounts[key] = (albumCounts[key] ?: 0) + 1
                albumFirst.putIfAbsent(key, photo)
            }
            for (kind in MediaKind.entries) {
                if (kind.matches(photo)) {
                    val ordinal = kind.ordinal
                    kindCounts[ordinal] += 1
                    if (kindCovers[ordinal] == null) kindCovers[ordinal] = photo
                }
            }
        }

        val albums =
            albumCounts.entries
                .map { (key, count) ->
                    val summary = summaryByKey[key]
                    val first = albumFirst.getValue(key)
                    val relativePath = summary?.relativePath ?: first.folder
                    val rawTitle =
                        summary?.title?.takeIf { it.isNotBlank() }
                            ?: relativePath?.trimEnd('/')?.substringAfterLast('/')?.takeIf {
                                it.isNotEmpty()
                            }
                            ?: Strings.phoneStorage
                    // Files outside any folder carry the volume's internal name.
                    val title =
                        if (rawTitle == MediaStore.VOLUME_EXTERNAL_PRIMARY) Strings.phoneStorage
                        else rawTitle
                    val cover = summary?.coverSourceId?.let(photoById::get) ?: first
                    (relativePath == CameraFolder) to
                        Album(TimelineFilter.Album(key), title, count, cover)
                }
                .sortedWith(
                    compareByDescending<Pair<Boolean, Album>> { it.first }
                        .thenByDescending { it.second.count }
                        .thenBy { it.second.title }
                )
                .map { it.second }

        val kinds = buildList {
            for (kind in MediaKind.entries) {
                val count = kindCounts[kind.ordinal]
                val cover = kindCovers[kind.ordinal]
                if (count > 0 && cover != null) {
                    add(Album(TimelineFilter.Kind(kind), Strings.mediaKind(kind), count, cover))
                }
            }
        }
        return albums to kinds
    }

    private fun filterPhotos(photos: List<Photo>, filter: TimelineFilter): List<Photo> =
        when (filter) {
            is TimelineFilter.Album -> photos.filter { it.albumKey == filter.key }
            is TimelineFilter.Kind -> photos.filter { filter.kind.matches(it) }
        }

    fun canDisplayThumbnail(photo: Photo): Boolean =
        !loggedOut && !pendingQuarantine && permissions.canRead(photo.mediaType)

    fun createTile(photo: Photo, side: Int, allowSharp: Boolean = true): GlideTiles.Tile =
        tiles.createTile(photo, side, allowSharp)

    fun createPoster(photo: Photo, tileSide: Int): GlideTiles.Poster =
        tiles.createPoster(photo, tileSide)

    fun cachedThumbnailSize(photo: Photo, tileSide: Int): PixelSize? =
        tiles.cachedThumbnailSize(photo, tileSide)

    fun preload(photos: List<Photo>) = tiles.preload(photos)

    fun stopPreloading() = tiles.stopPreloading()

    suspend fun thumbnail(photo: Photo, side: Int): MediaLoad<ImageBitmap> {
        val token = fence.captureClear()
        if (!canDisplayThumbnail(photo)) return MediaLoad.Unavailable
        val bitmap =
            try {
                library.thumbnails.loadThumbnail(
                    photo.identity,
                    photo.mediaType,
                    photo.revision,
                    Size(side, side),
                )
            } catch (_: DeviceMediaException.NotVisible) {
                syncNow(sweep = true)
                return MediaLoad.Unavailable
            } catch (_: DeviceMediaException.AssetModifiedDuringRead) {
                return MediaLoad.Unavailable
            } catch (_: DeviceMediaException.PermissionDenied) {
                return MediaLoad.Unavailable
            } catch (_: DeviceMediaException) {
                return MediaLoad.Failed
            }
        if (!fence.isCurrent(token) || !isVisible(photo) || !fence.isCurrent(token)) {
            return MediaLoad.Unavailable
        }
        return MediaLoad.Loaded(bitmap.asImageBitmap())
    }

    suspend fun picture(
        photo: Photo,
        screenLongEdge: Int,
        sharpest: Boolean,
        priority: Boolean,
    ): MediaLoad<DecodedPicture> {
        val token = fence.captureClear()
        if (!canDisplayThumbnail(photo)) return MediaLoad.Unavailable
        val gate = if (priority) currentPictureGate else neighbourPictureGate
        val decoded = gate.withPermit {
            currentCoroutineContext().ensureActive()
            if (!fence.isCurrent(token) || !canDisplayThumbnail(photo)) {
                return@withPermit MediaLoad.Unavailable
            }
            decodePicture(photo, screenLongEdge, sharpest)
        }
        if (!fence.isCurrent(token) || !isVisible(photo) || !fence.isCurrent(token)) {
            return MediaLoad.Unavailable
        }
        return decoded
    }

    private suspend fun decodePicture(
        photo: Photo,
        screenLongEdge: Int,
        sharpest: Boolean,
    ): MediaLoad<DecodedPicture> =
        withContext(Dispatchers.IO) {
            val job = coroutineContext.job
            try {
                var canSharpen = false
                val source = ImageDecoder.createSource(app.contentResolver, photo.uri)
                val drawable =
                    ImageDecoder.decodeDrawable(source) { decoder, info, _ ->
                        if (!job.isActive) {
                            throw CancellationException("Picture decode cancelled")
                        }
                        val sourceWidth = info.size.width
                        val sourceHeight = info.size.height
                        val isAnimated = info.isAnimated
                        if (sourceWidth > 0 && sourceHeight > 0) {
                            val target =
                                if (isAnimated || !sharpest) {
                                    PhotoSize.openedTarget(
                                        sourceWidth,
                                        sourceHeight,
                                        screenLongEdge,
                                    )
                                } else {
                                    PhotoSize.sharpestTarget(sourceWidth, sourceHeight)
                                }
                            if (target.width < sourceWidth || target.height < sourceHeight) {
                                decoder.setTargetSize(target.width, target.height)
                            }
                            canSharpen =
                                PhotoSize.canSharpen(
                                    sourceWidth = sourceWidth,
                                    sourceHeight = sourceHeight,
                                    decodedWidth = target.width,
                                    decodedHeight = target.height,
                                    isAnimated = isAnimated,
                                )
                        }
                    }
                MediaLoad.Loaded(DecodedPicture(drawable = drawable, canSharpen = canSharpen))
            } catch (_: SecurityException) {
                MediaLoad.Failed
            } catch (_: IOException) {
                MediaLoad.Failed
            } catch (_: IllegalArgumentException) {
                MediaLoad.Failed
            } catch (_: UnsupportedOperationException) {
                MediaLoad.Failed
            }
        }

    suspend fun isPhotoVisible(photo: Photo): Boolean {
        val token = fence.captureClear()
        if (!canDisplayThumbnail(photo)) return false
        return isVisible(photo) && fence.isCurrent(token)
    }

    private suspend fun isVisible(photo: Photo): Boolean =
        withContext(Dispatchers.IO) { isAssetVisible(photo.id, photo.visibilityEpoch) }

    private fun isAssetVisible(sourceId: Long, visibilityEpoch: Long): Boolean {
        if (loggedOut || pendingQuarantine) return false
        return try {
            store.checkAssetVisible(sourceId, visibilityEpoch)
        } catch (_: LocalStoreException) {
            false
        }
    }

    suspend fun confirmation(action: MediaMutationAction, photo: Photo): PendingIntent? =
        try {
            val prepared =
                library.mutations.prepareMutation(
                    action,
                    listOf(MutationTarget(photo.identity, photo.mediaType)),
                )
            (prepared as? PreparedMediaMutation.RequiresUserConfirmation)?.pendingIntent
        } catch (error: DeviceMediaException) {
            Log.w("LocalGallery", "Mutation failed", error)
            null
        }
}

internal fun MediaChangeSignal.requiresIdentitySweep(): Boolean =
    requiresVolumeRefresh || isDeleteHint || (!isInsertHint && !isUpdateHint)
