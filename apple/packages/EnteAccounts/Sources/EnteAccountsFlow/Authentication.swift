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
        public var emailError: String? {
            switch (step, error) {
            case (.email, .notRegistered), (.email, .accountExists), (.email, .signupIncomplete):
                error?.message
            default: nil
            }
        }
        public var passwordError: String? {
            switch (step, mode, error) {
            case (.password, _, .incorrectPassword), (.email, .login, .incorrectPassword):
                error?.message
            default: nil
            }
        }
        public var fieldError: String? {
            switch (step, error) {
            case (.email, _): emailError ?? passwordError
            case (.password, _): passwordError
            case (.emailCode, .incorrectCode), (.emailCode, .codeExpired),
                (.secondFactor(true, _), .incorrectCode):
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
    private let store: LoginStore
    private var flow: RustAuthentication
    private var startedEmail: String?
    private var pendingPassword: String?
    private let server: String?
    private let finish: (Authentication) -> Void
    private var task: Task<Void, Never>?

    public init(
        store: LoginStore, server: String?, allowsSignup: Bool, mode: Mode = .login,
        email: String = "", finish: @escaping (Authentication) -> Void
    ) {
        self.store = store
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
                && (mode == .login ? !state.password.isEmpty : state.agreedToTerms)
        case .password: return !state.password.isEmpty
        case .emailCode: return state.code.count == 6
        case .secondFactor(let authenticator, _): return !authenticator || state.code.count == 6
        case .newPassword:
            return !state.passwordTooShort
                && state.password.utf8.elementsEqual(state.confirmation.utf8)
        case .retrySave, .resume: return true
        }
    }

    public func updateEmail(_ value: String) {
        guard state.editable, state.step == .email else { return }
        if startedEmail != nil,
            value.trimmingCharacters(in: .whitespacesAndNewlines) != startedEmail
        {
            resetFlow()
        }
        edit { $0.email = value }
    }
    public func updatePassword(_ value: String) { edit { $0.password = value } }
    public func agreeToTerms(_ value: Bool) { edit { $0.agreedToTerms = value } }
    public func updateConfirmation(_ value: String) { edit { $0.confirmation = value } }

    public func switchMode() {
        guard allowsSignup, state.editable, state.step == .email else { return }
        resetFlow()
        state = State(mode: mode == .login ? .signup : .login, email: state.email)
    }

    public func updateCode(_ value: String) {
        guard value != state.code else { return }
        edit { $0.code = value }
        if value.count == 6 { submit() }
    }

    public func resume(_ mode: Mode, id: String, email: String) {
        guard state.editable, state.step == .email else { return }
        if startedEmail != nil || pendingPassword != nil { resetFlow() }
        resumedID = id
        state = State(mode: mode, step: .resume(id: id), email: email)
        submit()
    }

    public func submit() {
        guard !state.busy, canSubmit else { return }
        var current = state
        if current.step == .email {
            current.email = current.email.trimmingCharacters(in: .whitespacesAndNewlines)
            state.email = current.email
            if current.mode == .login {
                submitLogin(email: current.email, password: current.password)
                return
            }
        }
        let snapshot = current
        let activeFlow = flow
        let server = server
        send {
            switch snapshot.step {
            case .email:
                return try await activeFlow.signup(email: snapshot.email, server: server)
            case .resume(let id):
                if snapshot.mode == .login { return try await activeFlow.reauthenticate(id: id) }
                return try await activeFlow.resumeSignup(id: id)
            case .password, .newPassword:
                return try await activeFlow.submitPassword(password: snapshot.password)
            case .emailCode, .secondFactor(true, _):
                return try await activeFlow.submitCode(code: snapshot.code)
            case .secondFactor(false, _): return try await activeFlow.pollPasskey()
            case .retrySave: return try await activeFlow.retrySave()
            }
        }
    }

    public func checkPasskey() {
        guard state.editable, case .secondFactor(_, .some) = state.step else { return }
        let activeFlow = flow
        send { try await activeFlow.pollPasskey() }
    }

    public func resendCode() {
        guard state.editable, state.step == .emailCode else { return }
        var next = state
        next.busy = true
        next.error = nil
        next.code = ""
        state = next
        let activeFlow = flow
        task = Task {
            do {
                try await activeFlow.resendCode()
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
        startedEmail = nil
        pendingPassword = nil
    }

    private func resetFlow() {
        flow.cancel()
        flow = store.authFlow()
        startedEmail = nil
        pendingPassword = nil
    }

    private func edit(_ change: (inout State) -> Void) {
        guard state.editable else { return }
        var next = state
        change(&next)
        next.error = nil
        state = next
    }

    private func startLogin(email: String, password: String) async throws -> AuthenticationStep? {
        if startedEmail != nil { resetFlow() }
        let activeFlow = flow
        let first = try await activeFlow.login(email: email, server: server)
        try Task.checkCancellation()
        guard case .password = first else {
            if case .emailCode = first { pendingPassword = password }
            await apply(first)
            return nil
        }
        startedEmail = email
        let result = try await activeFlow.submitPassword(password: password)
        try Task.checkCancellation()
        return result
    }

    private func submitLogin(email: String, password: String) {
        var next = state
        next.busy = true
        next.error = nil
        state = next
        task = Task {
            do {
                let reused = startedEmail == email
                let result: AuthenticationStep
                if !reused {
                    guard let next = try await startLogin(email: email, password: password) else {
                        return
                    }
                    result = next
                } else {
                    do {
                        let activeFlow = flow
                        let step = try await activeFlow.submitPassword(password: password)
                        try Task.checkCancellation()
                        result = step
                    } catch AuthenticationError.RestartRequired {
                        try Task.checkCancellation()
                        guard let next = try await startLogin(email: email, password: password)
                        else { return }
                        result = next
                    }
                }
                startedEmail = nil
                await apply(result)
            } catch {
                guard !Task.isCancelled else { return }
                if case AuthenticationError.IdentityMismatch = error { startedEmail = nil }
                if case AuthenticationError.RestartRequired = error { startedEmail = nil }
                fail(error)
            }
        }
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
                await apply(result)
            } catch {
                guard !Task.isCancelled else { return }
                fail(error)
            }
        }
    }

    private func apply(_ result: AuthenticationStep) async {
        if case .password = result, mode == .login, let savedPassword = pendingPassword {
            pendingPassword = nil
            do {
                let activeFlow = flow
                let unlocked = try await activeFlow.submitPassword(password: savedPassword)
                try Task.checkCancellation()
                await apply(unlocked)
            } catch {
                guard !Task.isCancelled else { return }
                let accountError =
                    (error as? AuthenticationError)?.accountError
                    ?? (error as? AccountError) ?? .unavailable
                state = State(mode: mode, step: .password, email: state.email, error: accountError)
            }
            return
        }
        let step: Step
        switch result {
        case .emailCode: step = .emailCode
        case .password: step = mode == .signup ? .newPassword : .password
        case .secondFactor(let totp, let url):
            step = .secondFactor(authenticator: totp, passkeyURL: url.flatMap(URL.init(string:)))
        case .waiting:
            fail(AccountError.verificationPending)
            return
        case .retrySave: step = .retrySave
        case .complete:
            startedEmail = nil
            pendingPassword = nil
            finish(self)
            return
        }
        state = State(mode: mode, step: step, email: state.email)
    }

    private func fail(_ error: Error) {
        var next = state
        next.busy = false
        next.error =
            (error as? AuthenticationError)?.accountError
            ?? (error as? AccountError) ?? .unavailable
        if next.error == .incorrectCode { next.code = "" }
        state = next
    }
}

@available(iOS 17.0, *)
extension Authentication: Equatable {
    public nonisolated static func == (one: Authentication, other: Authentication) -> Bool {
        one === other
    }
}
