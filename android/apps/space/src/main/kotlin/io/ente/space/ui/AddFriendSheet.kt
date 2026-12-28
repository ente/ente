package io.ente.space.ui

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import io.ente.components.ModalSheet
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.sanitizeUsername
import io.ente.space.explanationText
import kotlinx.coroutines.launch

@Composable
fun AddFriendSheet(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }
    val me = model.me.username
    var username by rememberSaveable { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val ready = username.isNotEmpty() && !sending

    ModalSheet(
        title = stringResource(R.string.add_friend),
        dismissed = { nav.addingFriend = false },
    ) { leave ->
        fun send() {
            sending = true
            failure = null
            scope.launch {
                try {
                    val waiting = model.addFriend(username)
                    haptics.success()
                    leave {
                        nav.say(
                            if (waiting) R.string.add_friend_sent else R.string.add_friend_done,
                            Ink.leaf,
                            name = username,
                        )
                    }
                } catch (error: SpaceException) {
                    haptics.warning()
                    failure =
                        when (error) {
                            is SpaceException.NotFound,
                            is SpaceException.UsernameInvalid ->
                                context.getString(R.string.add_friend_unknown)
                            is SpaceException.SelfFriend ->
                                context.getString(R.string.add_friend_self)
                            is SpaceException.FriendLimit ->
                                context.getString(R.string.add_friend_limit)
                            is SpaceException.FriendNotReady ->
                                context.getString(R.string.friends_not_ready, username)
                            else -> error.explanationText()
                        }
                }
                sending = false
            }
        }

        LaunchedEffect(Unit) { focus.requestFocus() }

        Column(verticalArrangement = Arrangement.spacedBy(Gap.lg)) {
            Text(
                stringResource(R.string.add_friend_hint),
                style = SpaceType.label,
                color = Ink.dust,
            )
            Column(verticalArrangement = Arrangement.spacedBy(Gap.sm)) {
                ProfileField(
                    username,
                    {
                        username = sanitizeUsername(it)
                        failure = null
                    },
                    stringResource(R.string.profile_username_hint),
                    prefix = "@",
                    keyboard = UsernameKeyboard,
                    onDone = { if (ready) send() },
                    focus = focus,
                )
                failure?.let {
                    Text(
                        it,
                        Modifier.padding(start = Gap.xs),
                        style = SpaceType.small,
                        color = Ink.ember,
                    )
                }
            }
            SpaceButton(
                stringResource(R.string.add_friend_send),
                onClick = ::send,
                modifier = Modifier.fillMaxWidth(),
                enabled = ready,
                busy = sending,
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(Gap.md),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.add_friend_me, me),
                    modifier = Modifier.weight(1f),
                    style = SpaceType.label,
                    color = Ink.dust,
                )
                TextAction(
                    stringResource(R.string.add_friend_copy),
                    {
                        context
                            .getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText(me, me))
                        nav.say(R.string.add_friend_copied)
                    },
                )
            }
        }
    }
}
