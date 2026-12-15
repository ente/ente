#if os(watchOS)
  import Combine
  import Foundation
  import WatchConnectivity
  import ente_auth_watch_uniffi

  @MainActor
  public final class WatchCompanion: NSObject, ObservableObject, WCSessionDelegate {

    public enum Issue: Equatable { case passcodeRequired, unlockWatch, syncFailed }

    @Published public private(set) var entries: [Entry] = []
    @Published public private(set) var enrolled = false
    @Published public private(set) var active = false
    @Published public private(set) var issue: Issue?
    @Published public private(set) var canEnroll = false

    private let session: WCSession
    private let keys = PasscodeKeychain()
    private let envelope: DeviceFile
    private var visible = false
    private var setUpBefore = false
    private var phone: PhoneContext?
    private var codes: Codes?

    public override init() {
      session = .default
      let directory = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)[0]
      envelope = DeviceFile(url: directory.appendingPathComponent("watch/snapshot"))
      super.init()
      session.delegate = self
      session.activate()
    }

    public func setVisible(_ visible: Bool) {
      self.visible = visible
      if visible {
        reload()
      } else {
        show(nil)
      }
    }

    public func code(_ entry: Entry, at seconds: Int64) -> String? {
      codes?.code(id: entry.id, unixSeconds: UInt64(seconds))
    }

    public func enroll() {
      guard visible, !enrolled else { return }
      do {
        try envelope.remove()
        try keys.write(generateKey())
        reload()
      } catch is KeychainError { issue = .passcodeRequired } catch { issue = .syncFailed }
    }

    public func erase() {
      show(nil)
      do {
        try keys.remove()
        try envelope.remove()
        reload()
      } catch { issue = .syncFailed }
    }

    private func show(_ codes: Codes?) {
      self.codes = codes
      entries = codes?.entries() ?? []
    }

    private func reload() {
      if let context = PhoneContext(session.receivedApplicationContext) { phone = context }
      var key: Data?
      do {
        key = try keys.read()
        let state = try readWatch(
          key: key, stored: try envelope.read(), incoming: phone?.snapshot.map { [$0] } ?? [])
        if let store = state.store { try envelope.write(store) }
        if state.removeEnvelope { try envelope.remove() }
        if state.removeKey {
          try keys.remove()
          key = nil
        }
        canEnroll = phone != nil
        show(visible ? state.codes : nil)
        enrolled = state.enrolled
        active = enrolled && state.hasEnvelope
        var syncFailed = state.invalidIncoming
        do { try send(state.status) } catch { syncFailed = true }
        issue = syncFailed ? .syncFailed : nil
        requestPhoneContext()
        setUpBefore = setUpBefore || enrolled || state.hasEnvelope
        if visible, canEnroll, !setUpBefore {
          setUpBefore = true
          enroll()
        }
      } catch is KeychainError {
        show(nil)
        canEnroll = false
        issue = .unlockWatch
      } catch {
        show(nil)
        canEnroll = false
        enrolled = key != nil
        active = false
        issue = .syncFailed
        try? send(storageFailedStatus())
      }
    }

    private func send(_ status: Data) throws {
      guard session.activationState == .activated else { return }
      let context = WatchStatus.context(status)
      if !NSDictionary(dictionary: session.applicationContext).isEqual(to: context) {
        try session.updateApplicationContext(context)
      }
    }

    private func requestPhoneContext() {
      guard phone == nil, session.activationState == .activated, session.isReachable else { return }
      session.sendMessage(
        PhoneContext.request,
        replyHandler: { @Sendable reply in
          guard let phone = PhoneContext(reply) else { return }
          Task { @MainActor [weak self] in
            guard let self, self.phone == nil else { return }
            self.phone = phone
            self.reload()
          }
        },
        errorHandler: { @Sendable _ in
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.requestPhoneContext()
          }
        })
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
      Task { @MainActor [weak self] in self?.requestPhoneContext() }
    }

    nonisolated public func session(
      _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
      error: (any Error)?
    ) {
      Task { @MainActor [weak self] in self?.reload() }
    }

    nonisolated public func session(
      _ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]
    ) {
      Task { @MainActor [weak self] in self?.reload() }
    }
  }
#endif
