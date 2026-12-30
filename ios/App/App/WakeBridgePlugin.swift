import Foundation
import UIKit
import UserNotifications
import Capacitor

/// iOS adapter for the WakeBridge contract. Persists UI settings/context and supports notifications.
/// Full Android-style proactive AI generation while backgrounded is not implemented; no fake outbox rows are created.
@objc(WakeBridgePlugin)
public class WakeBridgePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "WakeBridgePlugin"
    public let jsName = "WakeBridge"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "getStatus", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getSettings", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "saveSettings", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "syncCharacters", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "writeContextSnapshot", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setActiveConversation", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setActiveStoryline", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "markRead", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "unreadCounts", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "consumePendingNavigation", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ensureDailyPlan", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "drainOutbox", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "ackOutbox", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "markOutboxReadByIds", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "onUserMessage", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "scheduleFromAssistant", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "refreshContext", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestNotificationPermission", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "testNotification", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "requestIgnoreBatteryOptimizations", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "notificationDiagnostics", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "clearWakeNotifications", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cancelOutboxNotifications", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cancelKnownNotifications", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "cancelAllNotifications", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "resetRateStateForSimulatorTest", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getRuntimeLog", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "clearRuntimeLog", returnType: CAPPluginReturnPromise)
    ]
    private let settingsKey = "gchatWakeSettings"
    private let unreadKey = "gchatWakeUnread"
    private let activeConversationKey = "gchatWakeActiveConversation"

    override public func load() {
        super.load()
        RuntimeLog.append("bridge.load", "ios runtime bridge ready")
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["WAKE_LIFECYCLE_SELFTEST"] == "1" || ProcessInfo.processInfo.arguments.contains("--wake-lifecycle-selftest") {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            // Separate sentinel: proves the simulator-only hook was entered even if the async test crashes.
            try? Data("started\n".utf8).write(to: docs.appendingPathComponent("ios-wake-lifecycle-started.txt"), options: .atomic)
            Task {
                let report = await WakeProactiveEngine.runLifecycleSelfTest()
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: docs.appendingPathComponent("ios-wake-lifecycle-selftest.json"), options: .atomic)
                }
            }
        }
        #endif
    }

    private func settings() -> [String: Any] {
        return UserDefaults.standard.dictionary(forKey: settingsKey) ?? ["enabled": false]
    }

    @objc func getSettings(_ call: CAPPluginCall) { call.resolve(settings()) }

    @objc func saveSettings(_ call: CAPPluginCall) {
        RuntimeLog.append("wake.settings_saved")
        guard let incoming = call.options["settings"] as? [String: Any] else { call.reject("设置格式无效", "INVALID_SETTINGS"); return }
        UserDefaults.standard.set(incoming, forKey: settingsKey)
        WakeBackgroundRefresh.rescheduleIfEnabled()
        if incoming["enabled"] as? Bool == true {
            #if targetEnvironment(simulator)
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .provisional]) { _, _ in }
            #else
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            #endif
        }
        call.resolve(settings())
    }

    @objc func syncCharacters(_ call: CAPPluginCall) {
        UserDefaults.standard.set(call.options["characterIds"] as? [String] ?? [], forKey: "gchatWakeCharacters")
        call.resolve(["synced": true])
    }

    @objc func writeContextSnapshot(_ call: CAPPluginCall) {
        if let snapshot = call.options["snapshot"] { UserDefaults.standard.set(snapshot, forKey: "gchatWakeContextSnapshot") }
        call.resolve()
    }

    @objc func setActiveConversation(_ call: CAPPluginCall) {
        if let value = call.options["characterId"] { UserDefaults.standard.set(value, forKey: activeConversationKey) }
        call.resolve()
    }

    @objc func setActiveStoryline(_ call: CAPPluginCall) { call.resolve() }

    @objc func markRead(_ call: CAPPluginCall) {
        var counts = UserDefaults.standard.dictionary(forKey: unreadKey) ?? [:]
        if let characterId = call.getString("characterId") { counts[characterId] = 0 } else { counts = [:] }
        UserDefaults.standard.set(counts, forKey: unreadKey)
        call.resolve(["counts": counts])
    }

    @objc func unreadCounts(_ call: CAPPluginCall) { call.resolve(["counts": UserDefaults.standard.dictionary(forKey: unreadKey) ?? [:]]) }

    @objc func consumePendingNavigation(_ call: CAPPluginCall) {
        let nav = UserDefaults.standard.dictionary(forKey: "gchatPendingNavigation")
        UserDefaults.standard.removeObject(forKey: "gchatPendingNavigation")
        call.resolve(["navigation": nav ?? NSNull()])
    }

    @objc func getStatus(_ call: CAPPluginCall) {
        let s = settings()
        let counts = UserDefaults.standard.dictionary(forKey: unreadKey) ?? [:]
        let waiting = WakeProactiveEngine.pendingOutbox().count
        let unread = counts.values.reduce(0) { $0 + ((($1 as? NSNumber)?.intValue) ?? 0) }
        let today = UserDefaults.standard.string(forKey: "gchatWakeGeneratedDay") == Self.localDay() ? UserDefaults.standard.integer(forKey: "gchatWakeGeneratedCount") : 0
        call.resolve(["enabled": s["enabled"] as? Bool ?? false, "settings": s, "waitingCount": waiting, "todaySent": today, "unreadCount": unread, "backgroundSupported": true, "backgroundRefreshScheduled": WakeBackgroundRefresh.lastScheduleSucceeded, "notificationPermission": "prompt"])
    }

    @objc func ensureDailyPlan(_ call: CAPPluginCall) {
        Task {
            let result = await WakeProactiveEngine.runIfDue()
            RuntimeLog.append("wake.ensure_daily_plan", "generated=\(result["generated"] as? Bool ?? false) reason=\(result["reason"] as? String ?? "success")")
            DispatchQueue.main.async { call.resolve(result) }
        }
    }
    private static func localDay() -> String {
        let f = DateFormatter(); f.calendar = Calendar.current; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date())
    }
    @objc func drainOutbox(_ call: CAPPluginCall) {
        let limit = call.getInt("limit") ?? 100
        let messages = WakeProactiveEngine.drainForDelivery(limit: max(0, limit))
        RuntimeLog.append("wake.drain_outbox", "limit=\(limit) returned=\(messages.count)")
        call.resolve(["messages": messages])
    }
    @objc func ackOutbox(_ call: CAPPluginCall) {
        let ids = call.options["ids"] as? [String] ?? []
        WakeProactiveEngine.acknowledge(ids: ids)
        RuntimeLog.append("wake.ack_outbox", "count=\(ids.count)")
        call.resolve()
    }
    @objc func markOutboxReadByIds(_ call: CAPPluginCall) {
        let ids = call.options["ids"] as? [String] ?? []
        WakeProactiveEngine.markOutboxDropped(ids: ids)
        RuntimeLog.append("wake.mark_outbox_read", "count=\(ids.count)")
        call.resolve(["ok": true, "count": ids.count])
    }
    @objc func onUserMessage(_ call: CAPPluginCall) { call.resolve() }
    @objc func scheduleFromAssistant(_ call: CAPPluginCall) {
        let minutes = (call.options["delayMinutes"] as? NSNumber)?.doubleValue ?? 0
        UserDefaults.standard.set(Date().addingTimeInterval(max(0, minutes) * 60).timeIntervalSince1970 * 1000, forKey: "gchatWakeNextDueAt")
        if minutes <= 0 {
            Task { _ = await WakeProactiveEngine.runIfDue() }
        }
        call.resolve(["scheduled": true, "mode": "ios_opportunistic", "delayMinutes": minutes])
    }
    @objc func refreshContext(_ call: CAPPluginCall) { call.resolve() }

    @objc func requestNotificationPermission(_ call: CAPPluginCall) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            DispatchQueue.main.async { call.resolve(["granted": granted, "error": error?.localizedDescription ?? NSNull()]) }
        }
    }

    @objc func notificationDiagnostics(_ call: CAPPluginCall) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            center.getPendingNotificationRequests { requests in
                center.getDeliveredNotifications { delivered in
                    let pending: [[String: Any]] = requests.filter { $0.identifier.hasPrefix("wake-message-") }.map { request in
                        return ["id": request.identifier, "title": request.content.title, "body": request.content.body, "userInfo": request.content.userInfo]
                    }
                    let shown: [[String: Any]] = delivered.filter { $0.request.identifier.hasPrefix("wake-message-") }.map { ["id": $0.request.identifier, "title": $0.request.content.title, "body": $0.request.content.body] }
                    DispatchQueue.main.async { call.resolve(["authorizationStatus": settings.authorizationStatus.rawValue, "pending": pending, "delivered": shown]) }
                }
            }
        }
    }

    @objc func clearWakeNotifications(_ call: CAPPluginCall) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.filter { $0.identifier.hasPrefix("wake-message-") || $0.identifier.hasPrefix("wake-test-") }.map { $0.identifier }
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.getDeliveredNotifications { delivered in
                center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter { $0.hasPrefix("wake-message-") || $0.hasPrefix("wake-test-") })
                DispatchQueue.main.async { call.resolve(["removedRequestIds": ids]) }
            }
        }
    }

    @objc func cancelOutboxNotifications(_ call: CAPPluginCall) {
        let ids = call.options["ids"] as? [String] ?? []
        let identifiers = ids.filter { !$0.isEmpty }.map { "wake-message-\($0)" }
        if !identifiers.isEmpty {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
        RuntimeLog.append("wake.cancel_outbox_notifications", "count=\(identifiers.count)")
        call.resolve(["ok": true, "count": identifiers.count])
    }

    @objc func cancelKnownNotifications(_ call: CAPPluginCall) {
        let prefixes = ["wake-message-", "wake-test-", "reply-"]
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let pendingIds = requests.map { $0.identifier }.filter { id in prefixes.contains { id.hasPrefix($0) } }
            center.removePendingNotificationRequests(withIdentifiers: pendingIds)
            center.getDeliveredNotifications { delivered in
                let deliveredIds = delivered.map { $0.request.identifier }.filter { id in prefixes.contains { id.hasPrefix($0) } }
                center.removeDeliveredNotifications(withIdentifiers: deliveredIds)
                RuntimeLog.append("wake.cancel_known_notifications", "pending=\(pendingIds.count) delivered=\(deliveredIds.count)")
                DispatchQueue.main.async { call.resolve(["ok": true, "removedRequestIds": pendingIds, "removedDeliveredIds": deliveredIds]) }
            }
        }
    }

    @objc func cancelAllNotifications(_ call: CAPPluginCall) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        RuntimeLog.append("wake.cancel_all_notifications")
        call.resolve(["ok": true])
    }

    @objc func requestIgnoreBatteryOptimizations(_ call: CAPPluginCall) { call.resolve(["supported": false]) }

    @objc func getRuntimeLog(_ call: CAPPluginCall) {
        let text = RuntimeLog.read()
        call.resolve(["ok": true, "text": text, "size": text.utf8.count, "source": "ios-native"])
    }

    @objc func clearRuntimeLog(_ call: CAPPluginCall) {
        RuntimeLog.clear()
        call.resolve(["ok": true])
    }

    @objc func resetRateStateForSimulatorTest(_ call: CAPPluginCall) {
        #if targetEnvironment(simulator)
        WakeProactiveEngine.resetRateStateForSimulatorTest()
        call.resolve(["reset": true])
        #else
        call.reject("Simulator only", "NOT_SIMULATOR")
        #endif
    }

    @objc func testNotification(_ call: CAPPluginCall) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { DispatchQueue.main.async { call.resolve(["shown": false, "granted": false]) }; return }
            let content = UNMutableNotificationContent()
            content.title = "283Chat"
            content.body = "通知测试成功。回到应用即可继续聊天。"
            content.sound = .default
            content.userInfo = ["kind": "wake-test"]
            let req = UNNotificationRequest(identifier: "wake-test-\(UUID().uuidString)", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.3, repeats: false))
            UNUserNotificationCenter.current().add(req) { error in DispatchQueue.main.async { call.resolve(["shown": error == nil, "granted": true]) } }
        }
    }
}
