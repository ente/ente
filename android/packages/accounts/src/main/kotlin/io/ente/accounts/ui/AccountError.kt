package io.ente.accounts.ui

import io.ente.accounts.bindings.AuthenticationException

public enum class AccountError(public val message: String) {
    IdentityMismatch(Strings.identityMismatch),
    AccountExists(Strings.accountExists),
    NotRegistered(Strings.notRegistered),
    SignupIncomplete(Strings.signupIncomplete),
    IncorrectPassword(Strings.incorrectPassword),
    IncorrectCode(Strings.incorrectCode),
    CodeExpired(Strings.codeExpired),
    RestartRequired(Strings.restartRequired),
    RateLimited(Strings.rateLimited),
    VerificationPending(Strings.verificationPending),
    StorageLocked(Strings.storageLocked),
    SaveFailed(Strings.saveFailed),
    Offline(Strings.offline),
    Unavailable(Strings.unavailable),
}

public val AuthenticationException.accountError: AccountError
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

public val AuthenticationException.storageMessage: String
    get() =
        when (this) {
            is AuthenticationException.Locked -> Strings.storageLocked
            is AuthenticationException.DamagedLogin -> Strings.damagedLogin
            is AuthenticationException.Corrupt -> Strings.corruptStorage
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
            is AuthenticationException.Unavailable -> Strings.storageUnavailable
        }
