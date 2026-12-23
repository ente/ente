enum AccountError: Error, Sendable {
    case accountExists, incorrectPassword, incorrectCode
    case notRegistered, signupIncomplete, identityMismatch
    case unavailable, offline, codeExpired, restartRequired, rateLimited
    case storageLocked, saveFailed, verificationPending

    var message: String {
        switch self {
        case .identityMismatch: Strings.identityMismatch
        case .accountExists: Strings.emailAlreadyRegistered
        case .notRegistered: Strings.emailNotRegistered
        case .signupIncomplete: Strings.signupIncomplete
        case .incorrectPassword: Strings.incorrectPasswordTitle
        case .incorrectCode: Strings.incorrectCode
        case .codeExpired: Strings.codeExpired
        case .restartRequired: Strings.verificationExpired
        case .rateLimited: Strings.rateLimited
        case .storageLocked: Strings.unlockDevice
        case .saveFailed: Strings.saveAccountFailed
        case .verificationPending: Strings.verificationPending
        case .offline: Strings.offline
        case .unavailable: Strings.somethingWentWrongPleaseTryAgain
        }
    }
}
