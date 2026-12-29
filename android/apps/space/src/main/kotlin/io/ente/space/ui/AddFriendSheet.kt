package io.ente.space.ui

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.InputField
import io.ente.components.InputState
import io.ente.components.ModalSheet
import io.ente.space.SpaceModel
import io.ente.space.Strings
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.sanitizeUsername
import io.ente.space.explanationText
import kotlinx.coroutines.launch

@Composable
fun AddFriendSheet(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val view = LocalView.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val me = model.me.username
    var username by rememberSaveable { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val ready = username.isNotEmpty() && !sending

    ModalSheet(
        title = Strings.addFriend,
        dismissed = { nav.addingFriend = false },
    ) { leave ->
        fun send() {
            sending = true
            failure = null
            scope.launch {
                try {
                    val waiting = model.addFriend(username)
                    view.success()
                    leave {
                        nav.say(
                            if (waiting) Strings.addFriendSent(username)
                            else Strings.addFriendDone(username),
                            Ink.leaf,
                        )
                    }
                } catch (error: SpaceException) {
                    view.warning()
                    failure =
                        when (error) {
                            is SpaceException.NotFound,
                            is SpaceException.UsernameInvalid -> Strings.addFriendUnknown
                            is SpaceException.SelfFriend -> Strings.addFriendSelf
                            is SpaceException.FriendLimit -> Strings.addFriendLimit
                            is SpaceException.FriendNotReady -> Strings.friendsNotReady(username)
                            is SpaceException.SignedOut,
                            is SpaceException.Unreadable,
                            is SpaceException.Locked,
                            is SpaceException.UsernameTaken,
                            is SpaceException.UsernameReserved,
                            is SpaceException.SpaceExists,
                            is SpaceException.PostLimit,
                            is SpaceException.Network,
                            is SpaceException.Invalid,
                            is SpaceException.Failed -> error.explanationText()
                        }
                }
                sending = false
            }
        }

        Column(verticalArrangement = Arrangement.spacedBy(Gap.lg)) {
            InputField(
                value = username,
                onValueChange = {
                    username = sanitizeUsername(it)
                    failure = null
                },
                placeholder = Strings.profileUsernameHint,
                message = failure,
                state = if (failure == null) InputState.Normal else InputState.Error,
                enabled = !sending,
                keyboardOptions = UsernameKeyboard,
                keyboardActions = KeyboardActions(onAny = { if (ready) send() }),
                leading = { Text("@") },
            )
            ActionButton(
                Strings.addFriendSend,
                onClick = ::send,
                enabled = ready,
                loading = sending,
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(Gap.md),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    Strings.addFriendMe(me),
                    modifier = Modifier.weight(1f),
                    style = SpaceType.label,
                    color = Ink.dust,
                )
                ActionButton(
                    Strings.addFriendCopy,
                    onClick = {
                        context
                            .getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText(me, me))
                        nav.say(Strings.addFriendCopied)
                    },
                    variant = ActionVariant.Secondary,
                    size = ActionSize.Small,
                    density = ActionDensity.Compact,
                )
            }
        }
    }
}
