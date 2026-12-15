public enum PasswordStrength: Sendable {
    case weak, moderate, strong

    var message: String {
        switch self {
        case .weak: Strings.weakStrength
        case .moderate: Strings.moderateStrength
        case .strong: Strings.strongPassword
        }
    }
}
