package io.ente.space.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.space.R
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
import io.ente.space.bindings.AvatarChange
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.sanitizeUsername
import io.ente.space.explanation
import java.text.Normalizer
import kotlinx.coroutines.launch

private const val Name = 1
private const val Username = 2
private const val Picture = 3

private val Face = 220.dp

@Composable
fun WelcomeScreen(account: SpaceAccount) {
    Column(
        Modifier.onboardingPage().padding(SpaceMetrics.margin),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(Gap.md),
    ) {
        Spacer(Modifier.weight(1f))
        Image(painterResource(R.drawable.space_icon), null, Modifier.size(96.dp))
        Text(
            stringResource(R.string.onboarding_welcome_title),
            style = SpaceType.title,
            color = Ink.paper,
            textAlign = TextAlign.Center,
        )
        Text(
            stringResource(R.string.onboarding_welcome_photos),
            style = SpaceType.name,
            color = Ink.dust,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.weight(1f))
        SpaceButton(
            stringResource(R.string.onboarding_sign_up),
            onClick = account::signUp,
            modifier = Modifier.fillMaxWidth(),
        )
        SpaceButton(
            stringResource(R.string.onboarding_sign_in),
            onClick = account::signIn,
            modifier = Modifier.fillMaxWidth(),
            container = Ink.lifted,
            ink = Ink.paper,
        )
        // Only a debug build can be on another server than production.
        account.server?.let {
            Text(
                it,
                Modifier.align(Alignment.CenterHorizontally),
                style = SpaceType.small,
                color = Ink.dust,
            )
        }
    }
}

@Composable
fun OnboardingScreen(model: SpaceModel, profile: SpaceAccount) {
    val view = LocalView.current
    val haptics = remember(view) { SpaceHaptics(view) }
    val scope = rememberCoroutineScope()

    var step by rememberSaveable { mutableIntStateOf(Name) }
    var name by rememberSaveable { mutableStateOf("") }
    var username by rememberSaveable { mutableStateOf("") }
    var usernameState by remember { mutableStateOf<UsernameState>(UsernameState.Empty) }
    var unreadable by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<Int?>(null) }
    var leaving by remember { mutableStateOf(false) }
    val crop = remember { PictureCropState() }

    fun go(next: Int) {
        haptics.tap()
        step = next
    }

    fun toUsername() {
        if (username.isEmpty()) username = suggestedUsername(name)
        go(Username)
    }

    fun finish(picture: AvatarChange) {
        saving = true
        failure = null
        scope.launch {
            try {
                profile.save(name.trim(), username, picture)
                haptics.success()
            } catch (error: SpaceException) {
                haptics.warning()
                val problem = error.usernameState()
                if (problem == null) {
                    failure = error.explanation
                } else {
                    usernameState = problem
                    step = Username
                }
            }
            saving = false
        }
    }

    BackHandler(step > Name && !saving) { go(step - 1) }

    CompositionLocalProvider(LocalHaptics provides haptics) {
        val pick = rememberPicturePicker(crop) { unreadable = it }
        Column(Modifier.onboardingPage()) {
            Progress(step, onBack = { go(step - 1) }.takeIf { step > Name && !saving })
            AnimatedContent(
                targetState = step,
                modifier = Modifier.fillMaxSize(),
                transitionSpec = {
                    val way = if (targetState > initialState) 1 else -1
                    slideInHorizontally(SpaceMotion.settle()) { way * it / 3 } +
                        fadeIn(SpaceMotion.fade()) togetherWith
                        slideOutHorizontally(SpaceMotion.settle()) { -way * it / 3 } +
                            fadeOut(SpaceMotion.quick())
                },
                label = "step",
            ) { page ->
                when (page) {
                    Name -> {
                        val focus = remember { FocusRequester() }
                        LaunchedEffect(Unit) { focus.requestFocus() }
                        Page(
                            stringResource(R.string.onboarding_name_title),
                            stringResource(R.string.onboarding_name_note),
                            action = {
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(Gap.sm),
                                ) {
                                    SpaceButton(
                                        stringResource(R.string.onboarding_next),
                                        onClick = ::toUsername,
                                        modifier = Modifier.fillMaxWidth(),
                                        enabled = name.isNotBlank(),
                                    )
                                    TextAction(
                                        stringResource(R.string.profile_log_out),
                                        { leaving = true },
                                        tint = Ink.dust,
                                    )
                                }
                            },
                        ) {
                            NameField(
                                name,
                                { name = it },
                                onDone = { if (name.isNotBlank()) toUsername() },
                                focus = focus,
                            )
                        }
                    }
                    Username -> {
                        val focus = remember { FocusRequester() }
                        LaunchedEffect(Unit) { focus.requestFocus() }
                        val free = usernameState == UsernameState.Free
                        Page(
                            stringResource(R.string.onboarding_username_title),
                            stringResource(R.string.onboarding_username_note),
                            action = {
                                SpaceButton(
                                    stringResource(R.string.onboarding_next),
                                    onClick = { go(Picture) },
                                    modifier = Modifier.fillMaxWidth(),
                                    enabled = free,
                                )
                            },
                        ) {
                            UsernameField(
                                profile,
                                mine = null,
                                username,
                                { username = it },
                                usernameState,
                                { usernameState = it },
                                onDone = { if (free) go(Picture) },
                                focus = focus,
                            )
                        }
                    }
                    else ->
                        PicturePage(
                            model,
                            name,
                            username,
                            crop,
                            unreadable,
                            saving,
                            failure,
                            pick,
                            onFinish = ::finish,
                        )
                }
            }
        }
        if (leaving) LogOutDialog(profile::logOut) { leaving = false }
    }
}

