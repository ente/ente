package io.ente.photos.lab

import android.app.Application
import io.ente.accounts.LoginStore
import io.ente.devicemedia.DeviceMediaLibrary
import io.ente.photos.lab.bindings.installAbortPanicHook

class PhotosLab : Application() {
    internal var testServer: String? = null
    val clientPackage = "io.ente.photos"
    val accounts by lazy {
        // TODO: Switch to a dedicated Photos Lab callback once Accounts web accepts it.
        LoginStore(this, clientPackage, BuildConfig.VERSION_NAME, "ente-cli://passkey")
    }
    val deviceMedia by lazy { DeviceMediaLibrary(this) }
    val localGallery by lazy { LocalGalleryRoots.openLocalGalleryStore(this) }

    override fun onCreate() {
        super.onCreate()
        System.setProperty("uniffi.component.accounts.libraryOverride", "photos_lab_unstable")
        System.setProperty(
            "uniffi.component.local_media_unstable.libraryOverride",
            "photos_lab_unstable",
        )
        installAbortPanicHook()
    }
}
