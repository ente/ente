package io.ente.space

import androidx.annotation.StringRes
import io.ente.accounts.ui.AccountError
import io.ente.space.bindings.Person
import io.ente.space.bindings.Photo
import io.ente.space.bindings.Post
import io.ente.space.bindings.SpaceException

enum class Load {
    Loading,
    Failed,
    Ready,
}

class Notice(@get:StringRes val text: Int, val name: String? = null)

data class WidgetTap(val authorID: String, val postID: Long, val image: Int)

internal val Person.displayName: String
    get() = name ?: "@$username"

internal val Person.isStranger: Boolean
    get() = name == null

internal val Person.avatar: String
    get() = picture.orEmpty()

internal val Photo.aspect: Float?
    get() {
        val w = width ?: return null
        val h = height ?: return null
        return if (w > 0 && h > 0) w.toFloat() / h else null
    }

internal val Post.isShowable: Boolean
    get() = readable && photos.isNotEmpty()

internal val Post.isVideo: Boolean
    get() = photos.any { it.video }

internal val Post.aspect: Float?
    get() = photos.firstOrNull()?.aspect

internal val Post.videos: Set<String>
    get() = photos.filter { it.video }.mapTo(mutableSetOf()) { it.picture }

internal fun SpaceException.explanationText(): String =
    when (this) {
        is SpaceException.Network -> AccountError.Offline.message
        is SpaceException.Locked -> AccountError.StorageLocked.message
        else -> AccountError.Unavailable.message
    }
