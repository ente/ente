#if os(iOS)
  import Foundation
  import WatchConnectivity

  @MainActor
  public final class PhoneCompanion: NSObject, WCSessionDelegate {
    public struct State {
      public let available: Bool
      public let vaultEpoch: String
      public let record: Data?
      public let status: Data?
      public let device: String
    }

    struct UnavailableError: Error {}

    public var onChange: (() -> Void)?

    private let session: WCSession
    private let epoch: VaultEpoch

    public override init() {
      session = .default
      let directory = FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)[0]
      epoch = VaultEpoch(url: directory.appendingPathComponent("watch/epoch"))
      super.init()
      if WCSession.isSupported() {
        session.delegate = self
        session.activate()
      }
    }

    public func state() throws -> State {
      let vaultEpoch = try epoch.current()
      guard let file = recordFile else {
        return State(
          available: false, vaultEpoch: vaultEpoch, record: nil, status: nil, device: device)
      }
      return State(
        available: true, vaultEpoch: vaultEpoch, record: try file.read(),
        status: WatchStatus.data(in: session.receivedApplicationContext), device: device)
    }

    public func store(record: Data?, envelope: Data?) throws {
      guard let file = recordFile else { throw UnavailableError() }
      if let record {
        if try file.read() != record { try file.write(record) }
      } else {
        try file.remove()
      }
      let context = PhoneContext(snapshot: envelope).context
      if !NSDictionary(dictionary: session.applicationContext).isEqual(to: context) {
        try session.updateApplicationContext(context)
      }
    }

    public func clear() throws {
      _ = try epoch.advance()
    }

    private var device: String {
      guard WCSession.isSupported() else { return "unsupported" }
      guard session.activationState == .activated, session.isPaired else { return "none" }
      return session.isWatchAppInstalled ? "ready" : "missing"
    }

    private var recordFile: DeviceFile? {
      guard WCSession.isSupported(), session.activationState == .activated, session.isPaired,
        session.isWatchAppInstalled, let directory = session.watchDirectoryURL
      else { return nil }
      return DeviceFile(url: directory.appendingPathComponent("auth-state"))
    }

    nonisolated private func changed() {
      Task { @MainActor [weak self] in self?.onChange?() }
    }

    nonisolated public func session(
      _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
      error: (any Error)?
    ) {
      changed()
    }

    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {
      changed()
    }

    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
      Task { @MainActor [weak self] in self?.session.activate() }
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
      changed()
    }

    nonisolated public func session(
      _ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]
    ) {
      changed()
    }

    nonisolated public func session(
      _ session: WCSession, didReceiveMessage message: [String: Any],
      replyHandler: @escaping ([String: Any]) -> Void
    ) {
      replyHandler(session.applicationContext)
      changed()
    }
  }
#endif
