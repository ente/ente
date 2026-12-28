package io.ente.space.ui

import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.TweenSpec
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.space.SpaceModel
import io.ente.space.SpacePerson
import io.ente.space.SpacePost
import io.ente.space.limits
import io.ente.space.longAge
import io.ente.space.shortAge

object Ink {
    val canvas = Color(0xFF0B0A09)
    val raised = Color(0xFF171513)
    val lifted = Color(0xFF262321)
    val line = Color(0x1AFFFFFF)

    val paper = Color(0xFFF5F0E8)
    val dust = Color(0xFFA79F95)
    val faint = Color(0xFF66615A)

    val accent = paper
    val onAccent = canvas

    val ember = Color(0xFFFF5B3A)
    val violet = Color(0xFFA294FF)
    val leaf = Color(0xFF4ADA80)

    val onPhoto = Color.White
    val scrim = Color(0x80000000)
    val shade = Color(0xC2000000)
    val glass = Color(0x24FFFFFF)
}

val Color.wash: Color
    get() = copy(alpha = 0.14f)

val Color.edge: Color
    get() = copy(alpha = 0.3f)

object Gap {
    val hair = 2.dp
    val xs = 4.dp
    val sm = 8.dp
    val md = 12.dp
    val lg = 16.dp
    val xl = 20.dp
    val xxl = 28.dp
}

object Corner {
    val xs = 8.dp
    val sm = 12.dp
    val md = 16.dp
    val lg = 20.dp
    val xl = 28.dp
}

object SpaceShape {
    val xs = RoundedCornerShape(Corner.xs)
    val sm = RoundedCornerShape(Corner.sm)
    val md = RoundedCornerShape(Corner.md)
    val lg = RoundedCornerShape(Corner.lg)
    val xl = RoundedCornerShape(Corner.xl)
}

object SpaceType {
    val hero =
        TextStyle(
            fontSize = 44.sp,
            lineHeight = 46.sp,
            fontWeight = FontWeight.Black,
            letterSpacing = (-0.25).sp,
        )
    val title =
        TextStyle(
            fontSize = 24.sp,
            lineHeight = 30.sp,
            fontWeight = FontWeight.ExtraBold,
            letterSpacing = (-0.4).sp,
        )
    val name = TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold)
    val label = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
    val small = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium)
    val tiny = TextStyle(fontSize = 10.sp, lineHeight = 12.sp, fontWeight = FontWeight.SemiBold)
    val prose = TextStyle(fontSize = 16.sp, lineHeight = 24.sp, fontWeight = FontWeight.Normal)
    val proseLarge =
        TextStyle(
            fontSize = 20.sp,
            lineHeight = 28.sp,
            fontWeight = FontWeight.Medium,
            letterSpacing = (-0.2).sp,
        )
    val whisper = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Normal)
}

object SpaceMotion {
    fun <T> settle(): SpringSpec<T> = spring(dampingRatio = 1f, stiffness = 380f)

    fun <T> lively(): SpringSpec<T> = spring(dampingRatio = 0.62f, stiffness = 420f)

    fun <T> pop(): SpringSpec<T> = spring(dampingRatio = 0.5f, stiffness = 700f)

    fun <T> lift(): SpringSpec<T> = spring(dampingRatio = 0.82f, stiffness = 320f)

    fun <T> toss(): SpringSpec<T> = spring(dampingRatio = 0.58f, stiffness = 240f)

    fun <T> quick(): TweenSpec<T> = tween(140)

    fun <T> fade(): TweenSpec<T> = tween(220)
}

object SpaceMetrics {
    val margin = Gap.xl

    val barClearance = 104.dp
}

enum class Audience(val tint: Color, val onTint: Color) {
    Friends(Ink.accent, Ink.onAccent),
    OnlyYou(Ink.violet, Ink.canvas),
}

@Composable
fun SpaceTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme =
            darkColorScheme(
                primary = Ink.paper,
                onPrimary = Ink.canvas,
                secondary = Ink.violet,
                onSecondary = Ink.canvas,
                background = Ink.canvas,
                onBackground = Ink.paper,
                surface = Ink.raised,
                onSurface = Ink.paper,
                surfaceVariant = Ink.lifted,
                onSurfaceVariant = Ink.dust,
                outline = Ink.faint,
                error = Ink.ember,
            )
    ) {
        CompositionLocalProvider(LocalContentColor provides Ink.paper, content = content)
    }
}

fun capped(text: String, limit: Int = limits.maxTextChars.toInt()): String =
    if (text.length <= limit || text.codePointCount(0, text.length) <= limit) text
    else text.take(text.offsetByCodePoints(0, limit))

// Puts back what someone typed when it could not be sent, ahead of anything typed since.
fun givenBack(text: String, typed: String): String =
    if (typed.isBlank()) text else capped("$text $typed")

// The time that ages are counted from. It moves on while a screen is open.
internal val LocalNow = compositionLocalOf<Long> { error("SpaceRoot provides the time") }

@Composable
fun shortAge(post: SpacePost): String =
    LocalContext.current.shortAge(post.createdAtMs, LocalNow.current)

@Composable
fun longAge(post: SpacePost): String =
    LocalContext.current.longAge(post.createdAtMs, LocalNow.current)

fun SpaceModel.friend(id: String): SpacePerson? = friends.firstOrNull { it.id == id }

fun SpaceModel.isMine(post: SpacePost): Boolean = post.author.id == me.id

fun SpaceModel.isNamesake(person: SpacePerson): Boolean =
    (friends + me).any { it.id != person.id && it.name == person.name }

fun SpaceModel.plainName(person: SpacePerson): String =
    if (isNamesake(person)) "${person.name} @${person.username}" else person.name
