package io.ente.space.ui

import android.Manifest
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.RequestPermission
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.ente.components.ActionButton
import io.ente.components.ActionDensity
import io.ente.components.ActionSize
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.components.InputField
import io.ente.components.InputState
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
import io.ente.space.Strings
import io.ente.space.avatar
import io.ente.space.bindings.AvatarChange
import io.ente.space.bindings.SpaceException
import io.ente.space.bindings.UsernameProblem
import io.ente.space.bindings.sanitizeUsername
import io.ente.space.bindings.validateUsername
import io.ente.space.displayName
import io.ente.space.explanationText
import java.text.Normalizer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val TypingPause = 350L
private val Face = 148.dp
private val CombiningMarks = Regex("\\p{InCombiningDiacriticalMarks}+")

sealed interface UsernameState {
    data object Empty : UsernameState

    data object Checking : UsernameState

    data object Free : UsernameState

    data object Taken : UsernameState

    data object Unchecked : UsernameState

    data class Problem(val problem: UsernameProblem) : UsernameState
}

private fun SpaceException.usernameState(): UsernameState? =
    when (this) {
        is SpaceException.UsernameTaken -> UsernameState.Taken
        is SpaceException.UsernameReserved -> UsernameState.Problem(UsernameProblem.RESERVED)
        is SpaceException.UsernameInvalid -> UsernameState.Problem(UsernameProblem.CHARACTERS)
        is SpaceException.SignedOut,
        is SpaceException.Unreadable,
        is SpaceException.Locked,
        is SpaceException.SpaceExists,
        is SpaceException.NotFound,
        is SpaceException.FriendLimit,
        is SpaceException.FriendNotReady,
        is SpaceException.SelfFriend,
        is SpaceException.PostLimit,
        is SpaceException.Network,
        is SpaceException.Invalid,
        is SpaceException.Failed -> null
    }

val UsernameKeyboard =
    KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
        keyboardType = KeyboardType.Ascii,
        imeAction = ImeAction.Next,
    )

@Composable
fun UsernameField(
    profile: SpaceAccount,
    mine: String?,
    username: String,
    onUsername: (String) -> Unit,
    state: UsernameState,
    onState: (UsernameState) -> Unit,
    modifier: Modifier = Modifier,
) {
    val view = LocalView.current
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(username, attempt) {
        val problem = validateUsername(username)
        when {
            username.isEmpty() -> onState(UsernameState.Empty)
            username == mine -> onState(UsernameState.Free)
            problem != null -> onState(UsernameState.Problem(problem))
            else -> {
                onState(UsernameState.Checking)
                delay(TypingPause)
                try {
                    if (profile.isFree(username)) {
                        view.tick()
                        onState(UsernameState.Free)
                    } else {
                        view.warning()
                        onState(UsernameState.Taken)
                    }
                } catch (_: SpaceException) {
                    onState(UsernameState.Unchecked)
                }
            }
        }
    }
    val free = state == UsernameState.Free && username != mine
    val refused =
        state == UsernameState.Taken ||
            (state is UsernameState.Problem && state.problem == UsernameProblem.RESERVED)
    val inputState =
        when {
            free -> InputState.Success
            refused -> InputState.Error
            else -> InputState.Normal
        }
    val status =
        when (state) {
            UsernameState.Empty -> Strings.profileUsernameEmpty
            UsernameState.Checking -> Strings.profileUsernameChecking
            UsernameState.Free ->
                if (free) Strings.profileUsernameFree(username) else Strings.profileUsernameEmpty
            UsernameState.Taken -> Strings.profileUsernameTaken(username)
            UsernameState.Unchecked -> Strings.profileUsernameUnchecked
            is UsernameState.Problem ->
                when (state.problem) {
                    UsernameProblem.SHORT -> Strings.profileUsernameShort
                    UsernameProblem.LONG -> Strings.profileUsernameLong
                    UsernameProblem.CHARACTERS -> Strings.profileUsernameCharacters
                    UsernameProblem.RESERVED -> Strings.profileUsernameReserved(username)
                }
        }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Gap.xs)) {
        InputField(
            value = username,
            onValueChange = { typed ->
                val next = sanitizeUsername(typed)
                if (next != username) {
                    onUsername(next)
                    onState(UsernameState.Checking)
                }
            },
            placeholder = Strings.profileUsernameHint,
            message = status,
            state = inputState,
            keyboardOptions = UsernameKeyboard,
            leading = { Text("@") },
        )
        if (state == UsernameState.Unchecked) {
            ActionButton(
                Strings.commonTryAgain,
                { attempt += 1 },
                variant = ActionVariant.Link,
                size = ActionSize.Small,
                density = ActionDensity.Compact,
            )
        }
    }
}

