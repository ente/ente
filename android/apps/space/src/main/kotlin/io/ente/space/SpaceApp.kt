package io.ente.space

import android.app.Application
import android.content.Intent
import io.ente.space.bindings.spaceLimits

internal val limits by lazy { spaceLimits() }

private const val ServerExtra = "server"

class SpaceApp : Application() {
    private val debug by lazy { getSharedPreferences("debug", MODE_PRIVATE) }
    internal val server by lazy {
        if (BuildConfig.DEBUG) debug.getString(ServerExtra, null) else null
    }
    val model by lazy { SpaceModel(savedWidget(), ::saveWidget) }
    val pictures by lazy { Pictures(model) }
    private val widget by lazy { WidgetSync(this, pictures) }
    internal val push by lazy { SpacePushController(this, createPushTransport(this)) }
    val account by lazy { SpaceAccount(this, server, model, pictures, widget) }
    private val preferences by lazy { getSharedPreferences("widget", MODE_PRIVATE) }
    internal val hasWidgetFriends
        get() = savedWidget().isNotEmpty()

    override fun onCreate() {
        super.onCreate()
        // Both bindings share libspace.so; Accounts reads this before loading.
        System.setProperty("uniffi.component.accounts.libraryOverride", "space")
    }

    internal fun rememberDebug(intent: Intent) {
        if (!BuildConfig.DEBUG) return
        debug
            .edit()
            .apply {
                if (intent.hasExtra(ServerExtra)) {
                    putString(ServerExtra, intent.getStringExtra(ServerExtra))
                }
            }
            .apply()
    }

    private fun savedWidget() = preferences.getStringSet("friends", null)?.toSet().orEmpty()

    private fun saveWidget(ids: Set<String>) {
        preferences.edit().putStringSet("friends", ids).apply()
        WidgetRefresh.keep(this)
    }
}
