import Foundation

enum Strings {
    static let back = String(localized: "Back")
    static let close = String(localized: "Close")
    static let continueLabel = String(localized: "Continue")
    static let retry = String(localized: "Retry")
    static let verify = String(localized: "Verify")
    static let goBack = String(localized: "Go back")
    static let startAgain = String(localized: "Start again")

    static let logInAgain = String(localized: "Sign in again")
    static let loginToEnte = String(localized: "Login to Ente")
    static let logInLabel = String(localized: "Log in")
    static let signUp = String(localized: "Sign up")
    static let emailHint = String(localized: "Enter your email address")
    static let enterYourPasswordHint = String(localized: "Enter your password")
    static let createAccountTitle = String(localized: "Create an Ente account")
    static let createAccount = String(localized: "Create account")
    static let createPassword = String(localized: "Create password")
    static func minimumPasswordLength(_ length: Int) -> String {
        String(localized: "Use at least \(length) characters.")
    }

    static let verifyEmail = String(localized: "Verify email")
    static let verificationCode = String(localized: "Verification code")
    static let codeResent = String(localized: "Code resent!")
    static let twoFactorAuthTitle = String(localized: "Two-factor authentication")
    static let enterCodeHint = String(
        localized: "Enter the 6-digit code from your authenticator app")
    static let verifyWithPasskey = String(localized: "Verify with passkey")
    static let passkeyInstructions = String(
        localized: "Complete verification in your browser, then return here.")
    static let checkStatus = String(localized: "Check status")

    static let recoveryKey = String(localized: "Recovery key")
    static let recoveryKeyOnForgotPassword = String(
        localized:
            "If you forget your password, the only way you can recover your data is with this key.")
    static let recoveryKeySaveDescription = String(
        localized: "We don't store this key, please save this 24 word key in a safe place.")
    static let copyKey = String(localized: "Copy")
    static let keyCopied = String(localized: "Copied")
    static let saveKey = String(localized: "Save")
    static let savedRecoveryKeyQuestion = String(localized: "Have you saved your recovery key?")
    static let confirmSavedRecoveryKey = String(localized: "I have saved my recovery key")

    static let finishSignup = String(localized: "Finish creating your account")
    static let resumeSignup = String(localized: "Resume signup")
    static let discardSignup = String(localized: "Discard signup")
    static func discardSignupFor(_ email: String) -> String {
        String(localized: "Discard saved signup for \(email)?")
    }
    static let discardSignupDescription = String(
        localized: "This clears the saved setup on this device. It does not delete the account.")
    static let saveAccount = String(localized: "Save account")
    static let retrySaving = String(localized: "Retry saving")
    static let retrySavingDescription = String(
        localized: "We couldn't finish saving your account. Please try again.")

    static let identityMismatch = String(
        localized: "This account does not match the saved login.")
    static let emailAlreadyRegistered = String(
        localized: "An account with this email already exists. Please log in.")
    static let emailNotRegistered = String(
        localized: "No account found for this email. Please sign up.")
    static let signupIncomplete = String(
        localized: "Finish creating this account before logging in.")
    static let incorrectPasswordTitle = String(localized: "Incorrect password")
    static let incorrectCode = String(localized: "Incorrect code")
    static let codeExpired = String(localized: "This code has expired. Request a new code.")
    static let verificationExpired = String(
        localized: "Verification has expired. Please start again.")
    static let rateLimited = String(localized: "Too many attempts. Please try again later.")
    static let verificationPending = String(localized: "Verification is still pending")
    static let offline = String(
        localized: "Can't reach Ente. Check your connection and try again.")
    static let somethingWentWrongPleaseTryAgain = String(
        localized: "Something went wrong, please try again")

    static let unlockDevice = String(localized: "Unlock your device and try again.")
    static let saveAccountFailed = String(
        localized: "Unable to save your account on this device. Please try again.")
    static let damagedLogin = String(localized: "This saved login is damaged.")
    static let savedAccountsDamaged = String(
        localized: "Couldn't open saved accounts on this device.")
    static let savedAccountsUnavailable = String(
        localized: "Unable to access the saved accounts. Please try again.")
}
