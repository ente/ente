package io.ente.space.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import io.ente.space.Load
import io.ente.space.R
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
import io.ente.space.Stage
import kotlinx.coroutines.delay

private const val OpeningNote = 300L

@Composable
fun SettingUpScreen() {
    Message(stringResource(R.string.setup_title), stringResource(R.string.setup_note)) {
        WaitingSquiggle()
    }
}

@Composable
fun OpeningScreen(model: SpaceModel, account: SpaceAccount) {
    if (model.opening == Load.Failed) {
        Message(stringResource(R.string.opening_failed)) {
            Actions(stringResource(R.string.common_try_again), model::open, account::logOut)
        }
    } else {
        // Reading what was saved takes a moment too short to say anything about.
        var waiting by remember { mutableStateOf(false) }
        LaunchedEffect(Unit) {
            delay(OpeningNote)
            waiting = true
        }
        AnimatedVisibility(waiting, enter = fadeIn(SpaceMotion.fade())) {
            Message(stringResource(R.string.opening_title)) { WaitingSquiggle() }
        }
    }
}

@Composable
fun SignInAgainScreen(account: SpaceAccount) {
    Message(
        stringResource(R.string.account_again_title),
        stringResource(R.string.account_again_note, account.email.orEmpty()),
    ) {
        Actions(
            stringResource(R.string.account_again_title),
            account::signInAgain,
            account::logOut,
        )
    }
}

@Composable
fun FailedScreen(stage: Stage.Failed, account: SpaceAccount) {
    Message(stringResource(R.string.setup_failed), stringResource(stage.message)) {
        Actions(
            stringResource(R.string.common_try_again),
            stage.retry,
            if (account.email == null) null else account::logOut,
        )
    }
}

@Composable
private fun Message(title: String, note: String? = null, content: @Composable () -> Unit) {
    Column(
        Modifier.onboardingPage(),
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
private fun Actions(action: String, onAction: () -> Unit, onLogOut: (() -> Unit)?) {
    var leaving by remember { mutableStateOf(false) }
    SpaceButton(action, onAction, Modifier.fillMaxWidth())
    if (onLogOut != null) {
        TextAction(stringResource(R.string.profile_log_out), { leaving = true }, tint = Ink.dust)
        if (leaving) LogOutDialog(onLogOut) { leaving = false }
    }
}
