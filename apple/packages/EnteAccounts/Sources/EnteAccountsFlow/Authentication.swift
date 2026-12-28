import EnteAccounts
import Foundation
import Observation

@available(iOS 17.0, *)
@MainActor
@Observable
public final class Authentication {
    public enum Mode: Sendable { case login, signup }

    public enum Step: Equatable, Sendable {
        case email, password, emailCode, resume(id: String)
        case secondFactor(authenticator: Bool, passkeyURL: URL?)
        case newPassword, retrySave
    }

    public struct State: Sendable {
        public fileprivate(set) var mode: Mode = .login
        public fileprivate(set) var step: Step = .email
        public fileprivate(set) var email = ""
        public fileprivate(set) var password = ""
        public fileprivate(set) var confirmation = ""
        public fileprivate(set) var agreedToTerms = false
        public fileprivate(set) var code = ""
        public fileprivate(set) var busy = false
        public fileprivate(set) var error: AccountError?
        public fileprivate(set) var codesResent = 0

        public var passwordTooShort: Bool { password.unicodeScalars.count < minimumPasswordLength }
        public var editable: Bool { !busy && error != .restartRequired }
        public var fieldError: String? {
            switch (step, error) {
            case (.email, .notRegistered), (.email, .accountExists), (.email, .signupIncomplete),
                (.password, .incorrectPassword), (.emailCode, .incorrectCode),
                (.emailCode, .codeExpired), (.secondFactor(true, _), .incorrectCode):
                error?.message
            default: nil
            }
        }
    }

    public nonisolated static let minimumPasswordLength = 12
    public var mode: Mode { state.mode }
    public let allowsSignup: Bool
    public private(set) var resumedID: String?
    public private(set) var state: State
    private let flow: RustAuthentication
    private let server: String?
    private let finish: (Authentication) -> Void
    private var task: Task<Void, Never>?

    public init(
        store: LoginStore, server: String?, allowsSignup: Bool, mode: Mode = .login,
        email: String = "", finish: @escaping (Authentication) -> Void
    ) {
        self.flow = store.authFlow()
        self.server = server
        self.finish = finish
        self.allowsSignup = allowsSignup
        self.state = State(mode: mode, email: email)
    }

    public var returnsToEmail: Bool {
        guard resumedID == nil else { return false }
        switch state.step {
        case .password, .emailCode, .secondFactor: return true
        case .email, .resume, .newPassword, .retrySave: return false
        }
    }

    public var needsOtherMode: Bool {
        allowsSignup && state.step == .email
            && (state.error == .notRegistered || state.error == .accountExists)
    }

    public var canSubmit: Bool {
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
        case .retrySave, .resume: return true
        }
    }

    public func updateEmail(_ value: String) {
        if state.step == .email { edit { $0.email = value } }
    }
    public func updatePassword(_ value: String) { edit { $0.password = value } }
    public func agreeToTerms(_ value: Bool) { edit { $0.agreedToTerms = value } }
    public func updateConfirmation(_ value: String) { edit { $0.confirmation = value } }

    public func switchMode() {
        guard allowsSignup, state.editable, state.step == .email else { return }
        state = State(mode: mode == .login ? .signup : .login, email: state.email)
    }

    public func updateCode(_ value: String) {
        guard value != state.code else { return }
        edit { $0.code = value }
        if value.count == 6 { submit() }
    }

    public func resume(_ mode: Mode, id: String, email: String) {
        guard state.editable, state.step == .email else { return }
        resumedID = id
        state = State(mode: mode, step: .resume(id: id), email: email)
        submit()
    }

    public func submit() {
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

    public func checkPasskey() {
        guard state.editable, case .secondFactor(_, .some) = state.step else { return }
        send { [flow] in try await flow.pollPasskey() }
    }

    public func resendCode() {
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

    public func retire() {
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

@available(iOS 17.0, *)
extension Authentication: Equatable {
    public nonisolated static func == (one: Authentication, other: Authentication) -> Bool {
        one === other
    }
}
