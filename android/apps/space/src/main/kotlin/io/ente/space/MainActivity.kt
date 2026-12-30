package io.ente.space

import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import io.ente.space.ui.SpaceRoot

class MainActivity : ComponentActivity() {
    private val app
        get() = application as SpaceApp

    private val model
        get() = app.model

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
        )
        app.rememberDebug(intent)
        if (savedInstanceState == null) handleIntent(intent)
        setContent { SpaceRoot(app.account, model) }
    }

    override fun onStart() {
        super.onStart()
        app.push.setForeground(true)
        app.push.onForeground()
        model.enterForeground()
    }

    override fun onStop() {
        if (!isChangingConfigurations) {
            app.push.setForeground(false)
            model.leaveForeground()
        }
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent) {
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        parsePushTapIntent(intent)?.let {
            model.openPush(it)
            return
        }
        val uri = intent.data ?: return
        if (intent.action != Intent.ACTION_VIEW || uri.scheme != "entespace") return
        when (uri.host) {
            "passkey" -> app.account.handlePasskeyReturn()
            "widget" -> {
                val path = uri.pathSegments
                when {
                    path == listOf("settings") -> model.openWidget(null)
                    path.size == 3 && path[0] == "post" ->
                        widgetTap(this, path[1], path[2])?.let(model::openWidget)
                }
            }
        }
    }
}
