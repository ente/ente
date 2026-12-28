package io.ente.space.ui

import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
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
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import io.ente.space.R
import io.ente.space.SpaceModel
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.sanitizeUsername
import io.ente.space.explanation
import kotlinx.coroutines.launch

@Composable
fun BoxScope.AddFriendLayer(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    AnimatedVisibility(
        visible = nav.addingFriend,
        enter = fadeIn(SpaceMotion.fade()),
        exit = fadeOut(SpaceMotion.fade()),
    ) {
        Box(
            Modifier.fillMaxSize().background(Ink.scrim).clickable(
                interactionSource = null,
                indication = null,
            ) {
                nav.addingFriend = false
            }
        )
    }
    AnimatedVisibility(
        visible = nav.addingFriend,
        modifier = Modifier.align(Alignment.BottomCenter),
        enter = slideInVertically(SpaceMotion.settle()) { it },
        exit = slideOutVertically(SpaceMotion.settle()) { it },
    ) {
        AddFriendSheet(model)
    }
}

@Composable
private fun AddFriendSheet(model: SpaceModel) {
    val nav = LocalSpaceNav.current
    val haptics = LocalHaptics.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }
    val me = model.me.username

    var username by rememberSaveable { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<Int?>(null) }
    val ready = username.isNotEmpty() && !sending

    fun send() {
        sending = true
        failure = null
        scope.launch {
            try {
                val waiting = model.addFriend(username)
                haptics.success()
                nav.addingFriend = false
                nav.say(
                    if (waiting) R.string.add_friend_sent else R.string.add_friend_done,
                    Ink.leaf,
                    name = username,
                )
            } catch (error: SpaceException) {
                haptics.warning()
                failure = addFriendProblem(error)
            }
            sending = false
        }
    }

    LaunchedEffect(Unit) { focus.requestFocus() }

    Column(
        Modifier.fillMaxWidth()
            .background(
                Ink.raised,
                RoundedCornerShape(topStart = Corner.xl, topEnd = Corner.xl),
            )
            .pointerInput(Unit) {}
            .navigationBarsPadding()
            .imePadding()
            .padding(horizontal = SpaceMetrics.margin, vertical = Gap.xl),
        verticalArrangement = Arrangement.spacedBy(Gap.lg),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Gap.xs)) {
                Text(
                    stringResource(R.string.add_friend),
                    modifier = Modifier.semantics { heading() },
                    style = SpaceType.title,
                )
                Text(
                    stringResource(R.string.add_friend_hint),
                    style = SpaceType.label,
                    color = Ink.dust,
                )
            }
            SpaceIconButton(
                Icons.Rounded.Close,
                stringResource(R.string.compose_close),
                onClick = { nav.addingFriend = false },
            )
        }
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
                    stringResource(it, username),
                    modifier = Modifier.padding(start = Gap.xs),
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
                    clipboard.setText(AnnotatedString(me))
                    nav.say(R.string.add_friend_copied)
                },
            )
        }
    }
}

@StringRes
private fun addFriendProblem(error: SpaceException): Int =
    when (error) {
        is SpaceException.NotFound,
        is SpaceException.UsernameInvalid -> R.string.add_friend_unknown
        is SpaceException.SelfFriend -> R.string.add_friend_self
        is SpaceException.FriendLimit -> R.string.add_friend_limit
        is SpaceException.FriendNotReady -> R.string.friends_not_ready
        is SpaceException.SignedOut,
        is SpaceException.Unreadable,
        is SpaceException.Locked,
        is SpaceException.UsernameTaken,
        is SpaceException.UsernameReserved,
        is SpaceException.SpaceExists,
        is SpaceException.PostLimit,
        is SpaceException.Network,
        is SpaceException.Invalid,
        is SpaceException.Failed -> error.explanation
    }
