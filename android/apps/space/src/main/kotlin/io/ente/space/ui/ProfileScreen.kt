package io.ente.space.ui

import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import io.ente.components.ActionVariant
import io.ente.components.ConfirmDialog
import io.ente.space.R
import io.ente.space.SpaceAccount
import io.ente.space.SpaceModel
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
        else -> null
    }

val UsernameKeyboard =
    KeyboardOptions(
        capitalization = KeyboardCapitalization.None,
        autoCorrectEnabled = false,
        keyboardType = KeyboardType.Ascii,
        imeAction = ImeAction.Next,
    )

@Composable
fun ProfileField(
    value: String,
    onValueChange: (String) -> Unit,
    hint: String,
    modifier: Modifier = Modifier,
    prefix: String? = null,
    keyboard: KeyboardOptions = KeyboardOptions.Default,
    onDone: () -> Unit = {},
    focus: FocusRequester? = null,
) {
    Row(
        modifier
            .fillMaxWidth()
            .heightIn(min = 56.dp)
            .clip(SpaceShape.lg)
            .background(Ink.lifted)
            .padding(horizontal = Gap.lg),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (prefix != null) Text(prefix, style = SpaceType.proseLarge, color = Ink.dust)
        var field by remember { mutableStateOf(TextFieldValue(value, TextRange(value.length))) }
        if (field.text != value) field = TextFieldValue(value, TextRange(value.length))
        Box(Modifier.weight(1f)) {
            if (value.isEmpty()) Hint(hint, SpaceType.proseLarge, Ink.faint)
            BasicTextField(
                value = field,
                onValueChange = {
                    field = it
                    onValueChange(it.text)
                },
                modifier =
                    Modifier.fillMaxWidth()
                        .semantics { contentDescription = hint }
                        .then(if (focus != null) Modifier.focusRequester(focus) else Modifier),
                textStyle = SpaceType.proseLarge.copy(color = Ink.paper),
                keyboardOptions = keyboard,
                keyboardActions = KeyboardActions(onAny = { onDone() }),
                singleLine = true,
                cursorBrush = SolidColor(Ink.paper),
            )
        }
    }
}

@Composable
fun NameField(
    name: String,
    onName: (String) -> Unit,
    modifier: Modifier = Modifier,
    onDone: () -> Unit = {},
    focus: FocusRequester? = null,
) {
    ProfileField(
        name,
        onName,
        stringResource(R.string.profile_name_hint),
        modifier,
        keyboard =
            KeyboardOptions(
                capitalization = KeyboardCapitalization.Words,
                autoCorrectEnabled = false,
                imeAction = ImeAction.Next,
            ),
        onDone = onDone,
        focus = focus,
    )
}

