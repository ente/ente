import EnteAccounts
import Foundation

public enum AccountError: Error, Sendable {
    case accountExists, incorrectPassword, incorrectCode
    case notRegistered, signupIncomplete, identityMismatch
    case unavailable, offline, codeExpired, restartRequired, rateLimited
    case storageLocked, saveFailed, verificationPending

    public var message: String {
        switch self {
        case .identityMismatch: FlowStrings.identityMismatch
        case .accountExists: FlowStrings.emailAlreadyRegistered
        case .notRegistered: FlowStrings.emailNotRegistered
        case .signupIncomplete: FlowStrings.signupIncomplete
        case .incorrectPassword: FlowStrings.incorrectPasswordTitle
        case .incorrectCode: FlowStrings.incorrectCode
        case .codeExpired: FlowStrings.codeExpired
        case .restartRequired: FlowStrings.verificationExpired
        case .rateLimited: FlowStrings.rateLimited
        case .storageLocked: FlowStrings.unlockDevice
        case .saveFailed: FlowStrings.saveAccountFailed
        case .verificationPending: FlowStrings.verificationPending
        case .offline: FlowStrings.offline
        case .unavailable: FlowStrings.somethingWentWrong
        }
    }
}

public extension AuthenticationError {
    var accountError: AccountError {
        switch self {
        case .IdentityMismatch: .identityMismatch
        case .IncorrectPassword: .incorrectPassword
        case .IncorrectCode: .incorrectCode
        case .CodeExpired: .codeExpired
        case .Cancelled, .RestartRequired: .restartRequired
        case .RateLimited: .rateLimited
        case .Storage: .saveFailed
        case .Locked: .storageLocked
        case .AccountExists: .accountExists
        case .NotRegistered: .notRegistered
        case .SignupIncomplete: .signupIncomplete
        case .Offline: .offline
        case .Corrupt, .DamagedLogin, .InvalidState, .Unavailable: .unavailable
        }
    }

    var storageMessage: String {
        switch self {
        case .Locked: FlowStrings.unlockDevice
        case .DamagedLogin: FlowStrings.damagedLogin
        case .Corrupt: FlowStrings.savedAccountsDamaged
        default: FlowStrings.savedAccountsUnavailable
        }
    }
}

enum FlowStrings {
    static let back = "Back"
    static let close = "Close"
    static let continueLabel = "Continue"
    static let retry = "Retry"
    static let verify = "Verify"
    static let goBack = "Go back"
    static let startAgain = "Start again"

    static let logInAgain = "Sign in again"
    static let loginToEnte = "Login to Ente"
    static let logInLabel = "Log in"
    static let signUp = "Sign up"
    static let emailHint = "Enter your email address"
    static let enterYourPasswordHint = "Enter your password"
    static let createAccountTitle = "Create an Ente account"
    static let createAccount = "Create account"
    static let createPassword = "Create password"
    static func minimumPasswordLength(_ length: Int) -> String {
        "Use at least \(length) characters."
    }

    static let verifyEmail = "Verify email"
    static let verificationCode = "Verification code"
    static let codeResent = "Code resent!"
    static let twoFactorAuthTitle = "Two-factor authentication"
    static let enterCodeHint = "Enter the 6-digit code from your authenticator app"
    static let verifyWithPasskey = "Verify with passkey"
    static let passkeyInstructions = "Complete verification in your browser, then return here."
    static let checkStatus = "Check status"

    static let recoveryKey = "Recovery key"
    static let recoveryKeyOnForgotPassword =
        "If you forget your password, the only way you can recover your data is with this key."
    static let savedRecoveryKeyQuestion = "Have you saved your recovery key?"
    static let confirmSavedRecoveryKey = "I have saved my recovery key"

    static let finishSignup = "Finish creating your account"
    static let resumeSignup = "Resume signup"
    static let discardSignup = "Discard signup"
    static func discardSignupFor(_ email: String) -> String {
        "Discard saved signup for \(email)?"
    }
    static let discardSignupDescription =
        "This clears the saved setup on this device. It does not delete the account."
    static let saveAccount = "Save account"
    static let retrySaving = "Retry saving"
    static let retrySavingDescription =
        "We couldn't finish saving your account. Please try again."

    static let identityMismatch = "This account does not match the saved login."
    static let emailAlreadyRegistered =
        "An account with this email already exists. Please log in."
    static let emailNotRegistered = "No account found for this email. Please sign up."
    static let signupIncomplete = "Finish creating this account before logging in."
    static let incorrectPasswordTitle = "Incorrect password"
    static let incorrectCode = "Incorrect code"
    static let codeExpired = "This code has expired. Request a new code."
    static let verificationExpired = "Verification has expired. Please start again."
    static let rateLimited = "Too many attempts. Please try again later."
    static let verificationPending = "Verification is still pending"
    static let offline = "Can't reach Ente. Check your connection and try again."
    static let somethingWentWrong = "Something went wrong, please try again"

    static let unlockDevice = "Unlock your device and try again."
    static let saveAccountFailed = "Unable to save your account on this device. Please try again."
    static let damagedLogin = "This saved login is damaged."
    static let savedAccountsDamaged = "Couldn't open saved accounts on this device."
    static let savedAccountsUnavailable = "Unable to access the saved accounts. Please try again."
}
