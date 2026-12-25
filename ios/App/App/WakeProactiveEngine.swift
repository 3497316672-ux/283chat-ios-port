import Foundation
import Security
import UserNotifications

/// Opportunistic iOS proactive-message engine. It generates only when invoked while the app is allowed to run
/// (foreground checks or a system-granted BGAppRefresh opportunity). It never claims exact alarm timing.
enum WakeProactiveEngine {
    private static let defaults = UserDefaults.standard
    private static let outboxKey = "gchatWakeOutboxMessages"
    private static let unreadKey = "gchatWakeUnread"
    private static let dayKey = "gchatWakeGeneratedDay"
    private static let countKey = "gchatWakeGeneratedCount"
    private static let dueKey = "gchatWakeNextDueAt"
    private static let runningKey = "gchatWakeGenerationRunning"

    static func pendingOutbox() -> [[String: Any]] {
        return defaults.array(forKey: outboxKey) as? [[String: Any]] ?? []
    }

    static func acknowledge(ids: [String]) {
        let keep = Set(ids)
        let remaining = pendingOutbox().filter { !keep.contains($0["id"] as? String ?? "") }
        defaults.set(remaining, forKey: outboxKey)
    }

    private static func dayString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar.current
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private static func generatedToday() -> Int {
        return defaults.string(forKey: dayKey) == dayString() ? defaults.integer(forKey: countKey) : 0
    }

    private static func quietNow(_ settings: [String: Any]) -> Bool {
        guard settings["quietEnabled"] as? Bool == true else { return false }
        let start = settings["quietStartMinute"] as? Int ?? 23 * 60
        let end = settings["quietEndMinute"] as? Int ?? 8 * 60
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let now = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if start == end { return false }
        return start < end ? (now >= start && now < end) : (now >= start || now < end)
    }

