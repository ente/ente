package io.ente.photos.lab

import android.app.Application
import io.ente.accounts.LoginStore

class PhotosLab : Application() {
    internal var testServer: String? = null
    val clientPackage = "io.ente.photos"
    val accounts by lazy {
        // TODO: Switch to a dedicated Photos Lab callback once Accounts web accepts it.
        LoginStore(this, clientPackage, BuildConfig.VERSION_NAME, "ente-cli://passkey")
    }
}