@Composable
fun rememberPicturePicker(crop: PictureCropState, unreadable: (Boolean) -> Unit): () -> Unit {
    val context = LocalContext.current
    var chosen by remember { mutableStateOf<Uri?>(null) }
    val picker =
        rememberLauncherForActivityResult(PickVisualMedia()) { if (it != null) chosen = it }
    LaunchedEffect(chosen) {
        val uri = chosen ?: return@LaunchedEffect
        val picture: Bitmap? = withContext(Dispatchers.IO) { loadPicture(context, uri) }
        unreadable(picture == null)
        if (picture != null) crop.show(picture)
        chosen = null
    }
    return { picker.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly)) }
}

private fun suggestedUsername(name: String): String {
    val folded = Normalizer.normalize(name, Normalizer.Form.NFD).replace(CombiningMarks, "")
    return sanitizeUsername(folded).dropWhile { it == '.' || it == '_' }
}

@Composable
fun ProfileScreen(model: SpaceModel, profile: SpaceAccount, isSetup: Boolean) {
    val nav = if (isSetup) null else LocalSpaceNav.current
    var leaving by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().screenSurface().systemBarsPadding().imePadding()) {
        if (!isSetup) {
            TopBar(
                Icons.AutoMirrored.Rounded.ArrowBack,
                Strings.commonBack,
                onLeave = { nav?.profile = false },
                middle = { BarTitle(Strings.profileTitle) },
            )
        }
        Column(
            Modifier.verticalScroll(rememberScrollState())
                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.lg),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Gap.lg),
        ) {
            if (isSetup) {
                Text(
                    Strings.setupTitle,
                    Modifier.fillMaxWidth().padding(top = Gap.sm).semantics { heading() },
                    style = SpaceType.hero,
                )
            }
            if (!isSetup && !profile.loaded) {
                ProfileLoading(model, profile)
            } else {
                ProfileForm(model, profile, isSetup, onSaved = { nav?.profile = false })
            }
            if (!isSetup && profile.push.supported) {
                HorizontalDivider(color = Ink.line)
                NotificationsToggleRow(profile)
            }
            Spacer(Modifier.size(Gap.sm))
            ActionButton(
                Strings.profileLogOut,
                { leaving = true },
                variant = ActionVariant.Link,
                size = ActionSize.Small,
                density = ActionDensity.Compact,
            )
        }
    }

    if (leaving) {
        ConfirmDialog(
            Strings.profileLogOutTitle,
            Strings.profileLogOutBody,
            Strings.profileLogOut,
            { leaving = false },
            variant = ActionVariant.Critical,
            confirm = profile::logOut,
        )
    }
}

