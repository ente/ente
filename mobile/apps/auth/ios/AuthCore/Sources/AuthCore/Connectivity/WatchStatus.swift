import Foundation

private let contextVersion = 2

enum WatchStatus {
  static func context(_ data: Data) -> [String: Any] { ["version": contextVersion, "status": data] }
  static func data(in context: [String: Any]) -> Data? { context["status"] as? Data }
}

struct PhoneContext: Sendable {
  static var request: [String: Any] { ["version": contextVersion] }

  let snapshot: Data?

  var context: [String: Any] {
    var context: [String: Any] = ["version": contextVersion]
    context["snapshot"] = snapshot
    return context
  }
}

extension PhoneContext {
  init?(_ context: [String: Any]) {
    guard context["version"] as? Int == contextVersion else { return nil }
    snapshot = context["snapshot"] as? Data
  }
}