@Composable
fun UsernameField(
    profile: SpaceAccount,
    mine: String?,
    username: String,
    onUsername: (String) -> Unit,
    state: UsernameState,
    onState: (UsernameState) -> Unit,
    modifier: Modifier = Modifier,
    onDone: () -> Unit = {},
    focus: FocusRequester? = null,
) {
    val haptics = LocalHaptics.current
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
                        haptics.tick()
                        onState(UsernameState.Free)
                    } else {
                        haptics.warning()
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
    val tint =
        when {
            free -> Ink.leaf
            refused -> Ink.ember
            else -> Ink.dust
        }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Gap.sm)) {
        ProfileField(
            username,
            { typed ->
                val next = sanitizeUsername(typed)
                if (next != username) {
                    onUsername(next)
                    onState(UsernameState.Checking)
                }
            },
            stringResource(R.string.profile_username_hint),
            Modifier.border(1.5.dp, tint.edge, SpaceShape.lg),
            prefix = "@",
            keyboard = UsernameKeyboard,
            onDone = onDone,
            focus = focus,
        )
        Row(
            Modifier.clickable(
                    enabled = state == UsernameState.Unchecked,
                    role = Role.Button,
                    onClick = { attempt += 1 },
                )
                .padding(start = Gap.xs)
                .heightIn(min = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(Gap.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            when {
                free -> Icon(Icons.Rounded.Check, null, Modifier.size(16.dp), tint)
                refused -> Icon(Icons.Rounded.Close, null, Modifier.size(16.dp), tint)
            }
            Text(
                when (state) {
                    UsernameState.Empty -> stringResource(R.string.profile_username_empty)
                    UsernameState.Checking -> stringResource(R.string.profile_username_checking)
                    UsernameState.Free ->
                        if (free) stringResource(R.string.profile_username_free, username)
                        else stringResource(R.string.profile_username_empty)
                    UsernameState.Taken -> stringResource(R.string.profile_username_taken, username)
                    UsernameState.Unchecked -> stringResource(R.string.profile_username_unchecked)
                    is UsernameState.Problem ->
                        when (state.problem) {
                            UsernameProblem.SHORT -> stringResource(R.string.profile_username_short)
                            UsernameProblem.LONG -> stringResource(R.string.profile_username_long)
                            UsernameProblem.CHARACTERS ->
                                stringResource(R.string.profile_username_characters)
                            UsernameProblem.RESERVED ->
                                stringResource(R.string.profile_username_reserved, username)
                        }
                },
                style = SpaceType.small,
                color = tint,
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
                stringResource(R.string.common_back),
                onLeave = { nav?.profile = false },
                middle = { BarTitle(stringResource(R.string.profile_title)) },
            )
        }
        Column(
            Modifier.verticalScroll(rememberScrollState())
                .padding(horizontal = SpaceMetrics.margin, vertical = Gap.lg),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Gap.lg),
        ) {
            if (isSetup) {
                Column(
                    Modifier.fillMaxWidth().padding(top = Gap.sm),
                    verticalArrangement = Arrangement.spacedBy(Gap.xs),
                ) {
                    Text(
                        stringResource(R.string.setup_title),
                        Modifier.semantics { heading() },
                        style = SpaceType.hero,
                    )
                    Text(
                        stringResource(R.string.onboarding_username_note),
                        style = SpaceType.label,
                        color = Ink.dust,
                    )
                }
            }
            if (!isSetup && !profile.loaded) {
                ProfileLoading(model, profile)
            } else {
                ProfileForm(model, profile, isSetup, onSaved = { nav?.profile = false })
            }
            Spacer(Modifier.size(Gap.sm))
            TextAction(
                stringResource(R.string.profile_log_out),
                { leaving = true },
                tint = Ink.dust,
            )
        }
    }

    if (leaving) {
        ConfirmDialog(
            stringResource(R.string.profile_log_out_title),
            stringResource(R.string.profile_log_out_body),
            stringResource(R.string.profile_log_out),
            { leaving = false },
            variant = ActionVariant.Critical,
            confirm = profile::logOut,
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
        failure ?: stringResource(R.string.profile_loading),
        style = SpaceType.label,
        color = Ink.dust,
        textAlign = TextAlign.Center,
    )
    if (failure != null) TextAction(stringResource(R.string.common_try_again), { failure = null })
}

@Composable
private fun ProfileForm(
    model: SpaceModel,
    profile: SpaceAccount,
    isSetup: Boolean,
    onSaved: () -> Unit,
) {
    val haptics = LocalHaptics.current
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
                haptics.success()
                if (!isSetup) onSaved()
            } catch (error: SpaceException) {
                haptics.warning()
                val problem = error.usernameState()
                if (problem == null) failure = error.explanationText() else usernameState = problem
            }
            saving = false
        }
    }

    if (picture != null) PictureCrop(crop, picture, Face) else PersonFace(draft, Face)
    if (picture != null || unreadable) {
        Text(
            stringResource(
                if (picture != null) R.string.profile_picture_hint
                else R.string.profile_picture_unreadable
            ),
            style = SpaceType.whisper,
            color = if (picture != null) Ink.dust else Ink.ember,
        )
    }
    Row(horizontalArrangement = Arrangement.spacedBy(Gap.sm)) {
        TextAction(
            stringResource(
                if (picture == null && draft.avatar.isEmpty()) R.string.profile_picture_add
                else R.string.profile_picture_change
            ),
            pick,
        )
        if (picture != null || draft.avatar.isNotEmpty()) {
            TextAction(
                stringResource(R.string.profile_picture_remove),
                {
                    haptics.tap()
                    crop.show(null)
                    removed = true
                },
                tint = Ink.ember,
            )
        }
    }

    NameField(
        name,
        {
            name = it
            if (isSetup && !usernameEdited) username = suggestedUsername(it)
        },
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
    SpaceButton(
        stringResource(
            when {
                isSetup && saving -> R.string.onboarding_saving
                isSetup -> R.string.onboarding_done
                saving -> R.string.profile_saving
                else -> R.string.profile_save
            }
        ),
        onClick = ::save,
        modifier = Modifier.fillMaxWidth(),
        enabled = ready,
        busy = saving,
    )
}
