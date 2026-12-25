import Foundation
import UserNotifications
import Capacitor

@objc(ReplyNotifyPlugin)
public class ReplyNotifyPlugin: CAPPlugin, CAPBridgedPlugin, UNUserNotificationCenterDelegate {
    public let identifier = "ReplyNotifyPlugin"
    public let jsName = "ReplyNotify"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "notifyReply", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "consumeNavigation", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "simulateNotificationNavigationForTest", returnType: CAPPluginReturnPromise)
    ]

    override public func load() {
        super.load()
        UNUserNotificationCenter.current().delegate = self
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let normalized = Dictionary(uniqueKeysWithValues: info.map { (String(describing: $0.key), $0.value) })
        storePendingNavigation(from: normalized)
        completionHandler()
    }

    private func storePendingNavigation(from info: [String: Any]) {
        if let characterId = info["characterId"] as? String, let conversationId = info["conversationId"] as? String, !characterId.isEmpty, !conversationId.isEmpty {
            UserDefaults.standard.set(["characterId": characterId, "conversationId": conversationId, "messageId": info["messageId"] as? String ?? ""], forKey: "gchatPendingNavigation")
        }
    }

    @objc func simulateNotificationNavigationForTest(_ call: CAPPluginCall) {
        #if targetEnvironment(simulator)
        // CI-only: feeds the same pending-navigation storage used by the real UNUserNotificationCenter delegate above.
        storePendingNavigation(from: call.options)
        call.resolve(["stored": UserDefaults.standard.dictionary(forKey: "gchatPendingNavigation") != nil])
        #else
        call.reject("Simulator only", "NOT_SIMULATOR")
        #endif
    }

    @objc func notifyReply(_ call: CAPPluginCall) {
        guard let text = call.getString("text")?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 2 else { call.resolve(["shown": false]); return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { DispatchQueue.main.async { call.resolve(["shown": false]) }; return }
            let content = UNMutableNotificationContent()
            content.title = call.getString("characterName") ?? "283Chat"
            content.body = String(text.prefix(180))
            content.sound = .default
            content.userInfo = ["characterId": call.getString("characterId") ?? "", "conversationId": call.getString("conversationId") ?? "", "messageId": call.getString("messageId") ?? ""]
            let id = "reply-" + (call.getString("messageId") ?? UUID().uuidString)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false))
            center.add(request) { error in DispatchQueue.main.async { call.resolve(["shown": error == nil]) } }
        }
    }

    @objc func consumeNavigation(_ call: CAPPluginCall) {
        let nav = UserDefaults.standard.dictionary(forKey: "gchatPendingNavigation")
        UserDefaults.standard.removeObject(forKey: "gchatPendingNavigation")
        call.resolve(["navigation": nav ?? NSNull()])
    }
}
