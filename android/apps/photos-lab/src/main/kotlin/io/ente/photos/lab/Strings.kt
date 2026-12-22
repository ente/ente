package io.ente.photos.lab

internal object Strings {
    const val back = "Back"
    const val cancel = "Cancel"
    const val continueLabel = "Continue"
    const val dismiss = "Dismiss"
    const val done = "Done"
    const val ok = "OK"
    const val retry = "Retry"
    const val tryAgain = "Try again"
    const val verify = "Verify"
    const val discardChanges = "Discard"
    const val goBack = "Go back"
    const val startAgain = "Start again"

    const val account = "Account"
    const val accounts = "Accounts"
    const val addAccount = "Add account"
    const val openMenu = "Open menu"
    const val closeMenu = "Close menu"
    const val emptyLibrary = "Your library is empty"

    fun signedInAs(email: String) = "Signed in as $email"

    fun switchTo(email: String) = "Switch to $email"

    fun logInAgainAs(email: String) = "Log in again as $email"

    const val settings = "Settings"
    const val appearance = "Appearance"
    const val systemTheme = "System"
    const val lightTheme = "Light"
    const val darkTheme = "Dark"
    const val activeSessions = "Active sessions"
    const val thisDevice = "This device"
    const val sessionExpired = "Session expired"
    const val logInAgain = "Log in again"
    const val logout = "Log out"
    const val remove = "Remove"

    fun damagedLogin(email: String) =
        "The saved login for $email is damaged. Remove it from this device?"

    fun logOutOf(email: String) = "Log out of $email?"

    const val removeLoginDescription = "This removes the saved login from this device."
    const val revocationFailed = "Signed out locally. Check active sessions on another device."

    const val loginToEnte = "Login to Ente"
    const val logInLabel = "Log in"
    const val signUp = "Sign up"
    const val alreadyHaveAnAccount = "Already have an account?"
    const val dontHaveAnAccount = "Don't have an account?"
    const val email = "Email"
    const val emailHint = "Enter your email address"
    const val password = "Password"
    const val enterYourPasswordHint = "Enter your password"
    const val createAccountTitle = "Create an account"
    const val createAccount = "Create account"
    const val createPassword = "Create password"

    fun minimumPasswordLength(length: Int) = "Use at least $length characters."

    const val accountReady = "Account ready"
    const val allSet = "You're all set"

    const val verifyEmail = "Verify email"
    const val verificationCode = "Verification code"
    const val codeResent = "Code resent!"
    const val twoFactorAuthTitle = "Two-factor authentication"
    const val enterCodeHint = "Enter the 6-digit code from your authenticator app"
    const val verifyWithPasskey = "Verify with passkey"
    const val passkeyInstructions = "Complete verification in your browser, then return here."
    const val checkStatus = "Check status"

    const val recoveryKey = "Recovery key"
    const val recoveryKeyOnForgotPassword =
        "If you forget your password, the only way you can recover your data is with this key."
    const val savedRecoveryKeyQuestion = "Have you saved your recovery key?"
    const val confirmSavedRecoveryKey = "I have saved my recovery key"
    const val showRecoveryKey = "Show recovery key"
    const val shareRecoveryKey = "Share recovery key"
    const val recoveryKeyUnavailable = "Could not show recovery key"
    const val devicePasscodeRequired = "Make sure a device passcode is set and try again."

    const val finishSignup = "Finish creating your account"
    const val resumeSignup = "Resume signup"
    const val logInInstead = "Log in instead"
    const val discardSignup = "Discard signup"

    fun discardSignupFor(email: String) = "Discard saved signup for $email?"

    const val discardSignupDescription =
        "This clears the saved setup on this device. It does not delete the account."
    const val saveAccount = "Save account"
    const val retrySaving = "Retry saving"
    const val retrySavingDescription =
        "We couldn’t save your account on this device. Try saving again."

    const val identityMismatch = "This account does not match the saved login."
    const val emailAlreadyRegistered = "An account with this email already exists. Please log in."
    const val emailNotRegistered = "No account found for this email. Please sign up."
    const val signupIncomplete = "Finish creating this account before logging in."
    const val incorrectPasswordTitle = "Incorrect password"
    const val incorrectCode = "Incorrect code"
    const val codeExpired = "This code has expired. Request a new code."
    const val verificationExpired = "Verification has expired. Please start again."
    const val rateLimited = "Too many attempts. Please try again later."
    const val verificationPending = "Verification is still pending"
    const val somethingWentWrongPleaseTryAgain = "Something went wrong, please try again"

    const val unlockDevice = "Unlock your device and try again."
    const val saveAccountFailed = "Unable to save your account on this device. Please try again."
    const val savedAccountsDamaged = "The saved accounts could not be decrypted."
    const val savedAccountsUnavailable = "Unable to access the saved accounts. Please try again."
}