@Composable
private fun NotificationsToggleRow(profile: SpaceAccount) {
    val context = LocalContext.current
    val view = LocalView.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    var enabled by remember { mutableStateOf(profile.push.isActive()) }
    var needsSettings by remember {
        mutableStateOf(profile.push.userEnabled && !profile.push.hasSystemPermission())
    }
    var busy by remember { mutableStateOf(false) }
    var openedSettings by remember { mutableStateOf(false) }
    var requestingPermission by remember { mutableStateOf(false) }

    fun refreshState() {
        enabled = profile.push.isActive()
        needsSettings = profile.push.userEnabled && !profile.push.hasSystemPermission()
    }

    fun openSettings() {
        openedSettings = true
        val intent =
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        context.startActivity(intent)
    }

    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                if (openedSettings && profile.push.hasSystemPermission()) {
                    openedSettings = false
                    enabled = true
                    needsSettings = false
                    scope.launch {
                        busy = true
                        profile.push.enable()
                        busy = false
                        refreshState()
                    }
                } else {
                    openedSettings = false
                    if (!busy && !requestingPermission) refreshState()
                }
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    val permissionLauncher =
        rememberLauncherForActivityResult(RequestPermission()) { granted ->
            requestingPermission = false
            if (granted) {
                enabled = true
                needsSettings = false
                scope.launch {
                    busy = true
                    profile.push.enable()
                    busy = false
                    refreshState()
                }
            } else {
                needsSettings = true
                enabled = false
            }
        }

    fun toggle(checked: Boolean) {
        if (busy) return
        view.tap()
        if (!checked) {
            enabled = false
            needsSettings = false
            scope.launch {
                busy = true
                profile.push.disable()
                busy = false
                refreshState()
            }
            return
        }
        if (profile.push.hasSystemPermission()) {
            enabled = true
            needsSettings = false
            scope.launch {
                busy = true
                profile.push.enable()
                busy = false
                refreshState()
            }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !needsSettings) {
            requestingPermission = true
            permissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            openSettings()
        }
    }

    Row(
        Modifier.fillMaxWidth()
            .clip(SpaceShape.xl)
            .background(Ink.raised)
            .border(1.dp, Ink.line, SpaceShape.xl)
            .toggleable(
                value = enabled,
                enabled = !busy,
                role = Role.Switch,
                onValueChange = ::toggle,
            )
            .padding(Gap.lg),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Gap.md),
    ) {
        Box(
            Modifier.size(40.dp).clip(SpaceShape.sm).background(Ink.lifted),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Rounded.Notifications,
                contentDescription = null,
                modifier = Modifier.size(20.dp),
                tint = if (enabled) Ink.leaf else Ink.dust,
            )
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(Strings.pushToggleTitle, style = SpaceType.name, color = Ink.paper)
            if (needsSettings) {
                Text(Strings.pushToggleDenied, style = SpaceType.small, color = Ink.dust)
            }
        }
        Switch(
            checked = enabled,
            onCheckedChange = null,
            enabled = !busy,
            colors =
                SwitchDefaults.colors(
                    checkedThumbColor = Color.White,
                    checkedTrackColor = Ink.leaf,
                    checkedBorderColor = Ink.leaf,
                    uncheckedThumbColor = Ink.paper,
                    uncheckedTrackColor = Ink.lifted,
                    uncheckedBorderColor = Ink.faint,
                    disabledCheckedThumbColor = Color.White.copy(alpha = 0.7f),
                    disabledCheckedTrackColor = Ink.leaf.copy(alpha = 0.5f),
                    disabledCheckedBorderColor = Ink.leaf.copy(alpha = 0.5f),
                    disabledUncheckedThumbColor = Ink.dust,
                    disabledUncheckedTrackColor = Ink.lifted,
                    disabledUncheckedBorderColor = Ink.line,
                ),
        )
    }
}

@Composable
private fun ProfileLoading(model: SpaceModel, profile: SpaceAccount) {
    var failure by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(failure == null) {
        if (failure != null) return@LaunchedEffect
        try {
            profile.load()
        } catch (error: SpaceException) {
            failure = error.explanationText()
        }
    }
    PersonFace(model.me, Face)
    Text(
        failure ?: Strings.profileLoading,
        style = SpaceType.label,
        color = Ink.dust,
        textAlign = TextAlign.Center,
    )
    if (failure != null) {
        ActionButton(
            Strings.commonTryAgain,
            { failure = null },
            variant = ActionVariant.Secondary,
            size = ActionSize.Small,
            density = ActionDensity.Compact,
        )
    }
}

