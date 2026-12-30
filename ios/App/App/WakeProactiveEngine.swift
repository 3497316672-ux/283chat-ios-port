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
    private static let deliveryTTLMs = 5 * 60 * 1000
    private static let retryDelayMs = 60 * 1000
    private static let claimTTLMs = 5 * 60 * 1000

    private static func rawOutbox() -> [[String: Any]] {
        return defaults.array(forKey: outboxKey) as? [[String: Any]] ?? []
    }

    private static func nowMs() -> Int {
        return Int(Date().timeIntervalSince1970 * 1000)
    }

    private static func intValue(_ value: Any?) -> Int? {
        return (value as? NSNumber)?.intValue
    }

    private static func deliveryState(_ message: [String: Any]) -> String {
        return message["deliveryState"] as? String ?? "legacy"
    }

    private static func isActiveOutboxRow(_ message: [String: Any]) -> Bool {
        let state = deliveryState(message)
        return state == "legacy" || state == "pending_delivery" || state == "claimed_delivery" || state == "delivered"
    }

    /// Counts only rows whose notification/ack has actually been confirmed.
    private static func generatedToday() -> Int {
        return defaults.string(forKey: dayKey) == dayString() ? defaults.integer(forKey: countKey) : 0
    }

    /// Pending and claimed rows keep their reservation without consuming sent quota.
    private static func reservedToday() -> Int {
        let today = dayString()
        return rawOutbox().filter { message in
            let state = deliveryState(message)
            guard state == "pending_delivery" || state == "claimed_delivery" else { return false }
            return (message["quotaDay"] as? String ?? today) == today
        }.count
    }

    /// A staged row that was never delivered must not consume quota or a real sending slot.
    private static func expireStaleDeliveries(now: Int = WakeProactiveEngine.nowMs()) -> Int {
        var messages = rawOutbox()
        var changed = false
        var expiredIds: [String] = []
        var expiredCharacters: [String: Int] = [:]
        for index in messages.indices {
            let message = messages[index]
            let state = deliveryState(message)
            guard state == "pending_delivery" || state == "claimed_delivery" else { continue }
            guard let expires = intValue(message["expiresAt"]), expires > 0, expires <= now else { continue }
            messages[index]["deliveryState"] = "expired_unsent"
            messages[index]["expiredAt"] = now
            messages[index].removeValue(forKey: "finalSentAt")
            expiredIds.append(message["id"] as? String ?? "")
            let characterId = message["characterId"] as? String ?? ""
            expiredCharacters[characterId, default: 0] += 1
            changed = true
        }
        guard changed else { return 0 }
        RuntimeLog.append("wake.expire_unsent", "count=\(expiredIds.count)")
        defaults.set(messages, forKey: outboxKey)
        if !expiredIds.isEmpty {
            let identifiers = expiredIds.filter { !$0.isEmpty }.map { "wake-message-\($0)" }
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        }
        var counts = defaults.dictionary(forKey: unreadKey) ?? [:]
        for (characterId, amount) in expiredCharacters {
            let old = (counts[characterId] as? NSNumber)?.intValue ?? 0
            counts[characterId] = max(0, old - amount)
        }
        defaults.set(counts, forKey: unreadKey)
        defaults.set(now + retryDelayMs, forKey: dueKey)
        return expiredIds.count
    }

    /// Passive view used by status/unread code. It never claims delivery or assigns a final time.
    static func pendingOutbox() -> [[String: Any]] {
        _ = expireStaleDeliveries()
        return rawOutbox().filter(isActiveOutboxRow)
    }

    /// Called only by the JS drain bridge. Staged rows are atomically claimed and receive a stable final time.
    static func drainForDelivery(limit: Int = 100) -> [[String: Any]] {
        let now = nowMs()
        _ = expireStaleDeliveries(now: now)
        var messages = rawOutbox()
        var claimed = 0
        for index in messages.indices where claimed < max(0, limit) {
            guard deliveryState(messages[index]) == "pending_delivery" else { continue }
            let finalAt = now + claimed
            messages[index]["deliveryState"] = "claimed_delivery"
            messages[index]["createdAt"] = finalAt
            messages[index]["finalSentAt"] = finalAt
            messages[index]["expiresAt"] = now + claimTTLMs
            claimed += 1
        }
        if claimed > 0 { defaults.set(messages, forKey: outboxKey) }
        if claimed > 0 { RuntimeLog.append("wake.claim_delivery", "claimed=\(claimed) limit=\(limit)") }
        return messages.filter(isActiveOutboxRow).prefix(max(0, limit)).map { $0 }
    }

    /// Confirmed delivery. Pending rows (JS ack or UN add success via the other caller) receive the final timestamp here.
    @discardableResult
    private static func commitDelivery(id: String, at: Int) -> Bool {
        var messages = rawOutbox()
        guard let index = messages.firstIndex(where: { ($0["id"] as? String) == id }) else { return false }
        let state = deliveryState(messages[index])
        guard state == "pending_delivery" || state == "claimed_delivery" else { return false }
        let stagedAt = intValue(messages[index]["createdAt"]) ?? at
        let finalAt = state == "claimed_delivery" && stagedAt > 0 ? stagedAt : at
        messages[index]["deliveryState"] = "delivered"
        messages[index]["finalSentAt"] = finalAt
        messages[index]["createdAt"] = finalAt
        messages[index]["deliveredAt"] = finalAt
        defaults.set(messages, forKey: outboxKey)
        let day = dayString(Date(timeIntervalSince1970: Double(finalAt) / 1000))
        let oldCount = defaults.string(forKey: dayKey) == day ? defaults.integer(forKey: countKey) : 0
        defaults.set(day, forKey: dayKey)
        defaults.set(oldCount + 1, forKey: countKey)
        RuntimeLog.append("wake.delivery_committed", "finalAt=\(finalAt) previousState=\(state)")
        let interval = (defaults.dictionary(forKey: "gchatWakeSettings")?["intervalMinutes"] as? NSNumber)?.doubleValue ?? 360
        defaults.set(finalAt + Int(max(interval, 15) * 60 * 1000), forKey: dueKey)
        return true
    }

    static func acknowledge(ids: [String]) {
        let now = nowMs()
        _ = expireStaleDeliveries(now: now)
        for id in ids {
            guard let message = rawOutbox().first(where: { ($0["id"] as? String) == id }) else { continue }
            let state = deliveryState(message)
            if state == "pending_delivery" || state == "claimed_delivery" {
                _ = commitDelivery(id: id, at: now)
            }
        }
        let keep = Set(ids)
        let remaining = rawOutbox().filter { !keep.contains($0["id"] as? String ?? "") }
        defaults.set(remaining, forKey: outboxKey)
        RuntimeLog.append("wake.acknowledged", "ids=\(ids.count) remaining=\(remaining.count)")
    }

    /// Removes outbox rows that the JS merge rejected as invalid (missing conversation, language guard, duplicate).
    /// Unlike a normal ack, these rows were never delivered, so they must not consume sent quota.
    static func markOutboxDropped(ids: [String]) {
        guard !ids.isEmpty else { return }
        _ = expireStaleDeliveries(now: nowMs())
        let dropIds = Set(ids)
        let all = rawOutbox()
        var counts = defaults.dictionary(forKey: unreadKey) ?? [:]
        var removed: [String] = []
        for message in all where dropIds.contains(message["id"] as? String ?? "") {
            let state = deliveryState(message)
            if state == "legacy" || state == "pending_delivery" || state == "claimed_delivery" {
                let characterId = message["characterId"] as? String ?? ""
                let old = (counts[characterId] as? NSNumber)?.intValue ?? 0
                counts[characterId] = max(0, old - 1)
            }
            removed.append(message["id"] as? String ?? "")
        }
        let remaining = all.filter { !dropIds.contains($0["id"] as? String ?? "") }
        defaults.set(remaining, forKey: outboxKey)
        defaults.set(counts, forKey: unreadKey)
        let identifiers = removed.filter { !$0.isEmpty }.map { "wake-message-\($0)" }
        if !identifiers.isEmpty {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        }
        RuntimeLog.append("wake.dropped_outbox", "count=\(removed.count) remaining=\(remaining.count)")
    }

    private static func dayString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar.current
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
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
            return stageGeneratedMessage(snapshot: snapshot, characterId: cid, conversationId: conv, ja: pair.ja, zh: pair.zh, nowMs: Int(Date().timeIntervalSince1970 * 1000))
        } catch { return ["ok": false, "reason": "NETWORK_\(error.localizedDescription)"] }
    }

    /// Stage only: reserves unread/quota and requests delivery. It does not count the message as sent.
    private static func stageGeneratedMessage(snapshot: [String: Any], characterId cid: String, conversationId conv: String, ja: String, zh: String, nowMs: Int, deliverNotification: Bool = true) -> [String: Any] {
        let id = "wake-" + UUID().uuidString.lowercased()
        var msg: [String: Any] = [
            "id": id, "characterId": cid, "conversationId": conv, "createdAt": nowMs,
            "generatedAt": nowMs, "deliveryState": "pending_delivery",
            "expiresAt": nowMs + deliveryTTLMs, "quotaDay": dayString(),
            "text": zh, "ja": ja, "zh": zh
        ]
        if let storyline = snapshot["storylineId"] as? String { msg["storylineId"] = storyline }
        var outbox = rawOutbox(); outbox.append(msg); defaults.set(outbox, forKey: outboxKey)
        var counts = defaults.dictionary(forKey: unreadKey) ?? [:]
        let old = (counts[cid] as? NSNumber)?.intValue ?? 0
        counts[cid] = old + 1
        defaults.set(counts, forKey: unreadKey)
        // Sent count/day quota is intentionally NOT incremented here. commitDelivery does that
        // only after UNUserNotificationCenter.add succeeds or the foreground JS merge acknowledges.
        let interval = (defaults.dictionary(forKey: "gchatWakeSettings")?["intervalMinutes"] as? NSNumber)?.doubleValue ?? 360
        defaults.set(nowMs + Int(max(interval, 15) * 60 * 1000), forKey: dueKey)
        if deliverNotification {
            scheduleNotification(id: id, title: snapshot["characterName"] as? String ?? "283Chat", body: zh, characterId: cid, conversationId: conv, messageId: id)
        }
        RuntimeLog.append("wake.generated_pending", "character=\(cid) notification=\(deliverNotification)")
        return ["ok": true, "messageId": id, "ja": ja, "zh": zh]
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
            center.add(req) { error in
                guard error == nil else { return }
                _ = commitDelivery(id: id, at: nowMs())
            }
        }
    }

    /// Called by foreground WakeBridge and BGAppRefreshTask. Respects enabled/daily cap/quiet hours/next-due.
    static func runIfDue() async -> [String: Any] {
        RuntimeLog.append("wake.run_if_due.begin")
        _ = expireStaleDeliveries()
        let settings = defaults.dictionary(forKey: "gchatWakeSettings") ?? [:]
        guard settings["enabled"] as? Bool == true else { return ["ok": true, "generated": false, "reason": "disabled"] }
        if quietNow(settings) { return ["ok": true, "generated": false, "reason": "quiet_hours"] }
        let target = (settings["scheduledDailyTarget"] as? NSNumber)?.intValue ?? 2
        let hardCap = (settings["globalDailyHardCap"] as? NSNumber)?.intValue ?? 3
        let allowed = max(0, min(target, hardCap))
        // delivered + still-pending reservations share the same daily target/hard cap.
        if generatedToday() + reservedToday() >= allowed { return ["ok": true, "generated": false, "reason": "daily_target_reached"] }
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

    /// Deterministic simulator regression for pending -> claim -> ack/commit, expiry/requeue and legacy rows.
    static func runLifecycleSelfTest() async -> [String: Any] {
        defaults.removeObject(forKey: outboxKey)
        defaults.removeObject(forKey: unreadKey)
        defaults.removeObject(forKey: dayKey)
        defaults.removeObject(forKey: countKey)
        defaults.removeObject(forKey: dueKey)
        let cid = "selftest-wake"
        let conv = "selftest-conv"
        let snapshot: [String: Any] = ["characterId": cid, "conversationId": conv, "characterName": "测试角色", "storylineId": "storyline-main"]
        let base = nowMs()
        let a = stageGeneratedMessage(snapshot: snapshot, characterId: cid, conversationId: conv, ja: "最終交付テストだよ。", zh: "最终交付测试。", nowMs: base, deliverNotification: false)
        let idA = a["messageId"] as? String ?? ""
        let rawA = rawOutbox().first(where: { ($0["id"] as? String) == idA })
        let pendingCreated = idA.isEmpty == false && deliveryState(rawA ?? [:]) == "pending_delivery" && intValue(rawA?["createdAt"]) == base
        let pendingNotCounted = generatedToday() == 0 && reservedToday() == 1
        let unreadAfterStage = (defaults.dictionary(forKey: unreadKey)?[cid] as? NSNumber)?.intValue == 1
        let drained = drainForDelivery(limit: 10)
        let claimed = drained.first(where: { ($0["id"] as? String) == idA })
        let claimAt = intValue(claimed?["createdAt"]) ?? -1
        let claimedStable = claimAt > 0 && deliveryState(claimed ?? [:]) == "claimed_delivery" && generatedToday() == 0 && reservedToday() == 1
        acknowledge(ids: [idA])
        let ackCommitted = generatedToday() == 1 && reservedToday() == 0 && rawOutbox().isEmpty && (intValue(defaults.object(forKey: dueKey)) ?? 0) == claimAt + 360 * 60 * 1000

        let baseB = nowMs() + 1000
        let b = stageGeneratedMessage(snapshot: snapshot, characterId: cid, conversationId: conv, ja: "お知らせを確認してね。", zh: "请查看通知。", nowMs: baseB, deliverNotification: false)
        let idB = b["messageId"] as? String ?? ""
        let actualB = baseB + 250
        let firstCommit = commitDelivery(id: idB, at: actualB)
        let duplicateCommit = commitDelivery(id: idB, at: actualB + 100)
        let rawB = rawOutbox().first(where: { ($0["id"] as? String) == idB })
        let notificationCommit = firstCommit && duplicateCommit == false && generatedToday() == 2 && reservedToday() == 0 && deliveryState(rawB ?? [:]) == "delivered" && intValue(rawB?["createdAt"]) == actualB && intValue(rawB?["finalSentAt"]) == actualB
        acknowledge(ids: [idB])
        let deliveredAckNoDoubleCount = generatedToday() == 2 && rawOutbox().isEmpty

        let baseC = nowMs() + 2000
        let c = stageGeneratedMessage(snapshot: snapshot, characterId: cid, conversationId: conv, ja: "期限切れは送らないで。", zh: "过期消息不要发送。", nowMs: baseC, deliverNotification: false)
        let idC = c["messageId"] as? String ?? ""
        let unreadBeforeExpiry = (defaults.dictionary(forKey: unreadKey)?[cid] as? NSNumber)?.intValue ?? -1
        let sentBeforeExpiry = generatedToday()
        var raw = rawOutbox()
        if let index = raw.firstIndex(where: { ($0["id"] as? String) == idC }) {
            raw[index]["expiresAt"] = baseC - 1
            defaults.set(raw, forKey: outboxKey)
        }
        let expiredCount = expireStaleDeliveries(now: baseC)
        let rawC = rawOutbox().first(where: { ($0["id"] as? String) == idC })
        let unreadAfterExpiry = (defaults.dictionary(forKey: unreadKey)?[cid] as? NSNumber)?.intValue ?? -2
        let expiryReleased = expiredCount == 1 && deliveryState(rawC ?? [:]) == "expired_unsent" && generatedToday() == sentBeforeExpiry && reservedToday() == 0 && unreadAfterExpiry == unreadBeforeExpiry - 1
        let retryScheduled = (intValue(defaults.object(forKey: dueKey)) ?? 0) == baseC + retryDelayMs
        let expiredNotDrained = drainForDelivery(limit: 10).contains(where: { ($0["id"] as? String) == idC }) == false

        raw = rawOutbox()
        let legacyId = "selftest-legacy"
        let legacyAt = baseC - 5000
        raw.append(["id": legacyId, "characterId": cid, "conversationId": conv, "createdAt": legacyAt, "text": "旧版已发送测试", "ja": "旧版テストです", "zh": "旧版已发送测试"])
        defaults.set(raw, forKey: outboxKey)
        let legacyDrained = drainForDelivery(limit: 10).first(where: { ($0["id"] as? String) == legacyId })
        let sentBeforeLegacyAck = generatedToday()
        acknowledge(ids: [legacyId])
        let legacyCompatible = intValue(legacyDrained?["createdAt"]) == legacyAt && generatedToday() == sentBeforeLegacyAck && rawOutbox().contains(where: { ($0["id"] as? String) == legacyId }) == false

        let checks: [String: Bool] = [
            "pendingCreated": pendingCreated, "pendingNotCounted": pendingNotCounted, "unreadAfterStage": unreadAfterStage,
            "claimedStable": claimedStable, "ackCommitted": ackCommitted, "notificationCommit": notificationCommit,
            "deliveredAckNoDoubleCount": deliveredAckNoDoubleCount, "expiryReleased": expiryReleased,
            "retryScheduled": retryScheduled, "expiredNotDrained": expiredNotDrained, "legacyCompatible": legacyCompatible
        ]
        let passed = checks.values.allSatisfy { $0 }
        defaults.removeObject(forKey: outboxKey)
        defaults.removeObject(forKey: unreadKey)
        defaults.removeObject(forKey: dayKey)
        defaults.removeObject(forKey: countKey)
        defaults.removeObject(forKey: dueKey)
        var report: [String: Any] = ["ok": passed, "checks": checks, "claimAt": claimAt, "notificationFinalAt": actualB, "expiryRetryAt": baseC + retryDelayMs]
        return report
    }
    #endif
}

