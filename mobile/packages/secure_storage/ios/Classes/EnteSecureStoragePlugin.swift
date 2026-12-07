import Flutter

public final class EnteSecureStoragePlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    let channel = FlutterMethodChannel(
      name: "io.ente.secure_storage/keychain", binaryMessenger: messenger,
      codec: FlutterStandardMethodCodec.sharedInstance(),
      taskQueue: messenger.makeBackgroundTaskQueue?()
    )
    registrar.addMethodCallDelegate(EnteSecureStoragePlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "read" else { return result(FlutterMethodNotImplemented) }
    guard let args = call.arguments as? [String: String],
          let key = args["key"] else {
      return result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
    }
    do {
      result(try Keychain.read(
        key: key, service: args["accountName"], group: args["groupId"],
        synchronizable: args["synchronizable"] == "true"
      ))
    } catch {
      result(FlutterError(code: "keychain_read", message: error.localizedDescription,
                          details: (error as NSError).code))
    }
  }
}
