import SwiftUI

@main
struct SpaceApp: App {
    @State private var model: SpaceModel
    @State private var runtime: SpaceRuntime
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = SpaceModel(live: .shared)
        _model = State(initialValue: model)
        _runtime = State(
            initialValue: SpaceRuntime(
                model: model, server: ProcessInfo.processInfo.environment["ENTE_API_ORIGIN"]))
    }

    var body: some Scene {
        WindowGroup {
            AccountRoot(model: model, runtime: runtime)
                .environment(model.pictures)
                .tint(Ink.paper)
                .preferredColorScheme(.dark)
                .onOpenURL { model.open($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await runtime.scheduleWidgetRefresh() } }
        }
        .backgroundTask(.appRefresh(SpaceRuntime.widgetTask)) { [runtime] in
            await runtime.refreshWidget()
        }
    }
}
