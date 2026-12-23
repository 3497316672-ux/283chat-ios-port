import Foundation
import Security
import Capacitor

/// First-stage iOS bridge for the 283Chat Web layer.
/// NativeCore's Android chat-stream, embeddings and Wake modules are not yet ported here.
@objc(NativeCorePlugin)
public class NativeCorePlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "NativeCorePlugin"
    public let jsName = "NativeCore"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "getConfig", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "saveConfig", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "keyStatus", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "saveKeys", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "clearKeys", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "loadDatabase", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "saveDatabase", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "startChat", returnType: CAPPluginReturnCallback),
        CAPPluginMethod(name: "abortChat", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "embed", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "rerank", returnType: CAPPluginReturnPromise)
    ]

    private let service = "com.local.chat283.keys"
    private let configKey = "nativeConfig"
    private let defaults: [String: Any] = [
        "chatEndpoint": "https://api.deepseek.com/chat/completions",
        "judgeMode": "follow-chat",
        "judgeEndpoint": "",
        "judgeModel": "",
        "chatModel": "deepseek-v4-flash"
    ]

    private var databaseURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("283Chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("283chat.sqlite")
    }

    private func readKey(_ account: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func writeKey(_ account: String, value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private func status() -> [String: Any] {
        return ["deepseek": !readKey("deepseek").isEmpty, "siliconflow": !readKey("siliconflow").isEmpty, "judge": !readKey("judge").isEmpty]
    }

    private func config() -> [String: Any] {
        let stored = UserDefaults.standard.dictionary(forKey: configKey) ?? [:]
        var out = defaults
        for (k, v) in stored { out[k] = v }
        return out
    }

    @objc func getConfig(_ call: CAPPluginCall) { call.resolve(config()) }

    @objc func saveConfig(_ call: CAPPluginCall) {
        var next = config()
        for key in ["chatEndpoint", "judgeMode", "judgeEndpoint", "judgeModel"] {
            if let value = call.getString(key) { next[key] = value }
        }
        UserDefaults.standard.set(next, forKey: configKey)
        call.resolve(config())
    }

    @objc func keyStatus(_ call: CAPPluginCall) { call.resolve(status()) }

    @objc func saveKeys(_ call: CAPPluginCall) {
        for key in ["deepseek", "siliconflow", "judge"] {
            if let value = call.getString(key) { writeKey(key, value: value) }
        }
        call.resolve(status())
    }

    @objc func clearKeys(_ call: CAPPluginCall) {
        for key in ["deepseek", "siliconflow", "judge"] {
            if call.getBool(key) == true { writeKey(key, value: "") }
        }
        call.resolve(status())
    }

    @objc func loadDatabase(_ call: CAPPluginCall) {
        guard let data = try? Data(contentsOf: databaseURL) else { call.resolve([:]); return }
        call.resolve(["data": data.base64EncodedString()])
    }

    @objc func saveDatabase(_ call: CAPPluginCall) {
        guard let encoded = call.getString("data"), let data = Data(base64Encoded: encoded) else {
            call.reject("Invalid database payload", "INVALID_DATA"); return
        }
        do {
            try data.write(to: databaseURL, options: .atomic)
            call.resolve()
        } catch { call.reject("Cannot save database", "IO_ERROR", error) }
    }

    @objc func startChat(_ call: CAPPluginCall) { call.unimplemented("Native chat streaming is not yet ported to iOS") }
    @objc func abortChat(_ call: CAPPluginCall) { call.resolve() }
    @objc func embed(_ call: CAPPluginCall) { call.unimplemented("Embedding requests are not yet ported to iOS") }
    @objc func rerank(_ call: CAPPluginCall) { call.unimplemented("Reranking requests are not yet ported to iOS") }
}
