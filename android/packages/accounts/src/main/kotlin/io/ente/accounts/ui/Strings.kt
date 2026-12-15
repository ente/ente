package io.ente.accounts.ui

internal object Strings {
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
}
