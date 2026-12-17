import AuthenticationServices
import LocalAuthentication
import SwiftUI
import ente_auth_autofill_uniffi
#if os(iOS)
  import AuthCore
#endif

final class CredentialProviderViewController: ASCredentialProviderViewController {
  private var model: AutoFillModel?
  private var started = false
  private var completed = false

  #if os(macOS)
    override func loadView() {
      preferredContentSize = NSSize(width: 420, height: 480)
      view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
    }

    override func viewDidDisappear() {
      super.viewDidDisappear()
      model?.cancel()
    }
  #else
    override func viewDidLoad() {
      super.viewDidLoad()
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(handleBackground),
        name: .NSExtensionHostDidEnterBackground,
        object: extensionContext)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      startIfNeeded()
    }

    @objc private func handleBackground() {
      Task { @MainActor [weak self] in
        self?.model?.cancel()
      }
    }
  #endif

  override func prepareOneTimeCodeCredentialList(
    for serviceIdentifiers: [ASCredentialServiceIdentifier]
  ) {
    show(hosts: Self.serviceHosts(serviceIdentifiers), recordID: nil)
  }

  override func provideCredentialWithoutUserInteraction(
    for credentialRequest: any ASCredentialRequest
  ) {
    do {
      guard let configJson = try LockVault.read(key: LockVault.configKey) else {
        extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
        return
      }
      let policy = try parseLockConfig(configJson: configJson)
      guard policy.kind == .none else {
        extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
        return
      }
      guard let data = try AutoFillVault.read() else {
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }
        extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
        return
      }
      let codes = try decodeAutofill(data: data)
      if let recordID = credentialRequest.credentialIdentity.recordIdentifier,
        let code = codes.code(id: recordID, unixMs: Self.currentUnixMillis())
      {
        extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code))
        return
      }
    } catch {
      // Fail closed and let the interactive UI surface the lock or storage state.
    }
    extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
  }

  override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest)
  {
    let identity = credentialRequest.credentialIdentity
    show(hosts: Self.serviceHosts([identity.serviceIdentifier]), recordID: identity.recordIdentifier)
  }

  private func startIfNeeded() {
    guard let model, !started else { return }
    started = true
    Task { await model.start() }
  }

  private func show(hosts: [String], recordID: String?) {
    completed = false
    let model = AutoFillModel(
      recordID: recordID,
      fill: { [weak self] code in
        guard let self, !self.completed else { return }
        self.completed = true
        self.model?.clear()
        self.extensionContext.completeOneTimeCodeRequest(
          using: ASOneTimeCodeCredential(code: code))
      },
      cancel: { [weak self] in
        guard let self, !self.completed else { return }
        self.completed = true
        self.model?.clear()
        self.extensionContext.cancelRequest(withError: ASExtensionError(.userCanceled))
      })
    self.model = model
    let root = AutoFillRootView(hosts: hosts, model: model)
    #if os(macOS)
      let host = NSHostingView(rootView: root.onAppear { [weak self] in self?.startIfNeeded() })
      host.frame = view.bounds
      host.autoresizingMask = [.width, .height]
      view.addSubview(host)
    #else
      let host = UIHostingController(rootView: root)
      addChild(host)
      host.view.frame = view.bounds
      host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(host.view)
      host.didMove(toParent: self)
    #endif
  }

  private static func serviceHosts(_ identifiers: [ASCredentialServiceIdentifier]) -> [String] {
    var seen = Set<String>()
    var hosts: [String] = []
    for identifier in identifiers where identifier.type == .domain || identifier.type == .URL {
      if let host = autofillServiceHost(
        serviceIdentifier: identifier.identifier, isUrl: identifier.type == .URL),
        seen.insert(host).inserted
      {
        hosts.append(host)
      }
    }
    return hosts
  }

  fileprivate static func currentUnixMillis() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
  }
}

@MainActor @Observable
private final class AutoFillModel {
  struct SecretLockState {
    let kind: LockKind
    let pinLength: Int
    let configJson: String
    let codes: AutoFillCodes
    var remainingSeconds: Int
    var verifying: Bool
    var errorMessage: LocalizedStringKey?
  }

  enum Phase {
    case waiting
    case failed(LocalizedStringKey, retry: Bool)
    case secretLock(SecretLockState)
    case ready(AutoFillCodes, authorizedConfig: String)
  }

  var phase = Phase.waiting
  let recordID: String?
  let fill: @MainActor (String) -> Void
  let cancel: @MainActor () -> Void
  private var cooldownTask: Task<Void, Never>?
  private var activeContext: LAContext?
  private var cancelled = false