fun Modifier.onboardingPage(): Modifier =
    fillMaxSize()
        .background(Ink.canvas)
        .safeDrawingPadding()
        .padding(horizontal = SpaceMetrics.margin)
        .padding(bottom = Gap.md)

@Composable
private fun Progress(step: Int, onBack: (() -> Unit)?) {
    val description = stringResource(R.string.onboarding_step, step, Picture)
    Box(
        Modifier.fillMaxWidth().padding(top = Gap.sm).height(48.dp),
        contentAlignment = Alignment.Center,
    ) {
        if (onBack != null) {
            SpaceIconButton(
                Icons.AutoMirrored.Rounded.ArrowBack,
                stringResource(R.string.common_back),
                onClick = onBack,
                modifier = Modifier.align(Alignment.CenterStart),
            )
        }
        Row(
            Modifier.clearAndSetSemantics { contentDescription = description },
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
        ) {
            for (dot in Name..Picture) {
                val width by
                    animateDpAsState(if (dot == step) 24.dp else 8.dp, SpaceMotion.lively(), "dot")
                Box(
                    Modifier.size(width, 8.dp)
                        .clip(CircleShape)
                        .background(if (dot <= step) Ink.paper else Ink.lifted)
                )
            }
        }
    }
}

@Composable
private fun Page(
    title: String,
    note: String,
    action: @Composable () -> Unit,
    content: @Composable () -> Unit,
) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(Gap.xl)) {
        Column(
            Modifier.padding(top = Gap.xl),
            verticalArrangement = Arrangement.spacedBy(Gap.sm),
        ) {
            Text(title, modifier = Modifier.semantics { heading() }, style = SpaceType.title)
            Text(note, style = SpaceType.label, color = Ink.dust)
        }
        content()
        Spacer(Modifier.weight(1f))
        action()
    }
}

@Composable
private fun PicturePage(
    model: SpaceModel,
    name: String,
    username: String,
    crop: PictureCropState,
    unreadable: Boolean,
    saving: Boolean,
    failure: Int?,
    pick: () -> Unit,
    onFinish: (AvatarChange) -> Unit,
) {
    val picture = crop.picture
    val skip = { onFinish(AvatarChange.Keep) }
    Page(
        stringResource(R.string.onboarding_picture_title),
        stringResource(R.string.onboarding_picture_note),
        action = {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(Gap.sm),
            ) {
                if (failure != null) {
                    Text(
                        stringResource(failure),
                        style = SpaceType.label,
                        color = Ink.ember,
                        textAlign = TextAlign.Center,
                    )
                }
                if (saving) {
                    SpaceButton(
                        stringResource(R.string.onboarding_saving),
                        onClick = {},
                        modifier = Modifier.fillMaxWidth(),
                        enabled = false,
                    )
                } else if (picture == null) {
                    SpaceButton(
                        stringResource(R.string.profile_picture_add),
                        onClick = pick,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    TextAction(stringResource(R.string.onboarding_skip), skip, tint = Ink.dust)
                } else {
                    SpaceButton(
                        stringResource(R.string.onboarding_done),
                        onClick = { crop.jpeg()?.let { onFinish(AvatarChange.Replace(it)) } },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    TextAction(stringResource(R.string.profile_picture_another), pick)
                    if (failure != null) {
                        TextAction(stringResource(R.string.onboarding_skip), skip, tint = Ink.dust)
                    }
                }
            }
        },
    ) {
        Column(
            Modifier.fillMaxWidth().padding(top = Gap.lg),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Gap.lg),
        ) {
            if (picture != null) {
                PictureCrop(crop, picture, Face)
            } else {
                val choose = stringResource(R.string.profile_picture_choose)
                Box(Modifier.clickable(role = Role.Button, onClickLabel = choose, onClick = pick)) {
                    PersonFace(model.me.copy(name = name, username = username, avatar = ""), Face)
                    Box(
                        Modifier.align(Alignment.BottomEnd)
                            .size(56.dp)
                            .clip(CircleShape)
                            .background(Ink.paper),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.Rounded.Add, null, Modifier.size(28.dp), Ink.canvas)
                    }
                }
            }
            PictureNote(picture != null, unreadable)
        }
    }
}

private fun suggestedUsername(name: String): String =
    sanitizeUsername(Normalizer.normalize(name, Normalizer.Form.NFD)).dropWhile {
        it == '.' || it == '_'
    }
