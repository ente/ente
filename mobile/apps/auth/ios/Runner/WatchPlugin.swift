import AuthCore
import Flutter

@MainActor
final class WatchPlugin: NSObject, @preconcurrency FlutterPlugin,
  @preconcurrency FlutterStreamHandler
{
  private let companion = PhoneCompanion()
  private var events: FlutterEventSink?

  static func register(with registrar: FlutterPluginRegistrar) {
    let plugin = WatchPlugin()
    let channel = FlutterMethodChannel(
      name: "io.ente.auth/watch", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(plugin, channel: channel)
    FlutterEventChannel(name: "io.ente.auth/watch/state", binaryMessenger: registrar.messenger())
      .setStreamHandler(plugin)
    plugin.companion.onChange = { [weak plugin] in plugin?.events?(nil) }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "state":
        result(try stateValue())
      case "store":
        let arguments = call.arguments as? [String: Any]
        try companion.store(
          record: (arguments?["record"] as? FlutterStandardTypedData)?.data,
          envelope: (arguments?["envelope"] as? FlutterStandardTypedData)?.data)
        result(nil)
      case "clear":
        try companion.clear()
        result(nil)
      case "install":
        UIApplication.shared.open(URL(string: "itms-watchs://")!) { opened in
          result(
            opened
              ? nil
              : FlutterError(
                code: "watchUnavailable", message: "Could not open the Watch app.", details: nil))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      result(
        FlutterError(code: "watchUnavailable", message: "Could not update the watch.", details: nil)
      )
    }
  }

  private func stateValue() throws -> [String: Any] {
    let state = try companion.state()
    let statuses: [[String: Any]] =
      state.status.map { [["connected": true, "data": FlutterStandardTypedData(bytes: $0)]] } ?? []
    return [
      "available": state.available,
      "vaultEpoch": state.vaultEpoch,
      "record": (state.record.map(FlutterStandardTypedData.init(bytes:)) as Any?) ?? NSNull(),
      "statuses": statuses,
      "device": state.device,
    ]
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    self.events = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    events = nil
    return nil
  }
}