  init(
    recordID: String?,
    fill: @escaping @MainActor (String) -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.recordID = recordID
    self.fill = fill
    self.cancel = cancel
  }

  func clear() {
    cancelled = true
    activeContext?.invalidate()
    activeContext = nil
    cooldownTask?.cancel()
    cooldownTask = nil
    phase = .waiting
  }

  func start() async {
    guard !cancelled else { return }
    cooldownTask?.cancel()
    phase = .waiting
    let configJson: String?
    let policy: LockPolicyInfo
    do {
      configJson = try LockVault.read(key: LockVault.configKey)
      policy = try configJson.map { try parseLockConfig(configJson: $0) }
        ?? LockPolicyInfo(kind: .none, pinLength: nil)
    } catch {
      phase = .failed("Couldn't read your app lock. Open Ente Auth and try again.", retry: true)
      return
    }
    guard let configJson else {
      phase = .failed(Self.unavailableMessage(), retry: false)
      return
    }

    switch policy.kind {
    case .none:
      guard let codes = readCodes() else { return }
      completeOrShow(codes, authorizedConfig: configJson)
    case .device:
      await unlockWithDevice()
    case .pin, .password:
      guard let codes = readCodes() else { return }
      await prepareSecretLock(
        kind: policy.kind,
        pinLength: Int(policy.pinLength ?? 4),
        configJson: configJson,
        codes: codes)
    }
  }

  func submitSecret(_ secret: String) async {
    guard !cancelled, case .secretLock(var lockState) = phase, !lockState.verifying else { return }
    do {
      guard let currentConfig = try LockVault.read(key: LockVault.configKey) else {
        phase = .failed(Self.unavailableMessage(), retry: false)
        return
      }
      guard currentConfig == lockState.configJson else {
        await start()
        return
      }
      let stateJson = try LockVault.read(key: LockVault.stateKey)
      let attemptInfo = try checkLockAttempts(
        stateJson: stateJson,
        nowMs: LockVault.bootClockMillis(),
        loggedIn: lockState.codes.loggedIn())
      if let clamped = attemptInfo.clampedStateJson {
        try LockVault.write(clamped, key: LockVault.stateKey)
      }
      if attemptInfo.logout {
        wipeAutoFillForLockout()
        return
      }
      guard attemptInfo.canAttempt, let nextState = attemptInfo.nextStateJson else {
        applyCooldown(&lockState, remainingMs: attemptInfo.remainingMs)
        phase = .secretLock(lockState)
        scheduleCooldownTick()
        return
      }
      // Reserve the attempt before Argon2id so closing the extension still counts it.
      try LockVault.write(nextState, key: LockVault.stateKey)
      lockState.verifying = true
      lockState.errorMessage = nil
      phase = .secretLock(lockState)

      let configJson = lockState.configJson
      let verified = try await Task.detached(priority: .userInitiated) {
        try verifyLockSecret(configJson: configJson, secret: secret)
      }.value
      guard !cancelled else { return }

      if verified.matched {
        guard let latestConfig = try LockVault.read(key: LockVault.configKey) else {
          phase = .failed(Self.unavailableMessage(), retry: false)
          return
        }
        guard latestConfig == configJson else {
          await start()
          return
        }
        try LockVault.remove(key: LockVault.stateKey)
        if let replacement = verified.replacementConfigJson {
          try? LockVault.write(replacement, key: LockVault.configKey)
        }
        guard let freshCodes = readCodes() else { return }
        completeOrShow(freshCodes, authorizedConfig: verified.replacementConfigJson ?? configJson)
        return
      }

      let afterFailure = try checkLockAttempts(
        stateJson: nextState,
        nowMs: LockVault.bootClockMillis(),
        loggedIn: lockState.codes.loggedIn())
      if afterFailure.logout {
        wipeAutoFillForLockout()
        return
      }
      lockState.verifying = false
      lockState.errorMessage =
        lockState.kind == .pin ? "Incorrect PIN." : "Incorrect password."
      applyCooldown(&lockState, remainingMs: afterFailure.remainingMs)
      phase = .secretLock(lockState)
      if afterFailure.remainingMs > 0 {
        scheduleCooldownTick()
      }
    } catch {
      guard !cancelled else { return }
      phase = .failed("Couldn't verify your app lock. Open Ente Auth and try again.", retry: true)
    }
  }

