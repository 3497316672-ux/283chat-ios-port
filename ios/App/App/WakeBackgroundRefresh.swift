import Foundation
import BackgroundTasks

/// iOS background refresh scaffolding. It performs only maintenance and rescheduling.
/// It intentionally does not invent proactive character messages or claim Android-like background generation.
enum WakeBackgroundRefresh {
    static let identifier = "com.local.chat283.wake.refresh"
    static private(set) var lastScheduleSucceeded = false

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            handle(refresh)
        }
    }

    static func wakeEnabled() -> Bool {
        let settings = UserDefaults.standard.dictionary(forKey: "gchatWakeSettings") ?? [:]
        return settings["enabled"] as? Bool ?? false
    }

    static func rescheduleIfEnabled() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        guard wakeEnabled() else { lastScheduleSucceeded = false; return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
            lastScheduleSucceeded = true
        } catch {
            lastScheduleSucceeded = false
            UserDefaults.standard.set(error.localizedDescription, forKey: "gchatWakeBGLastSchedulingError")
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // Resubmit before starting work, as recommended by Apple, so the next opportunity remains queued.
        rescheduleIfEnabled()
        let defaults = UserDefaults.standard
        defaults.set(ISO8601DateFormatter().string(from: Date()), forKey: "gchatWakeBGLastRunAt")
        if !wakeEnabled() {
            defaults.set("disabled", forKey: "gchatWakeBGLastResult")
            task.setTaskCompleted(success: true)
            return
        }
        task.expirationHandler = { task.setTaskCompleted(success: false) }
        Task {
            let result = await WakeProactiveEngine.runIfDue()
            defaults.set(result["reason"] as? String ?? (result["ok"] as? Bool == true ? "success" : "failed"), forKey: "gchatWakeBGLastResult")
            task.setTaskCompleted(success: true)
        }
    }
}
