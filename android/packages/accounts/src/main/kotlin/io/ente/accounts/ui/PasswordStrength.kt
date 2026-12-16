package io.ente.accounts.ui

public enum class PasswordStrength(internal val message: String) {
    Weak(Strings.weakStrength),
    Moderate(Strings.moderateStrength),
    Strong(Strings.strongPassword),
}
