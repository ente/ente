package io.ente.devicemedia

import android.content.Context
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers

public class DeviceMediaLibrary(
    context: Context,
    stagingConfiguration: StagingConfiguration = StagingConfiguration(),
    maxConcurrentThumbnailDecodes: Int = 4,
    maxConcurrentAIThumbnailDecodes: Int = 1,
    thumbnailMemoryCacheBytes: Int = 64 * 1024 * 1024,
    ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val appContext: Context = context.applicationContext

    public val permissions: MediaPermissionManager = MediaPermissionManager(appContext)
    public val reader: MediaLibraryReader =
        MediaLibraryReader(appContext, permissions, ioDispatcher)
    public val scanner: MediaScanner = MediaScanner(appContext, reader, permissions, ioDispatcher)
    public val observer: MediaLibraryObserver =
        MediaLibraryObserver(appContext, permissions, ioDispatcher)
    public val staging: StagingArea =
        StagingArea.sharedOwner(appContext, stagingConfiguration, ioDispatcher)
    public val acquisition: MediaAcquisition =
        MediaAcquisition(
            context = appContext,
            staging = staging,
            reader = reader,
            permissions = permissions,
            ioDispatcher = ioDispatcher,
        )
    public val thumbnails: ThumbnailLoader =
        ThumbnailLoader(
            context = appContext,
            maxConcurrentDecodes = maxConcurrentThumbnailDecodes,
            maxConcurrentAIDecodes = maxConcurrentAIThumbnailDecodes,
            memoryCacheBytes = thumbnailMemoryCacheBytes,
            permissions = permissions,
            ioDispatcher = ioDispatcher,
            reader = reader,
        )
    public val mutations: MediaMutations =
        MediaMutations(appContext, reader, permissions, ioDispatcher)

    public fun refreshOnForegroundResume(): AccessStateSnapshot =
        permissions.refreshOnForegroundResume()

    public fun retireScope(scope: AccessScopeId) {
        acquisition.retireScope(scope)
    }

    public fun cancelBackgroundWork() {
        acquisition.cancelBackgroundWork()
    }

    public fun clearCaches() {
        thumbnails.clearMemoryCache()
    }
}