  private func prepareSecretLock(
    kind: LockKind,
    pinLength: Int,
    configJson: String,
    codes: AutoFillCodes
  ) async {
    guard !cancelled else { return }
    do {
      let stateJson = try LockVault.read(key: LockVault.stateKey)
      let attemptInfo = try checkLockAttempts(
        stateJson: stateJson,
        nowMs: LockVault.bootClockMillis(),
        loggedIn: codes.loggedIn())
      if let clamped = attemptInfo.clampedStateJson {
        try LockVault.write(clamped, key: LockVault.stateKey)
      }
      if attemptInfo.logout {
        wipeAutoFillForLockout()
        return
      }
      var lockState = SecretLockState(
        kind: kind,
        pinLength: pinLength,
        configJson: configJson,
        codes: codes,
        remainingSeconds: 0,
        verifying: false,
        errorMessage: nil)
      applyCooldown(&lockState, remainingMs: attemptInfo.remainingMs)
      phase = .secretLock(lockState)
      if attemptInfo.remainingMs > 0 {
        scheduleCooldownTick()
      }
    } catch {
      phase = .failed("Couldn't read your app lock. Open Ente Auth and try again.", retry: true)
    }
  }

  private func unlockWithDevice() async {
    guard !cancelled else { return }
    let context = LAContext()
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
      phase = .failed("Set a passcode on this device to unlock Ente Auth.", retry: false)
      return
    }
    activeContext = context
    defer { activeContext = nil }
    do {
      try await context.evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: "Unlock to fill a code")
    } catch let error as LAError
      where [.userCancel, .appCancel, .systemCancel].contains(error.code)
    {
      guard !cancelled else { return }
      return cancel()
    } catch {
      guard !cancelled else { return }
      phase = .failed("Couldn't unlock.", retry: true)
      return
    }
    guard !cancelled else { return }
    let currentConfig: String?
    let currentKind: LockKind
    do {
      currentConfig = try LockVault.read(key: LockVault.configKey)
      currentKind = try currentConfig.map { try parseLockConfig(configJson: $0).kind } ?? .none
    } catch {
      phase = .failed("Couldn't read your app lock. Open Ente Auth and try again.", retry: true)
      return
    }
    guard let currentConfig else {
      phase = .failed(Self.unavailableMessage(), retry: false)
      return
    }
    guard currentKind == .device else {
      await start()
      return
    }
    guard let codes = readCodes() else { return }
    completeOrShow(codes, authorizedConfig: currentConfig)
  }

  private static func unavailableMessage() -> LocalizedStringKey {
    let context = LAContext()
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
      return "Set a passcode on this device to use Ente Auth AutoFill."
    }
    return "Open Ente Auth to make your codes available here."
  }

  private func readCodes() -> AutoFillCodes? {
    do {
      guard let data = try AutoFillVault.read() else {
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }
        phase = .failed(Self.unavailableMessage(), retry: false)
        return nil
      }
      let codes = try decodeAutofill(data: data)
      if codes.isEmpty() {
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }
        phase = .failed("Open Ente Auth to make your codes available here.", retry: false)
        return nil
      }
      return codes
    } catch {
      phase = .failed("Couldn't read your codes. Open Ente Auth and try again.", retry: false)
      return nil
    }
  }

  private func completeOrShow(_ codes: AutoFillCodes, authorizedConfig: String) {
    if let recordID,
      let code = codes.code(id: recordID, unixMs: CredentialProviderViewController.currentUnixMillis())
    {
      fill(code)
      return
    }
    phase = .ready(codes, authorizedConfig: authorizedConfig)
  }

  func select(entryID: String) async {
    guard !cancelled, case .ready(_, let authorizedConfig) = phase else { return }
    let currentConfig: String?
    do {
      currentConfig = try LockVault.read(key: LockVault.configKey)
    } catch {
      phase = .failed("Couldn't read your app lock. Open Ente Auth and try again.", retry: true)
      return
    }
    guard let currentConfig else {
      phase = .failed(Self.unavailableMessage(), retry: false)
      return
    }
    guard currentConfig == authorizedConfig else {
      await start()
      return
    }
    guard let freshCodes = readCodes() else { return }
    if let code = freshCodes.code(
      id: entryID, unixMs: CredentialProviderViewController.currentUnixMillis())
    {
      fill(code)
    } else {
      phase = .ready(freshCodes, authorizedConfig: authorizedConfig)
    }
  }

  private func wipeAutoFillForLockout() {
    cooldownTask?.cancel()
    try? AutoFillVault.remove()
    ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }
    phase = .failed("Too many failed attempts. Open Ente Auth to sign in again.", retry: false)
  }

  private func applyCooldown(_ lockState: inout SecretLockState, remainingMs: Int64) {
    lockState.remainingSeconds = remainingMs > 0 ? Int((remainingMs + 999) / 1000) : 0
  }

  private func scheduleCooldownTick() {
    cooldownTask?.cancel()
    cooldownTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled, let self, !self.cancelled else { return }
      guard case .secretLock(let lockState) = self.phase else { return }
      await self.prepareSecretLock(
        kind: lockState.kind,
        pinLength: lockState.pinLength,
        configJson: lockState.configJson,
        codes: lockState.codes)
    }
  }
}

