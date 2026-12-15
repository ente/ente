public enum PasswordStrength: Sendable {
    case weak, moderate, strong

    var message: String {
        switch self {
        case .weak: "Weak"
        case .moderate: "Moderate"
        case .strong: "Strong password"
        }
    }
}
