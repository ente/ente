enum Strings {
    static func weHaveSentCode(email: String) -> String { "We have sent a code to \(email)" }
    static let checkInboxAndSpamFolder =
        "Please check your inbox (and spam) to complete verification"
    static let verificationCode = "Verification code"
    static let resendCode = "Resend code"
    static func resendCodeInSeconds(seconds: Int) -> String { "Resend in \(seconds)s" }

    static let password = "Password"
    static let confirmPassword = "Confirm password"
    static let passwordsMatch = "Passwords match"
    static let passwordsDontMatch = "Passwords don't match"
    static let weakStrength = "Weak"
    static let moderateStrength = "Moderate"
    static let strongPassword = "Strong password"
}
