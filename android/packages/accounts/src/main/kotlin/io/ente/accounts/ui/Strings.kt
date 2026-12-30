package io.ente.accounts.ui

import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle

internal object Strings {
    private val underline = SpanStyle(textDecoration = TextDecoration.Underline)

    fun signUpTerms(terms: String, privacy: String) = buildAnnotatedString {
        val style = TextLinkStyles(underline)
        append("I agree to the ")
        withLink(LinkAnnotation.Url(terms, style)) { append("terms of service") }
        append(" and ")
        withLink(LinkAnnotation.Url(privacy, style)) { append("privacy policy") }
    }

    fun weHaveSentCode(email: String) = "We have sent a code to $email"

    const val checkInboxAndSpamFolder =
        "Please check your inbox (and spam) to complete verification"
    const val verificationCode = "Verification code"
    const val resendCode = "Resend code"

    fun resendCodeInSeconds(seconds: Int) = "Resend in ${seconds}s"

    const val password = "Password"
    const val confirmPassword = "Confirm password"

    const val passwordsMatch = "Passwords match"
    const val passwordsDontMatch = "Passwords don't match"
    const val weakStrength = "Weak"
    const val moderateStrength = "Moderate"
    const val strongPassword = "Strong password"

    const val enterPasswordToEncrypt = "Enter a password we can use to encrypt your data"
    const val enterNewPasswordToEncrypt = "Enter a new password we can use to encrypt your data"
    val passwordWarning = buildAnnotatedString {
        append("We don't store this password, so if you forget, ")
        withStyle(underline) { append("we cannot decrypt your data") }
    }

    const val signOutFromOtherDevices = "Sign out from other devices"
    const val signOutOtherBody =
        "If you think someone might know your password, you can force all other devices using your account to sign out."
    const val doNotSignOut = "Do not sign out"
    const val signOutOtherDevices = "Sign out other devices"

    const val recoveryKeyOnForgotPassword =
        "If you forget your password, the only way you can recover your data is with this key."
    const val recoveryKeySaveDescription =
        "We don't store this key, please save this 24 word key in a safe place."
    const val copyKey = "Copy"
    const val keyCopied = "Copied"
    const val saveKey = "Save"

    const val back = "Back"
    const val close = "Close"
    const val continueLabel = "Continue"
    const val retry = "Retry"
    const val verify = "Verify"
    const val goBack = "Go back"
    const val startAgain = "Start again"

    const val signInAgain = "Sign in again"
    const val loginToEnte = "Login to Ente"
    const val logIn = "Log in"
    const val signUp = "Sign up"
    const val emailHint = "Enter your email address"
    const val passwordHint = "Enter your password"
    const val createAccountTitle = "Create an Ente account"
    const val createAccount = "Create account"
    const val createPassword = "Create password"
    const val noAccount = "Don't have an account?"
    const val haveAccount = "Already have an account?"

    fun minimumPasswordLength(length: Int) = "Use at least $length characters."

    const val verifyEmail = "Verify email"
    const val codeResent = "Code resent!"
    const val twoFactorTitle = "Two-factor authentication"
    const val twoFactorHint = "Enter the 6-digit code from your authenticator app"
    const val passkeyVerify = "Verify with passkey"
    const val passkeyInstructions = "Complete verification in your browser, then return here."
    const val checkStatus = "Check status"

    const val recoveryKey = "Recovery key"
    const val recoveryKeyQuestion = "Have you saved your recovery key?"
    const val confirmSavedRecoveryKey = "I have saved my recovery key"
    const val shareRecoveryKey = "Save recovery key"

    const val finishSignup = "Finish creating your account"
    const val resumeSignup = "Resume signup"
    const val discardSignup = "Discard signup"

    fun discardSignupFor(email: String) = "Discard saved signup for $email?"

    const val discardSignupDescription =
        "This clears the saved setup on this device. It does not delete the account."
    const val saveAccount = "Save account"
    const val retrySaving = "Retry saving"
    const val retrySavingDescription = "We couldn't finish saving your account. Please try again."

    const val identityMismatch = "This account does not match the saved login."
    const val accountExists = "An account with this email already exists. Please log in."
    const val notRegistered = "No account found for this email. Please sign up."
    const val signupIncomplete = "Finish creating this account before logging in."
    const val incorrectPassword = "Incorrect password"
    const val incorrectCode = "Incorrect code"
    const val codeExpired = "This code has expired. Request a new code."
    const val restartRequired = "Verification has expired. Please start again."
    const val rateLimited = "Too many attempts. Please try again later."
    const val verificationPending = "Verification is still pending"
    const val offline = "Can't reach Ente. Check your connection and try again."
    const val unavailable = "Something went wrong, please try again"

    const val storageLocked = "Unlock your device and try again."
    const val saveFailed = "Unable to save your account on this device. Please try again."
    const val damagedLogin = "This saved login is damaged."
    const val corruptStorage = "Couldn't open saved accounts on this device."
    const val storageUnavailable = "Unable to access the saved accounts. Please try again."
}
