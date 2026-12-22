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

    fun minimumPasswordLength(length: Int) = "Use at least $length characters."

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
}
