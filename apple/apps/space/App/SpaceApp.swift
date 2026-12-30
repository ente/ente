import SwiftUI

@main
struct SpaceApp: App {
    @UIApplicationDelegateAdaptor(SpaceAppDelegate.self) private var appDelegate
    @State private var model: SpaceModel
    @State private var runtime: SpaceRuntime
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = SpaceModel()
        let push = SpacePushController()
        _model = State(initialValue: model)
        _runtime = State(
            initialValue: SpaceRuntime(
                model: model, push: push,
                server: ProcessInfo.processInfo.environment["ENTE_API_ORIGIN"]))
    }

    var body: some Scene {
        WindowGroup {
            AccountRoot(model: model, runtime: runtime)
                .environment(model.pictures)
                .tint(Ink.paper)
                .preferredColorScheme(.dark)
                .task {
                    appDelegate.bind(push: runtime.push) { tap in
                        model.openPush(tap)
                    }
                }
                .onOpenURL { url in
                    if url.scheme?.caseInsensitiveCompare("entespace") == .orderedSame,
                        url.host?.caseInsensitiveCompare("passkey") == .orderedSame
                    {
                        runtime.handlePasskeyReturn()
                    } else {
                        model.open(url)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task { await runtime.scheduleWidgetRefresh() }
            } else if phase == .active {
                runtime.push.onForeground()
            }
        }
        .backgroundTask(.appRefresh(SpaceRuntime.widgetTask)) { [runtime] in
            await runtime.refreshWidget()
        }
    }
}