@Composable
private fun ProfileForm(
    model: SpaceModel,
    profile: SpaceAccount,
    isSetup: Boolean,
    onSaved: () -> Unit,
) {
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    val me = model.me
    var name by rememberSaveable { mutableStateOf(if (isSetup) "" else me.displayName) }
    var username by rememberSaveable { mutableStateOf(if (isSetup) "" else me.username) }
    var usernameEdited by rememberSaveable { mutableStateOf(!isSetup) }
    var usernameState by remember {
        mutableStateOf<UsernameState>(if (isSetup) UsernameState.Empty else UsernameState.Free)
    }
    var removed by rememberSaveable { mutableStateOf(false) }
    var unreadable by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val crop = remember { PictureCropState() }
    val pick = rememberPicturePicker(crop) { unreadable = it }

    val picture = crop.picture
    val trimmed = name.trim()
    val draft =
        me.copy(
            name = trimmed.ifEmpty { null },
            username = username,
            picture = if (removed || isSetup) null else me.picture,
        )
    val changed =
        isSetup || name != me.displayName || username != me.username || picture != null || removed
    val ready = changed && usernameState == UsernameState.Free && trimmed.isNotEmpty() && !saving

    fun save() {
        val change =
            crop.jpeg()?.let { AvatarChange.Replace(it) }
                ?: if (removed) AvatarChange.Remove else AvatarChange.Keep
        saving = true
        failure = null
        scope.launch {
            try {
                profile.save(trimmed, username, change)
                view.success()
                if (!isSetup) onSaved()
            } catch (error: SpaceException) {
                view.warning()
                val problem = error.usernameState()
                if (problem == null) failure = error.explanationText() else usernameState = problem
            }
            saving = false
        }
    }

    if (picture != null) PictureCrop(crop, picture, Face) else PersonFace(draft, Face)
    if (picture == null && unreadable) {
        Text(Strings.profilePictureUnreadable, style = SpaceType.whisper, color = Ink.ember)
    }
    Row(horizontalArrangement = Arrangement.spacedBy(Gap.sm)) {
        ActionButton(
            if (picture == null && draft.avatar.isEmpty()) Strings.profilePictureAdd
            else Strings.profilePictureChange,
            pick,
            variant = ActionVariant.Secondary,
            size = ActionSize.Small,
            density = ActionDensity.Compact,
        )
        if (picture != null || draft.avatar.isNotEmpty()) {
            ActionButton(
                Strings.profilePictureRemove,
                {
                    view.tap()
                    crop.show(null)
                    removed = true
                },
                variant = ActionVariant.CriticalText,
                size = ActionSize.Small,
                density = ActionDensity.Compact,
            )
        }
    }

    InputField(
        value = name,
        onValueChange = {
            name = it
            if (isSetup && !usernameEdited) username = suggestedUsername(it)
        },
        placeholder = Strings.profileNameHint,
        keyboardOptions =
            KeyboardOptions(
                capitalization = KeyboardCapitalization.Words,
                autoCorrectEnabled = false,
                imeAction = ImeAction.Next,
            ),
    )
    UsernameField(
        profile,
        mine = if (isSetup) null else me.username,
        username,
        {
            username = it
            if (isSetup && it.isNotEmpty() && it != suggestedUsername(name)) usernameEdited = true
        },
        usernameState,
        { usernameState = it },
    )

    failure?.let {
        Text(it, style = SpaceType.label, color = Ink.ember, textAlign = TextAlign.Center)
    }
    ActionButton(
        when {
            isSetup && saving -> Strings.onboardingSaving
            isSetup -> Strings.onboardingDone
            saving -> Strings.profileSaving
            else -> Strings.profileSave
        },
        onClick = ::save,
        enabled = ready,
        loading = saving,
    )
}
