package io.ente.space.account

import androidx.annotation.StringRes
import io.ente.accounts.bindings.AuthenticationException
import io.ente.space.R

enum class AccountError(@get:StringRes val message: Int) {
    IdentityMismatch(R.string.account_error_mismatch),
    AccountExists(R.string.account_error_exists),
    NotRegistered(R.string.account_error_not_registered),
    SignupIncomplete(R.string.account_error_incomplete),
    IncorrectPassword(R.string.account_error_password),
    IncorrectCode(R.string.account_error_code),
    CodeExpired(R.string.account_error_code_expired),
    RestartRequired(R.string.account_error_expired),
    RateLimited(R.string.account_error_rate_limited),
    VerificationPending(R.string.account_error_pending),
    StorageLocked(R.string.account_error_locked),
    SaveFailed(R.string.account_error_save),
    Offline(R.string.account_error_offline),
    Unavailable(R.string.account_error_unavailable),
}

internal val AuthenticationException.accountError: AccountError
    get() =
        when (this) {
            is AuthenticationException.IdentityMismatch -> AccountError.IdentityMismatch
            is AuthenticationException.IncorrectPassword -> AccountError.IncorrectPassword
            is AuthenticationException.IncorrectCode -> AccountError.IncorrectCode
            is AuthenticationException.CodeExpired -> AccountError.CodeExpired
            is AuthenticationException.Cancelled,
            is AuthenticationException.RestartRequired -> AccountError.RestartRequired
            is AuthenticationException.RateLimited -> AccountError.RateLimited
            is AuthenticationException.AccountExists -> AccountError.AccountExists
            is AuthenticationException.NotRegistered -> AccountError.NotRegistered
            is AuthenticationException.SignupIncomplete -> AccountError.SignupIncomplete
            is AuthenticationException.Storage -> AccountError.SaveFailed
            is AuthenticationException.Locked -> AccountError.StorageLocked
            is AuthenticationException.Offline -> AccountError.Offline
            is AuthenticationException.Corrupt,
            is AuthenticationException.DamagedLogin,
            is AuthenticationException.InvalidState,
            is AuthenticationException.Unavailable -> AccountError.Unavailable
        }

@get:StringRes
internal val AuthenticationException.storageMessage: Int
    get() =
        when (this) {
            is AuthenticationException.Locked -> R.string.account_error_locked
            is AuthenticationException.DamagedLogin -> R.string.account_error_damaged
            is AuthenticationException.Corrupt -> R.string.account_error_corrupt
            is AuthenticationException.RestartRequired,
            is AuthenticationException.IncorrectPassword,
            is AuthenticationException.IncorrectCode,
            is AuthenticationException.CodeExpired,
            is AuthenticationException.RateLimited,
            is AuthenticationException.AccountExists,
            is AuthenticationException.NotRegistered,
            is AuthenticationException.SignupIncomplete,
            is AuthenticationException.InvalidState,
            is AuthenticationException.IdentityMismatch,
            is AuthenticationException.Storage,
            is AuthenticationException.Cancelled,
            is AuthenticationException.Offline,
            is AuthenticationException.Unavailable -> R.string.account_error_storage
        }
