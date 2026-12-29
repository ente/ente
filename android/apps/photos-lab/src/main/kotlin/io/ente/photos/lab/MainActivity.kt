package io.ente.photos.lab

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.core.view.WindowCompat
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.ente.components.EnteApp
import io.ente.components.EnteTheme
import io.ente.components.LocalEntePalette
import io.ente.components.ThemeMode

private const val AppearanceKey = "appearance"

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val app = application as PhotosLab
        val factory = viewModelFactory {
            initializer { AccountModel(app.accounts, app.testServer) }
            initializer { LocalGalleryModel(app.deviceMedia, app.localGallery) }
        }
        val preferences = getPreferences(MODE_PRIVATE)
        setContent {
            val model = viewModel<AccountModel>(factory = factory)
            val gallery = viewModel<LocalGalleryModel>(factory = factory)
            var theme by remember {
                val saved = preferences.getString(AppearanceKey, null)
                mutableStateOf(ThemeMode.entries.find { it.name == saved } ?: ThemeMode.System)
            }
            EnteTheme(app = EnteApp.Photos, mode = theme) {
                val palette = LocalEntePalette.current
                DisposableEffect(palette.isDark) {
                    val bars = WindowCompat.getInsetsController(window, window.decorView)
                    bars.isAppearanceLightStatusBars = !palette.isDark
                    bars.isAppearanceLightNavigationBars = !palette.isDark
                    onDispose {}
                }
                Surface(Modifier.fillMaxSize(), color = palette.background) {
                    AccountRoot(model, gallery, theme) {
                        preferences.edit().putString(AppearanceKey, it.name).apply()
                        theme = it
                    }
                }
            }
        }
    }
}
