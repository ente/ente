enum Strings {
    static let ente = "Ente"

    static let back = "Back"
    static let close = "Close"
    static let cancel = "Cancel"
    static let continueLabel = "Continue"
    static let ok = "OK"
    static let retry = "Retry"
    static let tryAgain = "Try again"
    static let verify = "Verify"
    static let goBack = "Go back"
    static let startAgain = "Start again"

    static let accounts = "Accounts"
    static let addAccount = "Add account"
    static let chooseAccount = "Choose an account"
    static func moreOptions(_ email: String) -> String { "More options for \(email)" }
    static func switchTo(_ email: String) -> String { "Switch to \(email)" }
    static func logInAgainAs(_ email: String) -> String { "Log in again as \(email)" }

    static let openSettings = "Open Settings"
    static let askTitle = "See the photos on this iPhone"
    static let askMessage = "Browse your library without uploading it to Ente."
    static let accessOffTitle = "Photo access is off"
    static let accessOffMessage = "Turn it on in Settings to see the photos on this iPhone."
    static let restrictedMessage = "Photo access is restricted on this iPhone."
    static let nothingSelectedTitle = "No photos selected"
    static let noPhotosTitle = "No photos yet"
    static let noPhotosMessage = "Photos you take or save on this iPhone show up here."
    static let galleryFailedTitle = "Couldn't load your photos"
    static let selectPhotos = "Select photos"
    static let showingSelected = "Showing selected photos"
    static let gridSize = "Grid size"
    static let largeTiles = "Large"
    static let mediumTiles = "Medium"
    static let smallTiles = "Small"
    static let photo = "Photo"
    static let video = "Video"
    static let playVideo = "Play video"
    static let previousPhoto = "Previous"
    static let nextPhoto = "Next"
    static let unavailable = "Preview unavailable"
    static let cloudUnavailable = "Connect to the internet to load this item from iCloud."

    static let appearance = "Appearance"
    static let systemTheme = "System"
    static let lightTheme = "Light"
    static let darkTheme = "Dark"
    static let activeSessions = "Active sessions"
    static let thisDevice = "This device"
    static func lastActive(_ date: String) -> String { "Last active \(date)" }
    static let sessionExpired = "Session expired"
    static let logInAgain = "Log in again"
    static let logout = "Log out"
    static let remove = "Remove"
    static func removeDamagedLogin(_ email: String) -> String {
        "The saved login for \(email) is damaged. Remove it from this device?"
    }
    static func logOutOf(_ email: String) -> String { "Log out of \(email)?" }
    static let revocationFailed = "Signed out locally. Check active sessions on another device."

    static let loginToEnte = "Login to Ente"
    static let logInLabel = "Log in"
    static let signUp = "Sign up"
    static let alreadyHaveAnAccount = "Already have an account?"
    static let dontHaveAnAccount = "Don't have an account?"
    static let emailHint = "Enter your email address"
    static let enterYourPasswordHint = "Enter your password"
    static let createAccountTitle = "Create an account"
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
    static let showRecoveryKey = "Show recovery key"
    static let recoveryKeyUnavailable = "Could not show recovery key"

    static let finishSignup = "Finish creating your account"
    static let resumeSignup = "Resume signup"
    static let logInInstead = "Log in instead"
    static let discardSignup = "Discard signup"
    static func discardSignupFor(_ email: String) -> String { "Discard saved signup for \(email)?" }
    static let discardSignupDescription =
        "This clears the saved setup on this device. It does not delete the account."
    static let saveAccount = "Save account"
    static let retrySaving = "Retry saving"
    static let retrySavingDescription =
        "We couldn't finish saving your account. Please try again."

    static let identityMismatch = "This account does not match the saved login."
    static let emailAlreadyRegistered = "An account with this email already exists. Please log in."
    static let emailNotRegistered = "No account found for this email. Please sign up."
    static let signupIncomplete = "Finish creating this account before logging in."
    static let incorrectPasswordTitle = "Incorrect password"
    static let incorrectCode = "Incorrect code"
    static let codeExpired = "This code has expired. Request a new code."
    static let verificationExpired = "Verification has expired. Please start again."
    static let rateLimited = "Too many attempts. Please try again later."
    static let verificationPending = "Verification is still pending"
    static let offline = "Can't reach Ente. Check your connection and try again."
    static let somethingWentWrongPleaseTryAgain = "Something went wrong, please try again"

    static let unlockDevice = "Unlock your device and try again."
    static let saveAccountFailed = "Unable to save your account on this device. Please try again."
    static let damagedLogin = "This saved login is damaged."
    static let savedAccountsDamaged = "Couldn’t open saved accounts on this device."
    static let savedAccountsUnavailable = "Unable to access the saved accounts. Please try again."
}
