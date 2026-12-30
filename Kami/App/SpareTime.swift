import BackgroundTasks
import UIKit

/// The half minute that iOS gives after the person left the app. It has to be given back before it is over,
/// or iOS ends the app.
@MainActor
final class SpareTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(over: @escaping () -> Void = {}) {
        id = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
                over()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Work that the person began and that goes on after they left, from iOS 26 on. iOS shows how far it is, and may end it.
@MainActor
final class LongWork {
    private var task: BGTask?
    private var isOver = false
    private let ended: () -> Void

    var isRunning: Bool { task != nil }

    /// Only right after the person asked for the work. `ended`: iOS or the person ended it from outside.
    init(title: String, ended: @escaping () -> Void) {
        self.ended = ended
        guard #available(iOS 26.0, *), let app = Bundle.main.bundleIdentifier else { return }
        // Each has a name of its own: the same must not be registered twice.
        let name = "\(app).keep.\(UUID().uuidString)"
        let known = BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, !self.isOver else { return task.setTaskCompleted(success: true) }
                self.begin(task)
            }
        }
        guard known else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: name, title: title, subtitle: "アプリを離れても続けます")
        request.strategy = .fail
        try? BGTaskScheduler.shared.submit(request)
    }

    private func begin(_ task: BGTask) {
        self.task = task
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.task != nil else { return }
                self.finish(false)
                self.ended()
            }
        }
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask { task.progress.totalUnitCount = 1000 }
    }

    /// From 0 to 1. iOS ends work that does not get on.
    func tell(_ part: Double) {
        guard #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask else { return }
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64(min(max(part, 0), 0.999) * 1000))
    }

    func finish(_ success: Bool) {
        isOver = true
        if success, #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask { task.progress.completedUnitCount = 1000 }
        task?.setTaskCompleted(success: success)
        task = nil
    }
}
