package io.ente.photos.lab.authentication

import io.ente.photos.lab.Strings

enum class AccountError(internal val message: String) {
    IdentityMismatch(Strings.identityMismatch),
    AccountExists(Strings.emailAlreadyRegistered),
    NotRegistered(Strings.emailNotRegistered),
    SignupIncomplete(Strings.signupIncomplete),
    IncorrectPassword(Strings.incorrectPasswordTitle),
    IncorrectCode(Strings.incorrectCode),
    CodeExpired(Strings.codeExpired),
    RestartRequired(Strings.verificationExpired),
    RateLimited(Strings.rateLimited),
    VerificationPending(Strings.verificationPending),
    StorageLocked(Strings.unlockDevice),
    SaveFailed(Strings.saveAccountFailed),
    Unavailable(Strings.somethingWentWrongPleaseTryAgain),
}

class AccountException(val error: AccountError) : Exception(error.name)
