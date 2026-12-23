import Foundation
import UserNotifications
import Capacitor

@objc(ReplyNotifyPlugin)
public class ReplyNotifyPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "ReplyNotifyPlugin"
    public let jsName = "ReplyNotify"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "notifyReply", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "consumeNavigation", returnType: CAPPluginReturnPromise)
    ]

    @objc func notifyReply(_ call: CAPPluginCall) {
        guard let text = call.getString("text")?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 2 else { call.resolve(["shown": false]); return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { DispatchQueue.main.async { call.resolve(["shown": false]) }; return }
            let content = UNMutableNotificationContent()
            content.title = call.getString("characterName") ?? "283Chat"
            content.body = String(text.prefix(180))
            content.sound = .default
            content.userInfo = ["characterId": call.getString("characterId") ?? "", "conversationId": call.getString("conversationId") ?? ""]
            let id = "reply-" + (call.getString("messageId") ?? UUID().uuidString)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false))
            center.add(request) { error in DispatchQueue.main.async { call.resolve(["shown": error == nil]) } }
        }
    }

    @objc func consumeNavigation(_ call: CAPPluginCall) { call.resolve(["navigation": NSNull()]) }
}
