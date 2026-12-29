package io.ente.space.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
import io.ente.space.Stage
import io.ente.space.Strings
import kotlinx.coroutines.delay

@Composable
fun WelcomeScreen(account: SpaceAccount) {
    Column(
        Modifier.fillMaxSize()
            .background(Ink.canvas)
            .safeDrawingPadding()
            .padding(SpaceMetrics.margin),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Gap.md),
    ) {
        Spacer(Modifier.weight(1f))
        Image(painterResource(R.drawable.space_icon), null, Modifier.size(96.dp))
        Text(
            Strings.onboardingWelcomeTitle,
            style = SpaceType.title,
            color = Ink.paper,
            textAlign = TextAlign.Center,
        )
        Text(
            Strings.onboardingWelcomePhotos,
            style = SpaceType.name,
            color = Ink.dust,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.weight(1f))
        ActionButton(Strings.onboardingSignUp, account::signUp)
        ActionButton(
            Strings.onboardingSignIn,
            account::signIn,
            variant = ActionVariant.Secondary,
        )
        account.server?.let { Text(it, style = SpaceType.small, color = Ink.dust) }
    }
}

@Composable
fun SettingUpScreen() {
    GateMessage(Strings.setupTitle, Strings.setupNote) {
        CircularProgressIndicator(color = Ink.paper)
    }
}

@Composable
fun OpeningScreen(model: SpaceModel, account: SpaceAccount) {
    if (model.opening == Load.Failed) {
        GateMessage(Strings.openingFailed) {
            GateActions(Strings.commonTryAgain, model::open, account::logOut)
        }
    } else {
        var waiting by remember { mutableStateOf(false) }
        LaunchedEffect(Unit) {
            delay(300)
            waiting = true
        }
        if (waiting) {
            GateMessage(Strings.openingTitle) { CircularProgressIndicator(color = Ink.paper) }
        }
    }
}

@Composable
fun SignInAgainScreen(account: SpaceAccount) {
    GateMessage(
        Strings.signInAgainTitle,
        Strings.signInAgainNote(account.email.orEmpty()),
    ) {
        GateActions(
            Strings.signInAgainTitle,
            account::signInAgain,
            account::logOut,
        )
    }
}

@Composable
fun FailedScreen(stage: Stage.Failed, account: SpaceAccount) {
    GateMessage(Strings.setupFailed, stage.message) {
        GateActions(
            Strings.commonTryAgain,
            stage.retry,
            if (account.email == null) null else account::logOut,
        )
    }
}

@Composable
private fun GateMessage(title: String, note: String? = null, content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxSize()
            .background(Ink.canvas)
            .safeDrawingPadding()
            .padding(SpaceMetrics.margin),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Gap.xl, Alignment.CenterVertically),
    ) {
        Text(
            title,
            Modifier.semantics { heading() },
            style = SpaceType.title,
            textAlign = TextAlign.Center,
        )
        if (note != null) {
            Text(note, style = SpaceType.label, color = Ink.dust, textAlign = TextAlign.Center)
        }
        content()
    }
}

@Composable
private fun GateActions(action: String, onAction: () -> Unit, onLogOut: (() -> Unit)?) {
    var leaving by remember { mutableStateOf(false) }
    ActionButton(action, onAction)
    if (onLogOut != null) {
        ActionButton(
            Strings.profileLogOut,
            { leaving = true },
            variant = ActionVariant.Link,
            size = ActionSize.Small,
            density = ActionDensity.Compact,
        )
        if (leaving) {
            ConfirmDialog(
                Strings.profileLogOutTitle,
                Strings.profileLogOutBody,
                Strings.profileLogOut,
                { leaving = false },
                variant = ActionVariant.Critical,
                confirm = onLogOut,
            )
        }
    }
}