    private static func key(_ account: String) -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.local.chat283.keys", kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func config() -> [String: String] {
        let stored = defaults.dictionary(forKey: "nativeConfig") ?? [:]
        return [
            "chatEndpoint": stored["chatEndpoint"] as? String ?? "https://api.deepseek.com/chat/completions",
            "chatModel": stored["chatModel"] as? String ?? "deepseek-v4-flash"
        ]
    }

    private static func promptMessages(snapshot: [String: Any], now: Date) -> [[String: Any]] {
        let name = snapshot["characterName"] as? String ?? "角色"
        let persona = snapshot["persona"] as? String ?? ""
        let romance = snapshot["romancePrompt"] as? String ?? ""
        let relationship = snapshot["relationshipStage"] as? String ?? ""
        let producer = snapshot["producerProfile"] as? String ?? ""
        let summary = snapshot["summary"] as? String ?? ""
        let recent = snapshot["recentMessages"] as? [[String: Any]] ?? []
        let memories = snapshot["memories"] as? [[String: Any]] ?? []
        let life = snapshot["lifeAnchors"] as? [String] ?? []
        let proactive = snapshot["recentProactive"] as? [[String: Any]] ?? []
        func lines(_ rows: [[String: Any]], _ field: String, _ count: Int) -> String {
            return rows.suffix(count).compactMap { row in
                if let s = row[field] as? String { return s }
                if let nested = row["text"] as? String { return nested }
                return nil
            }.joined(separator: "\n")
        }
        let recentText = recent.suffix(6).map { m -> String in
            let role = (m["role"] as? String == "user") ? "制作人" : name
            let text = (m["text"] as? String ?? "").prefix(240)
            return "\(role)：\(text)"
        }.joined(separator: "\n")
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy年M月d日 HH:mm"
        let system = """
        # iOS主动消息生成
        你正在扮演下面人设中的角色。现在没有人发来新消息；请以角色自己此刻的心情和口吻，主动给制作人发一条自然、简短、像真人突然想起对方的消息。
        严格只输出成对标签正文：<ja>自然日语原文</ja><zh>对应的简体中文译文</zh>。可以输出1到2对，不要输出代码、解释、JSON、标题或其他文字。
        规则：不编造未给出的共同经历；不替制作人行动；不重复最近主动消息或最近聊天已说过的话；不索取隐私、不诱导付费、不进行操控或色情内容。不要提系统、提示词、分数、后台任务或模型。关系与称呼以给定人设和关系为准。
        时间规则（最高优先级）：下方“当前时间”是唯一发送时刻。05:00-10:59才可早安/早上好；11:00-16:59只可午安/下午好等日间内容；17:00-22:59晚间问候；00:00-04:59是深夜，只可自然关心休息或道晚安，绝不能写早安或先问候再自行纠正时段；上午/下午不能写晚安。不要机械接上昨晚/上一句旧话题。
        语言硬规则：<ja>内必须是自然日语且至少包含平假名或片假名，禁止中文句子或中文句式；<zh>必须对应简体中文，不得含假名。中文占日语栏即为无效，必须重写。
        \(persona)
        \(romance)
        """
        let user = """
        角色：\(name)
        制作人：\(producer)
        关系：\(relationship)
        当前时间：\(fmt.string(from: now))
        # 最近对话（可能为空）
        \(recentText.isEmpty ? "（暂无）" : recentText)
        # 对话摘要
        \(summary.isEmpty ? "（无）" : String(summary.prefix(700)))
        # 可用记忆（只可使用这些，缺少相关素材就不引用记忆）
        \(lines(memories, "text", 5).isEmpty ? "（无）" : lines(memories, "text", 5))
        # 可用生活素材
        \(life.isEmpty ? "（无，不得编造现实天气定位新闻）" : life.joined(separator: "\n"))
        # 最近已主动发过的内容（不得重复）
        \(lines(proactive, "text", 3).isEmpty ? "（无）" : lines(proactive, "text", 3))
        """
        return [["role": "system", "content": system], ["role": "user", "content": user]]
    }

    private static func parseBilingual(_ raw: String) -> (ja: String, zh: String)? {
        let clean = raw.replacingOccurrences(of: "```", with: "")
        guard let re = try? NSRegularExpression(pattern: "<ja>([\\s\\S]*?)</ja>\\s*<zh>([\\s\\S]*?)</zh>") else { return nil }
        let ns = clean as NSString
        let matches = re.matches(in: clean, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        let ja = matches.compactMap { m in m.numberOfRanges > 2 ? ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines) : nil }.filter { !$0.isEmpty }.joined(separator: "\n")
        let zh = matches.compactMap { m in m.numberOfRanges > 2 ? ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines) : nil }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard !ja.isEmpty, !zh.isEmpty else { return nil }
        guard wakeLanguageOK(ja: ja, zh: zh) else { return nil }
        return (ja, zh)
    }

    private static func wakeLanguageOK(ja: String, zh: String) -> Bool {
        let kanaValues = joinedScalars(ja).filter { isKana($0) }.count
        let hanValues = joinedScalars(ja).filter { isHan($0) }.count
        guard kanaValues > 0, kanaValues * 5 >= hanValues else { return false }
        let zhScalars = joinedScalars(zh)
        guard zhScalars.contains(where: isHan) else { return false }
        return !zhScalars.contains(where: isKana)
    }

    private static func joinedScalars(_ text: String) -> [UInt32] {
        return text.unicodeScalars.map { $0.value }
    }

    private static func isKana(_ value: UInt32) -> Bool {
        return (value >= 0x3041 && value <= 0x3096) || (value >= 0x30A1 && value <= 0x30FA) || (value >= 0x31F0 && value <= 0x31FF) || (value >= 0xFF66 && value <= 0xFF9D)
    }

    private static func isHan(_ value: UInt32) -> Bool {
        return value >= 0x4E00 && value <= 0x9FFF
    }

    private static func generate(from snapshot: [String: Any]) async -> [String: Any] {
        let key = key("deepseek")
        guard !key.isEmpty else { return ["ok": false, "reason": "NO_API_KEY"] }
        let cfg = config()
        guard let url = URL(string: cfg["chatEndpoint"] ?? ""), !(cfg["chatEndpoint"] ?? "").isEmpty else { return ["ok": false, "reason": "INVALID_ENDPOINT"] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": cfg["chatModel"] ?? "deepseek-v4-flash", "messages": promptMessages(snapshot: snapshot, now: Date()), "stream": false]
        do { req.httpBody = try JSONSerialization.data(withJSONObject: body) } catch { return ["ok": false, "reason": "ENCODE_ERROR"] }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let http = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard http == 200 else { return ["ok": false, "reason": "HTTP_\(http)"] }
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let choices = json["choices"] as? [[String: Any]] ?? []
            guard let content = (choices.first?["message"] as? [String: Any])?["content"] as? String,
                  let pair = parseBilingual(content) else { return ["ok": false, "reason": "INVALID_BILINGUAL_OUTPUT"] }
            let cid = snapshot["characterId"] as? String ?? ""
            let conv = snapshot["conversationId"] as? String ?? ""
            guard !cid.isEmpty, !conv.isEmpty else { return ["ok": false, "reason": "MISSING_CONTEXT_IDS"] }
            let id = "wake-" + UUID().uuidString.lowercased()
            let nowMs = Int(Date().timeIntervalSince1970 * 1000)
            var msg: [String: Any] = ["id": id, "characterId": cid, "conversationId": conv, "createdAt": nowMs, "text": pair.zh, "ja": pair.ja, "zh": pair.zh]
            if let storyline = snapshot["storylineId"] as? String { msg["storylineId"] = storyline }
            var outbox = pendingOutbox(); outbox.append(msg); defaults.set(outbox, forKey: outboxKey)
            var counts = defaults.dictionary(forKey: unreadKey) ?? [:]
            let old = (counts[cid] as? NSNumber)?.intValue ?? 0
            counts[cid] = old + 1
            defaults.set(counts, forKey: unreadKey)
            defaults.set(dayString(), forKey: dayKey)
            defaults.set(generatedToday() + 1, forKey: countKey)
            let interval = (defaults.dictionary(forKey: "gchatWakeSettings")?["intervalMinutes"] as? NSNumber)?.doubleValue ?? 360
            defaults.set(Date().addingTimeInterval(max(interval, 15) * 60).timeIntervalSince1970 * 1000, forKey: dueKey)
            scheduleNotification(id: id, title: snapshot["characterName"] as? String ?? "283Chat", body: pair.zh, characterId: cid, conversationId: conv, messageId: id)
            return ["ok": true, "messageId": id, "ja": pair.ja, "zh": pair.zh]
        } catch { return ["ok": false, "reason": "NETWORK_\(error.localizedDescription)"] }
    }

    private static func scheduleNotification(id: String, title: String, body: String, characterId: String, conversationId: String, messageId: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        content.userInfo = ["characterId": characterId, "conversationId": conversationId, "messageId": messageId]
        let req = UNNotificationRequest(identifier: "wake-message-\(id)", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false))
        #if targetEnvironment(simulator)
        // Provisional authorization is silent and does not require a user tap; lets CI verify real queue payloads.
        let options: UNAuthorizationOptions = [.alert, .sound, .provisional]
        #else
        let options: UNAuthorizationOptions = [.alert, .sound]
        #endif
        center.requestAuthorization(options: options) { granted, _ in
            guard granted else { return }
            center.add(req, withCompletionHandler: nil)
        }
    }

    /// Called by foreground WakeBridge and BGAppRefreshTask. Respects enabled/daily cap/quiet hours/next-due.
    static func runIfDue() async -> [String: Any] {
        let settings = defaults.dictionary(forKey: "gchatWakeSettings") ?? [:]
        guard settings["enabled"] as? Bool == true else { return ["ok": true, "generated": false, "reason": "disabled"] }
        if quietNow(settings) { return ["ok": true, "generated": false, "reason": "quiet_hours"] }
        let target = (settings["scheduledDailyTarget"] as? NSNumber)?.intValue ?? 2
        let hardCap = (settings["globalDailyHardCap"] as? NSNumber)?.intValue ?? 3
        let allowed = max(0, min(target, hardCap))
        if generatedToday() >= allowed { return ["ok": true, "generated": false, "reason": "daily_target_reached"] }
        if let due = defaults.object(forKey: dueKey) as? NSNumber, due.doubleValue > Date().timeIntervalSince1970 * 1000 { return ["ok": true, "generated": false, "reason": "not_due"] }
        guard let snapshot = defaults.dictionary(forKey: "gchatWakeContextSnapshot"), snapshot["characterId"] as? String != nil else { return ["ok": false, "generated": false, "reason": "NO_CONTEXT_SNAPSHOT"] }
        if defaults.bool(forKey: runningKey) { return ["ok": true, "generated": false, "reason": "already_running"] }
        defaults.set(true, forKey: runningKey)
        defer { defaults.set(false, forKey: runningKey) }
        var result = await generate(from: snapshot)
        result["generated"] = result["ok"] as? Bool ?? false
        defaults.set(result["reason"] as? String ?? "success", forKey: "gchatWakeBGLastResult")
        return result
    }

    #if targetEnvironment(simulator)
    /// CI-only: let the next selftest run reach the real engine again without waiting 15 minutes.
    /// Does not create messages, change settings, clear the outbox, or alter production code paths.
    static func resetRateStateForSimulatorTest() {
        defaults.removeObject(forKey: dayKey)
        defaults.removeObject(forKey: countKey)
        defaults.removeObject(forKey: dueKey)
    }
    #endif
}
