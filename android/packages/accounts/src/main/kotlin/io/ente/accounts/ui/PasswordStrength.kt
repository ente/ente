package io.ente.accounts.ui

public enum class PasswordStrength(internal val message: String) {
    Weak("Weak"),
    Moderate("Moderate"),
    Strong("Strong password"),
}
