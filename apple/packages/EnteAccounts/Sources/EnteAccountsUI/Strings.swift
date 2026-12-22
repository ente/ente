import SwiftUI

enum Strings {
    static func signUpTerms(terms: URL, privacy: URL) -> AttributedString {
        var termsLink = AttributedString("terms of service")
        termsLink.link = terms
        termsLink.underlineStyle = .single
        var privacyLink = AttributedString("privacy policy")
        privacyLink.link = privacy
        privacyLink.underlineStyle = .single
        return AttributedString("I agree to the ") + termsLink + AttributedString(" and ")
            + privacyLink
    }

    static func weHaveSentCode(email: String) -> String { "We have sent a code to \(email)" }
    static let checkInboxAndSpamFolder =
        "Please check your inbox (and spam) to complete verification"
    static let verificationCode = "Verification code"
    static let resendCode = "Resend code"
    static func resendCodeInSeconds(seconds: Int) -> String { "Resend in \(seconds)s" }

    static let password = "Password"
    static let confirmPassword = "Confirm password"
    static func minimumPasswordLength(_ length: Int) -> String {
        "Use at least \(length) characters."
    }
    static let passwordsMatch = "Passwords match"
    static let passwordsDontMatch = "Passwords don't match"
    static let weakStrength = "Weak"
    static let moderateStrength = "Moderate"
    static let strongPassword = "Strong password"

    static let enterPasswordToEncrypt = "Enter a password we can use to encrypt your data"
    static let enterNewPasswordToEncrypt = "Enter a new password we can use to encrypt your data"
    static let passwordWarning: AttributedString = {
        var warning = AttributedString("we cannot decrypt your data")
        warning.underlineStyle = .single
        return AttributedString("We don't store this password, so if you forget, ") + warning
    }()

    static let signOutFromOtherDevices = "Sign out from other devices"
    static let signOutOtherBody =
        "If you think someone might know your password, you can force all other devices using your account to sign out."
    static let doNotSignOut = "Do not sign out"
    static let signOutOtherDevices = "Sign out other devices"

    static let recoveryKeyOnForgotPassword =
        "If you forget your password, the only way you can recover your data is with this key."
    static let recoveryKeySaveDescription =
        "We don't store this key, please save this 24 word key in a safe place."
    static let copyKey = "Copy"
    static let keyCopied = "Copied"
    static let saveKey = "Save"
}
