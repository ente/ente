import EnteAccounts
import Foundation
import Observation

@MainActor
@Observable
final class Authentication {
    enum Mode: Sendable { case login, signup }

    enum Step: Equatable, Sendable {
        case email, password, emailCode, resume(id: String)
        case secondFactor(authenticator: Bool, passkeyURL: URL?)
        case newPassword, retrySave
    }

    struct State: Sendable {
        fileprivate(set) var mode: Mode = .login
        fileprivate(set) var step: Step = .email
        fileprivate(set) var email = ""
        fileprivate(set) var password = ""
        fileprivate(set) var confirmation = ""
        fileprivate(set) var agreedToTerms = false
        fileprivate(set) var code = ""
        fileprivate(set) var busy = false
        fileprivate(set) var error: AccountError?
        fileprivate(set) var codesResent = 0

        var passwordTooShort: Bool { password.unicodeScalars.count < minimumPasswordLength }
        var editable: Bool { !busy && error != .restartRequired }
        var fieldError: String? {
            switch (step, error) {
            case (.email, .notRegistered), (.email, .accountExists), (.email, .signupIncomplete),
                (.password, .incorrectPassword), (.emailCode, .incorrectCode),
                (.emailCode, .codeExpired), (.secondFactor(true, _), .incorrectCode):
                error?.message
            default: nil
            }
        }
    }

    nonisolated static let minimumPasswordLength = 12
    var mode: Mode { state.mode }
    let allowsSignup: Bool
    private(set) var resumedID: String?
    private(set) var state: State
    private let flow: RustAuthentication
    private let server: String?
    private let finish: (Authentication) -> Void
    private var task: Task<Void, Never>?

    init(
        store: any LoginVault, server: String?, allowsSignup: Bool, mode: Mode = .login,
        email: String = "", finish: @escaping (Authentication) -> Void
    ) {
        self.flow = store.authFlow()
        self.server = server
        self.finish = finish
        self.allowsSignup = allowsSignup
        self.state = State(mode: mode, email: email)
    }

    var returnsToEmail: Bool {
        guard resumedID == nil else { return false }
        switch state.step {
        case .password, .emailCode, .secondFactor: return true
        case .email, .resume, .newPassword, .retrySave: return false
        }
    }

    var needsOtherMode: Bool {
        allowsSignup && state.step == .email
            && (state.error == .notRegistered || state.error == .accountExists)
    }

    var canSubmit: Bool {
        guard state.error != .restartRequired else { return false }
        switch state.step {
        case .email:
            let email = state.email.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = email.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
                && !email.contains(where: \.isWhitespace)
                && (mode == .login || state.agreedToTerms)
        case .password: return !state.password.isEmpty
        case .emailCode: return state.code.count == 6
        case .secondFactor(let authenticator, _): return !authenticator || state.code.count == 6
        case .newPassword:
            return !state.passwordTooShort && state.password == state.confirmation
        case .retrySave: return true
        case .resume: return true
        }
    }

    func updateEmail(_ value: String) {
        if state.step == .email { edit { $0.email = value } }
    }
    func updatePassword(_ value: String) {
        edit { $0.password = value }
    }
    func agreeToTerms(_ value: Bool) { edit { $0.agreedToTerms = value } }
    func switchMode() {
        guard allowsSignup, state.editable, state.step == .email else { return }
        state = State(mode: mode == .login ? .signup : .login, email: state.email)
    }
    func updateConfirmation(_ value: String) { edit { $0.confirmation = value } }
    func updateCode(_ value: String) {
        guard value != state.code else { return }
        edit { $0.code = value }
        if value.count == 6 { submit() }
    }

    func resume(_ mode: Mode, id: String, email: String) {
        guard state.editable, state.step == .email else { return }
        resumedID = id
        state = State(mode: mode, step: .resume(id: id), email: email)
        submit()
    }

    func submit() {
        guard !state.busy, canSubmit else { return }
        let current = state
        if current.step == .email {
            state.email = current.email.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        send { [flow, server, state] in
            switch state.step {
            case .email:
                if state.mode == .login {
                    return try await flow.login(email: state.email, server: server)
                }
                return try await flow.signup(email: state.email, server: server)
            case .resume(let id):
                if state.mode == .login { return try await flow.reauthenticate(id: id) }
                return try await flow.resumeSignup(id: id)
            case .password, .newPassword:
                return try await flow.submitPassword(password: state.password)
            case .emailCode, .secondFactor(true, _):
                return try await flow.submitCode(code: state.code)
            case .secondFactor(false, _): return try await flow.pollPasskey()
            case .retrySave: return try await flow.retrySave()
            }
        }
    }

    func checkPasskey() {
        guard state.editable, case .secondFactor(_, .some) = state.step else { return }
        send { [flow] in try await flow.pollPasskey() }
    }

    func resendCode() {
        guard state.editable, state.step == .emailCode else { return }
        var next = state
        next.busy = true
        next.error = nil
        next.code = ""
        state = next
        task = Task {
            do {
                try await flow.resendCode()
                try Task.checkCancellation()
                var next = state
                next.busy = false
                next.codesResent += 1
                state = next
            } catch {
                guard !Task.isCancelled else { return }
                var next = state
                next.busy = false
                next.error = (error as? AuthenticationError)?.accountError ?? .unavailable
                state = next
            }
        }
    }

    func retire() {
        task?.cancel()
        flow.cancel()
    }

    private func edit(_ change: (inout State) -> Void) {
        guard state.editable else { return }
        var next = state
        change(&next)
        next.error = nil
        state = next
    }

    private func send(_ operation: @escaping @Sendable () async throws -> AuthenticationStep) {
        var next = state
        next.busy = true
        next.error = nil
        state = next
        task = Task {
            do {
                let result = try await operation()
                try Task.checkCancellation()
                let step: Step
                switch result {
                case .emailCode: step = .emailCode
                case .password: step = mode == .signup ? .newPassword : .password
                case .secondFactor(let totp, let url):
                    step = .secondFactor(
                        authenticator: totp, passkeyURL: url.flatMap(URL.init(string:)))
                case .waiting: throw AccountError.verificationPending
                case .retrySave: step = .retrySave
                case .complete:
                    finish(self)
                    return
                }
                state = State(mode: mode, step: step, email: state.email)
            } catch {
                guard !Task.isCancelled else { return }
                var next = state
                next.busy = false
                next.error =
                    (error as? AuthenticationError)?.accountError
                    ?? (error as? AccountError) ?? .unavailable
                if next.error == .incorrectCode { next.code = "" }
                state = next
            }
        }
    }
}

extension AuthenticationError {
    var accountError: AccountError {
        switch self {
        case .IdentityMismatch: .identityMismatch
        case .IncorrectPassword: .incorrectPassword
        case .IncorrectCode: .incorrectCode
        case .CodeExpired: .codeExpired
        case .Cancelled, .RestartRequired: .restartRequired
        case .RateLimited: .rateLimited
        case .Storage: .saveFailed
        case .Locked: .storageLocked
        case .AccountExists: .accountExists
        case .NotRegistered: .notRegistered
        case .SignupIncomplete: .signupIncomplete
        case .Offline: .offline
        case .Corrupt, .DamagedLogin, .InvalidState, .Unavailable: .unavailable
        }
    }
}

extension Authentication: Equatable {
    nonisolated static func == (one: Authentication, other: Authentication) -> Bool {
        one === other
    }
}
