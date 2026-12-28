package io.ente.space

import androidx.annotation.StringRes
import io.ente.space.bindings.SpaceException

@get:StringRes
val SpaceException.explanation: Int
    get() =
        when (this) {
            is SpaceException.Network -> R.string.account_error_offline
            is SpaceException.Locked -> R.string.account_error_locked
            is SpaceException.Unreadable -> R.string.account_error_damaged
            is SpaceException.SignedOut,
            is SpaceException.UsernameTaken,
            is SpaceException.UsernameReserved,
            is SpaceException.UsernameInvalid,
            is SpaceException.SpaceExists,
            is SpaceException.NotFound,
            is SpaceException.FriendLimit,
            is SpaceException.FriendNotReady,
            is SpaceException.SelfFriend,
            is SpaceException.PostLimit,
            is SpaceException.Invalid,
            is SpaceException.Failed -> R.string.account_error_unavailable
        }
