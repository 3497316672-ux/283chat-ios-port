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
        CAPPluginMethod(name: "rerank", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setTestEndpoints", returnType: CAPPluginReturnPromise)
    ]

    private let service = "com.local.chat283.keys"
    private let configKey = "nativeConfig"
    private var chatTasks: [String: Task<Void, Never>] = [:]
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

    private func emitChat(_ requestId: String, _ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            var data = payload
            data["requestId"] = requestId
            self?.notifyListeners("chat", data: data)
        }
    }

    @objc func startChat(_ call: CAPPluginCall) {
        guard let requestId = call.getString("requestId"), !requestId.isEmpty else { call.reject("缺少聊天请求编号。", "INVALID_REQUEST"); return }
        guard let messages = call.options["messages"] as? [[String: Any]], !messages.isEmpty else { call.reject("聊天消息不能为空。", "INVALID_MESSAGES"); return }
        let cfg = config()
        let route = call.getString("route") ?? "aux"
        var endpoint = route == "judge" ? (cfg["judgeEndpoint"] as? String ?? "") : (cfg["chatEndpoint"] as? String ?? "")
        var model = call.getString("model") ?? (cfg["chatModel"] as? String ?? "deepseek-v4-flash")
        if route == "judge" {
            let judgeEndpoint = cfg["judgeEndpoint"] as? String ?? ""
            if !judgeEndpoint.isEmpty { endpoint = judgeEndpoint }
            let judgeModel = cfg["judgeModel"] as? String ?? ""
            if !judgeModel.isEmpty { model = judgeModel }
        }
        var apiKey = readKey(route == "judge" ? "judge" : "deepseek")
        if route == "judge" && apiKey.isEmpty { apiKey = readKey("deepseek") }
        guard !apiKey.isEmpty else { call.reject("请先保存聊天 API Key。", "NO_API_KEY"); return }
        guard let url = URL(string: endpoint), !endpoint.isEmpty else { call.reject("聊天接口地址无效。", "INVALID_ENDPOINT"); return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": messages, "stream": true])
        } catch { call.reject("无法编码聊天请求。", "ENCODE_ERROR"); return }
        chatTasks[requestId]?.cancel()
        chatTasks[requestId] = Task { [weak self] in
            guard let self = self else { return }
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse else { throw NSError(domain: "NativeCore", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有收到服务器响应。"]) }
                guard http.statusCode == 200 else {
                    var detail = ""
                    for try await line in bytes.lines { detail += line; if detail.count > 500 { break } }
                    self.emitChat(requestId, ["type": "error", "message": "模型请求失败（HTTP \(http.statusCode)）\(detail.isEmpty ? "" : "：\(detail)")"])
                    self.chatTasks.removeValue(forKey: requestId)
                    return
                }
                var finished = false
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { finished = true; break }
                    guard let data = payload.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    if let choices = json["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any], let text = delta["content"] as? String, !text.isEmpty {
                        self.emitChat(requestId, ["type": "delta", "text": text])
                    }
                    if let error = json["error"] as? [String: Any] {
                        self.emitChat(requestId, ["type": "error", "message": error["message"] as? String ?? "模型请求失败"])
                        self.chatTasks.removeValue(forKey: requestId)
                        return
                    }
                }
                if !Task.isCancelled {
                    self.emitChat(requestId, finished ? ["type": "done"] : ["type": "error", "message": "模型连接意外结束，请重试"])
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.emitChat(requestId, ["type": "error", "message": error.localizedDescription]) }
            }
            self.chatTasks.removeValue(forKey: requestId)
        }
        call.resolve()
    }

    @objc func abortChat(_ call: CAPPluginCall) {
        if let requestId = call.getString("requestId") { chatTasks[requestId]?.cancel(); chatTasks.removeValue(forKey: requestId) }
        call.resolve()
    }
    private func postSiliconFlow(_ url: String, key: String, body: [String: Any], completion: @escaping ([String: Any]?, String?) -> Void) {
        guard let target = URL(string: url), let data = try? JSONSerialization.data(withJSONObject: body) else { completion(nil, "请求编码失败"); return }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        URLSession.shared.dataTask(with: request) { responseData, urlResponse, error in
            if let error = error { completion(nil, error.localizedDescription); return }
            let status = (urlResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let responseData = responseData, let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
                let detail = responseData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                completion(nil, "HTTP \(status) \(detail.prefix(260))"); return
            }
            completion(json, nil)
        }.resume()
    }

    private func networkEndpoint(_ production: String, key: String) -> String {
        #if targetEnvironment(simulator)
        if let override = UserDefaults.standard.string(forKey: key), !override.isEmpty { return override }
        #endif
        return production
    }

    /// Simulator-only deterministic endpoint override for the CI mock server. Not available in device builds.
    @objc func setTestEndpoints(_ call: CAPPluginCall) {
        #if targetEnvironment(simulator)
        if let embed = call.getString("embed") { UserDefaults.standard.set(embed, forKey: "gchatTestEmbedEndpoint") }
        if let rerank = call.getString("rerank") { UserDefaults.standard.set(rerank, forKey: "gchatTestRerankEndpoint") }
        call.resolve(["configured": true])
        #else
        call.unimplemented("Test endpoints are simulator-only")
        #endif
    }

    @objc func embed(_ call: CAPPluginCall) {
        let key = readKey("siliconflow")
        guard !key.isEmpty else { call.reject("请先在设置里保存硅基流动 API Key。", "NO_API_KEY"); return }
        guard let texts = call.options["texts"] as? [String], !texts.isEmpty else { call.resolve(["vectors": []]); return }
        let endpoint = networkEndpoint("https://api.siliconflow.cn/v1/embeddings", key: "gchatTestEmbedEndpoint")
        postSiliconFlow(endpoint, key: key, body: ["model": "Qwen/Qwen3-Embedding-0.6B", "input": texts, "encoding_format": "float"]) { json, error in
            if let error = error { call.reject("向量化请求失败：\(error)", "EMBED_FAILED"); return }
            let rows = json?["data"] as? [[String: Any]] ?? []
            let vectors = rows.compactMap { $0["embedding"] as? [Double] }
            if vectors.count != texts.count { call.reject("向量化返回数量不一致。", "EMBED_COUNT") } else { call.resolve(["vectors": vectors]) }
        }
    }

    @objc func rerank(_ call: CAPPluginCall) {
        let key = readKey("siliconflow")
        guard !key.isEmpty else { call.reject("请先在设置里保存硅基流动 API Key。", "NO_API_KEY"); return }
        let query = call.getString("query") ?? ""
        let documents = call.options["documents"] as? [String] ?? []
        let topN = call.getInt("topN") ?? 0
        if documents.isEmpty || topN <= 0 { call.resolve(["results": []]); return }
        let endpoint = networkEndpoint("https://api.siliconflow.cn/v1/rerank", key: "gchatTestRerankEndpoint")
        postSiliconFlow(endpoint, key: key, body: ["model": "Qwen/Qwen3-Reranker-0.6B", "query": query, "documents": documents, "top_n": topN, "return_documents": false]) { json, error in
            if let error = error { call.reject("重排请求失败：\(error)", "RERANK_FAILED"); return }
            let rows = json?["results"] as? [[String: Any]] ?? []
            let results: [[String: Any]] = rows.compactMap { row in
                guard let index = row["index"] as? Int else { return nil }
                let score = (row["relevance_score"] as? Double) ?? (row["score"] as? Double) ?? 0
                return ["index": index, "score": score]
            }
            call.resolve(["results": results])
        }
    }
}
