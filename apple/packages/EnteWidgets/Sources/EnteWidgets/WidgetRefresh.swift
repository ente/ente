import BackgroundTasks
import WidgetKit

public struct WidgetRefresh: Sendable {
    private let task: String
    private let kinds: Set<String>

    public init(task: String, kinds: Set<String>) {
        self.task = task
        self.kinds = kinds
    }

    public func request(after delay: TimeInterval) async {
        guard await isOnHomeScreen() else { return cancel() }
        let request = BGAppRefreshTaskRequest(identifier: task)
        request.earliestBeginDate = .now + delay
        try? BGTaskScheduler.shared.submit(request)
    }

    public func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: task)
    }

    private func isOnHomeScreen() async -> Bool {
        await withCheckedContinuation { answer in
            WidgetCenter.shared.getCurrentConfigurations { [kinds] result in
                let installed = (try? result.get()) ?? []
                answer.resume(returning: installed.contains { kinds.contains($0.kind) })
            }
        }
    }
}