private struct AutoFillRootView: View {
  let hosts: [String]
  let model: AutoFillModel
  @State private var search = ""

  var body: some View {
    #if os(macOS)
      VStack(spacing: 12) {
        HStack {
          Text("Ente Auth").font(.headline)
          Spacer()
          Button("Cancel", action: model.cancel).keyboardShortcut(.cancelAction)
        }
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .padding()
    #else
      NavigationStack {
        content
          .navigationTitle("Ente Auth")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: model.cancel) }
          }
      }
    #endif
  }

  @ViewBuilder private var content: some View {
    switch model.phase {
    case .waiting:
      ProgressView()
    case .failed(let message, let retry):
      VStack(spacing: 16) {
        Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
        if retry {
          Button("Try again") { Task { await model.start() } }
        }
      }
      .padding()
    case .secretLock(let lockState):
      SecretLockView(state: lockState) { secret in
        await model.submitSecret(secret)
      }
    case .ready(let codes, _):
      #if os(macOS)
        VStack {
          TextField("Search", text: $search).textFieldStyle(.roundedBorder)
          list(codes).buttonStyle(.plain)
        }
      #else
        list(codes).searchable(text: $search)
      #endif
    }
  }

  private func list(_ codes: AutoFillCodes) -> some View {
    let partition = codes.partition(query: search, hosts: hosts)
    return List {
      if partition.suggested.isEmpty {
        ForEach(partition.others, id: \.id, content: row)
      } else {
        Section("Suggested") { ForEach(partition.suggested, id: \.id, content: row) }
        if !partition.others.isEmpty {
          Section("All codes") { ForEach(partition.others, id: \.id, content: row) }
        }
      }
    }
  }

  private func row(_ entry: AutoFillEntry) -> some View {
    Button {
      Task { await model.select(entryID: entry.id) }
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.issuer.isEmpty ? entry.account : entry.issuer)
        if !entry.issuer.isEmpty && !entry.account.isEmpty {
          Text(entry.account).font(.footnote).foregroundStyle(.secondary)
        }
      }
      #if os(macOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      #endif
    }
    .foregroundStyle(.primary)
  }
}

private struct SecretLockView: View {
  let state: AutoFillModel.SecretLockState
  let onSubmit: @MainActor (String) async -> Void

  @State private var input = ""
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 20) {
      Spacer()
      Text(state.kind == .pin ? "Enter your Ente Auth PIN" : "Enter your Ente Auth password")
        .font(.headline)
      if state.remainingSeconds > 0 {
        Text("Too many incorrect attempts. Try again in \(formatCooldown(state.remainingSeconds)).")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      } else {
        if let error = state.errorMessage {
          Text(error).font(.subheadline).foregroundStyle(.red)
        }
        if state.kind == .pin {
          pinInput
        } else {
          passwordInput
        }
      }
      if state.verifying {
        ProgressView()
      }
      Spacer()
    }
    .padding()
    .onChange(of: state.verifying) { _, verifying in
      if !verifying && state.errorMessage != nil {
        input = ""
        focused = true
      }
    }
  }

  private var pinInput: some View {
    SecureField("PIN", text: $input)
      .textFieldStyle(.roundedBorder)
      #if os(iOS)
        .keyboardType(.numberPad)
      #endif
      .multilineTextAlignment(.center)
      .focused($focused)
      .disabled(state.verifying)
      .frame(maxWidth: 200)
      .onAppear { focused = true }
      .onChange(of: input) { _, next in
        let digits = String(next.filter(\.isASCII).filter(\.isNumber).prefix(state.pinLength))
        if digits != next {
          input = digits
          return
        }
        if digits.count == state.pinLength {
          Task { await onSubmit(digits) }
        }
      }
  }

  private var passwordInput: some View {
    VStack(spacing: 12) {
      SecureField("Password", text: $input)
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .disabled(state.verifying)
        .onAppear { focused = true }
        .onSubmit { submitPassword() }
      Button("Unlock", action: submitPassword)
        .buttonStyle(.borderedProminent)
        .disabled(input.isEmpty || state.verifying)
    }
    .frame(maxWidth: 320)
  }

  private func submitPassword() {
    guard !input.isEmpty, !state.verifying else { return }
    let secret = input
    Task { await onSubmit(secret) }
  }

  private func formatCooldown(_ seconds: Int) -> String {
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    let rem = seconds % 60
    if hours > 0 { return "\(hours)h \(minutes)m" }
    if minutes > 0 { return "\(minutes)m \(rem)s" }
    return "\(rem)s"
  }
}
