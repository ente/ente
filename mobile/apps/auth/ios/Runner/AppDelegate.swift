import Flutter
import UIKit
import app_links

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    GeneratedPluginRegistrant.register(with: registry)
    if let registrar = registry.registrar(forPlugin: "WatchPlugin") {
      WatchPlugin.register(with: registrar)
    }
    if #available(iOS 18, *), let registrar = registry.registrar(forPlugin: "AutoFillPlugin") {
      AutoFillPlugin.register(with: registrar)
    }
    if let registrar = registry.registrar(forPlugin: "AppIconSupport") {
      let channel = FlutterMethodChannel(
        name: "io.ente.auth/app_icon",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { call, result in
        if call.method == "supportsAlternateIcons" {
          result(UIApplication.shared.supportsAlternateIcons)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    for context in connectionOptions.urlContexts {
      AppLinks.shared.handleLink(url: context.url)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }
}
