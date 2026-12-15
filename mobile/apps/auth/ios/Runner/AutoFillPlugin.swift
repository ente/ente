import AuthenticationServices
#if os(macOS)
  import FlutterMacOS
#else
  import AuthCore
  import Flutter
#endif

@available(iOS 18, macOS 15, *)
final class AutoFillPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    #if os(macOS)
      let messenger = registrar.messenger
    #else
      let messenger = registrar.messenger()
    #endif
    let channel = FlutterMethodChannel(name: "io.ente.auth/autofill", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(AutoFillPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "lockKeychainGroups":
      guard let shared = Bundle.main.object(forInfoDictionaryKey: "EnteLockKeychainGroup") as? String,
        !shared.isEmpty,
        let unshared = Bundle.main.object(forInfoDictionaryKey: "EnteAppKeychainGroup") as? String,
        !unshared.isEmpty
      else {
        result(nil)
        return
      }
      result(["shared": shared, "unshared": unshared])
    case "isEnabled":
      ASCredentialIdentityStore.shared.getState { state in
        DispatchQueue.main.async { result(state.isEnabled) }
      }
    case "openSettings":
      ASSettingsHelper.openCredentialProviderAppSettings { error in
        DispatchQueue.main.async { result(error.map(Self.flutterError)) }
      }
    case "publish":
      do {
        guard let arguments = call.arguments as? [String: Any],
          let payload = (arguments["payload"] as? FlutterStandardTypedData)?.data,
          let rawIdentities = arguments["identities"] as? [[String: Any]]
        else {
          throw NSError(domain: "io.ente.auth.autofill", code: -1)
        }
        try AutoFillVault.write(payload)
        let identities = rawIdentities.compactMap(Self.identity)
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(identities) { _, error in
          DispatchQueue.main.async { result(error.map(Self.flutterError)) }
        }
      } catch {
        result(Self.flutterError(error))
      }
    case "clear":
      do {
        try AutoFillVault.remove()
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, error in
          DispatchQueue.main.async { result(error.map(Self.flutterError)) }
        }
      } catch {
        result(Self.flutterError(error))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func identity(_ item: [String: Any]) -> ASOneTimeCodeCredentialIdentity? {
    guard let domain = item["domain"] as? String, let label = item["label"] as? String else {
      return nil
    }
    return ASOneTimeCodeCredentialIdentity(
      serviceIdentifier: ASCredentialServiceIdentifier(identifier: domain, type: .domain),
      label: label,
      recordIdentifier: item["id"] as? String)
  }

  private static func flutterError(_ error: Error) -> FlutterError {
    FlutterError(code: "autoFillUnavailable", message: "\(error)", details: nil)
  }
}
