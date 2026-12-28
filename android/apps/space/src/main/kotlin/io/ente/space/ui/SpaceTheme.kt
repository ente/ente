package io.ente.space.ui

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.ente.components.EnteApp
import io.ente.components.EnteTheme
import io.ente.components.ThemeMode
import io.ente.space.SpaceModel
import io.ente.space.bindings.Person
import io.ente.space.bindings.Post
import io.ente.space.displayName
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
    val ember = Color(0xFFFF5B3A)
    val violet = Color(0xFFA294FF)
    val leaf = Color(0xFF4ADA80)
    val onPhoto = Color.White
    val scrim = Color(0x80000000)
    val shade = Color(0xC2000000)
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

object SpaceShape {
    val xs = RoundedCornerShape(8.dp)
    val sm = RoundedCornerShape(12.dp)
    val md = RoundedCornerShape(16.dp)
    val lg = RoundedCornerShape(20.dp)
    val xl = RoundedCornerShape(28.dp)
}

object SpaceType {
    val hero = TextStyle(fontSize = 38.sp, lineHeight = 42.sp, fontWeight = FontWeight.Black)
    val title = TextStyle(fontSize = 24.sp, lineHeight = 30.sp, fontWeight = FontWeight.ExtraBold)
    val name = TextStyle(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold)
    val label = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
    val small = TextStyle(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium)
    val tiny = TextStyle(fontSize = 10.sp, lineHeight = 12.sp, fontWeight = FontWeight.SemiBold)
    val prose = TextStyle(fontSize = 16.sp, lineHeight = 24.sp, fontWeight = FontWeight.Normal)
    val proseLarge = TextStyle(fontSize = 20.sp, lineHeight = 28.sp, fontWeight = FontWeight.Medium)
    val whisper = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.Normal)
}

object SpaceMetrics {
    val margin = Gap.xl
    val barClearance = 104.dp
}

enum class Audience(val tint: Color, val onTint: Color) {
    Friends(Ink.paper, Ink.canvas),
    OnlyYou(Ink.violet, Ink.canvas),
}

@Composable
fun SpaceTheme(content: @Composable () -> Unit) {
    EnteTheme(EnteApp.Space, ThemeMode.Dark, content)
}

fun capped(text: String, limit: Int = limits.maxTextChars.toInt()): String =
    if (text.length <= limit || text.codePointCount(0, text.length) <= limit) text
    else text.take(text.offsetByCodePoints(0, limit))

fun givenBack(text: String, typed: String): String =
    if (typed.isBlank()) text else capped("$text $typed")

internal val LocalNow = compositionLocalOf<Long> { error("SpaceRoot provides the time") }

@Composable
fun shortAge(post: Post): String = LocalContext.current.shortAge(post.createdAtMs, LocalNow.current)

@Composable
fun longAge(post: Post): String = LocalContext.current.longAge(post.createdAtMs, LocalNow.current)

fun SpaceModel.friend(id: String): Person? = friends.firstOrNull { it.person.id == id }?.person

fun SpaceModel.isMine(post: Post): Boolean = post.author.id == me.id

fun SpaceModel.isNamesake(person: Person): Boolean =
    (friends.map { it.person } + me).any {
        it.id != person.id && it.displayName == person.displayName
    }

fun SpaceModel.plainName(person: Person): String =
    if (isNamesake(person)) "${person.displayName} @${person.username}" else person.displayName