/// Persistent metadata-only runtime log for background diagnostics.
final class RuntimeLog {
    private static let queue = DispatchQueue(label: "com.local.chat283.runtime-log")
    private static let maxBytes = 512 * 1024

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("283Chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("runtime-log.ndjson")
    }

    static func redact(_ input: String) -> String {
        var text = input.replacingOccurrences(of: "\\bsk-[A-Za-z0-9_-]{10,}\\b", with: "sk-***", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)Bearer\\s+[A-Za-z0-9._~+/=-]+", with: "Bearer ***", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)(api[-_]?key|access[-_]?token|refresh[-_]?token|secret|password|authorization)(\\s*[\\\"']?\\s*[:=]\\s*[\\\"']?)[^\\s\\\"',}]+", with: "$1$2***", options: .regularExpression)
        text = text.replacingOccurrences(of: "(https?://[^?\\s\\\"']+)\\?[^\\s\\\"']+", with: "$1?***", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\b[A-Za-z0-9_-]{32,}\\b", with: "[redacted-long-token]", options: .regularExpression)
        return text
    }

    static func append(_ event: String, _ detail: String = "") {
        let safeEvent = redact(event).replacingOccurrences(of: "\\s+", with: "_", options: .regularExpression)
        let safeDetail = String(redact(detail).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).prefix(1800))
        let stamp = ISO8601DateFormatter().string(from: Date())
        queue.async {
            let row: [String: Any] = ["ts": stamp, "level": "info", "source": "ios-native", "event": safeEvent, "detail": safeDetail]
            guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), let line = String(data: data, encoding: .utf8) else { return }
            let url = fileURL
            var existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if existing.utf8.count > maxBytes {
                let tail = String(existing.suffix(192 * 1024))
                existing = tail.split(separator: "\n", omittingEmptySubsequences: true).dropFirst().joined(separator: "\n") + "\n"
            }
            existing += line + "\n"
            try? existing.data(using: .utf8)?.write(to: url, options: .atomic)
        }
    }

    static func read() -> String { queue.sync { (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "" } }

    static func clear() {
        queue.sync { try? FileManager.default.removeItem(at: fileURL) }
        append("runtime.log_cleared")
    }
}
