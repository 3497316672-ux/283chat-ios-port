import Foundation
import UIKit
import UniformTypeIdentifiers
import Compression
import SQLite3
import Capacitor

@objc(LoreCorePlugin)
public class LoreCorePlugin: CAPPlugin, CAPBridgedPlugin, UIDocumentPickerDelegate {
    public let identifier = "LoreCorePlugin"
    public let jsName = "LoreCore"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "pickAndImport", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "importTestFixture", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "remove", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "search", returnType: CAPPluginReturnPromise)
    ]
    private var pendingCall: CAPPluginCall?
    private var dbURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Lore", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("283chat-lore.sqlite")
    }
    private let importedAtKey = "gchatLoreImportedAt"

    private func emptyStatus() -> [String: Any] {
        return ["imported": false, "packageVersion": NSNull(), "importedAt": NSNull(), "chunkCount": 0, "documentCount": 0, "characterCount": 0, "embeddingModel": NSNull(), "embeddingDimensions": 0, "fileBytes": 0]
    }

    private func queryMeta(_ path: URL) -> [String: String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_close(db) }
        var result: [String: String] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT key,value FROM meta", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let k = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) {
                    result[String(cString: k)] = String(cString: v)
                }
            }
        }
        sqlite3_finalize(stmt)
        return result
    }

    private func statusObject() -> [String: Any] {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return emptyStatus() }
        let meta = queryMeta(dbURL)
        guard meta["format"] == "283chat.lore" else { return emptyStatus() }
        let size = (try? FileManager.default.attributesOfItem(atPath: dbURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return ["imported": true, "packageVersion": meta["package_version"] ?? NSNull(), "importedAt": UserDefaults.standard.string(forKey: importedAtKey) ?? NSNull(), "chunkCount": Int(meta["chunk_count"] ?? "0") ?? 0, "documentCount": Int(meta["document_count"] ?? "0") ?? 0, "characterCount": Int(meta["character_count"] ?? "0") ?? 0, "embeddingModel": meta["embedding_model"] ?? NSNull(), "embeddingDimensions": Int(meta["embedding_dimensions"] ?? "0") ?? 0, "fileBytes": size]
    }

    @objc func status(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .userInitiated).async {
            let value = self.statusObject()
            DispatchQueue.main.async { call.resolve(value) }
        }
    }

    @objc func pickAndImport(_ call: CAPPluginCall) {
        pendingCall = call
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        DispatchQueue.main.async { self.bridge?.viewController?.present(picker, animated: true) }
    }

    @objc func remove(_ call: CAPPluginCall) {
        pendingCall = nil
        try? FileManager.default.removeItem(at: dbURL)
        UserDefaults.standard.removeObject(forKey: importedAtKey)
        call.resolve(emptyStatus())
    }

    /// Gzip member -> raw deflate -> Compression's zlib decoder. ISIZE is taken from the gzip trailer.
    private func gunzip(_ input: Data) -> Data? {
        guard input.count > 18, input[0] == 0x1f, input[1] == 0x8b, input[2] == 8 else { return nil }
        let flags = input[9]
        if flags & 0xe0 != 0 { return nil }
        var offset = 10
        func u16(_ at: Int) -> Int { return Int(input[at]) | Int(input[at + 1]) << 8 }
        if flags & 0x04 != 0 { guard offset + 2 <= input.count else { return nil }; let extra = u16(offset); offset += 2 + extra; guard offset <= input.count else { return nil } }
        for flag: UInt8 in [0x08, 0x10, 0x02] {
            if flags & flag != 0 {
                if flag == 0x02 { guard offset + 2 <= input.count else { return nil }; offset += 2; continue }
                while offset < input.count && input[offset] != 0 { offset += 1 }
                offset += 1
                guard offset <= input.count else { return nil }
            }
        }
        guard offset < input.count - 8 else { return nil }
        let trailer = input.count - 8
        let size = UInt32(input[trailer + 4]) | UInt32(input[trailer + 5]) << 8 | UInt32(input[trailer + 6]) << 16 | UInt32(input[trailer + 7]) << 24
        guard size > 0, size <= 512 * 1024 * 1024, let deflate = input.subdata(in: offset..<trailer) as Data? else { return nil }
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(size))
        defer { out.deallocate() }
        let decoded = deflate.withUnsafeBytes { raw -> Int in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(out, Int(size), ptr, deflate.count, nil, COMPRESSION_ZLIB)
        }
        guard decoded == Int(size) else { return nil }
        return Data(bytes: out, count: decoded)
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let call = pendingCall else { return }
        pendingCall = nil
        guard let url = urls.first else { call.resolve(["cancelled": true]); return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "283lore" else { call.reject("请选择 .283lore 剧情包", "INVALID_FILE"); return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let compressed = try? Data(contentsOf: url), let sqlite = self.gunzip(compressed) else { call.reject("剧情库解压失败或文件损坏", "DECOMPRESS_FAILED"); return }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("lore-\(UUID().uuidString).sqlite")
            do { try sqlite.write(to: temp, options: .atomic) } catch { call.reject("无法创建临时剧情库", "IO_ERROR", error); return }
            defer { try? FileManager.default.removeItem(at: temp) }
            let meta = self.queryMeta(temp)
            guard meta["format"] == "283chat.lore", Int(meta["embedding_dimensions"] ?? "0") ?? 0 > 0 else { call.reject("不是有效的283Chat新版剧情包", "INVALID_PACKAGE"); return }
            do {
                if FileManager.default.fileExists(atPath: self.dbURL.path) { try FileManager.default.removeItem(at: self.dbURL) }
                try FileManager.default.moveItem(at: temp, to: self.dbURL)
                UserDefaults.standard.set(ISO8601DateFormatter().string(from: Date()), forKey: self.importedAtKey)
                let value = self.statusObject()
                DispatchQueue.main.async { call.resolve(value) }
            } catch { call.reject("保存剧情库失败", "IO_ERROR", error) }
        }
    }

    /// Simulator-only deterministic test hook; reads the known fixture copied into the app's Documents by CI.
    @objc func importTestFixture(_ call: CAPPluginCall) {
        #if targetEnvironment(simulator)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("ios-lore-fixture.283lore")
        DispatchQueue.global(qos: .userInitiated).async {
            guard let compressed = try? Data(contentsOf: url), let sqlite = self.gunzip(compressed) else { call.reject("fixture decompress failed", "DECOMPRESS_FAILED"); return }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("lore-fixture-\(UUID().uuidString).sqlite")
            do { try sqlite.write(to: temp, options: .atomic) } catch { call.reject("fixture temp write failed", "IO_ERROR", error); return }
            defer { try? FileManager.default.removeItem(at: temp) }
            let meta = self.queryMeta(temp)
            guard meta["format"] == "283chat.lore", meta["package_version"] == "ios-selftest-v1" else { call.reject("invalid fixture package", "INVALID_PACKAGE"); return }
            do {
                if FileManager.default.fileExists(atPath: self.dbURL.path) { try FileManager.default.removeItem(at: self.dbURL) }
                try FileManager.default.moveItem(at: temp, to: self.dbURL)
                UserDefaults.standard.set(ISO8601DateFormatter().string(from: Date()), forKey: self.importedAtKey)
                let value = self.statusObject()
                DispatchQueue.main.async { call.resolve(value) }
            } catch { call.reject("fixture install failed", "IO_ERROR", error) }
        }
        #else
        call.unimplemented("Fixture import is simulator-only")
        #endif
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pendingCall?.resolve(["cancelled": true])
        pendingCall = nil
    }

    private func cosine(_ query: [Double], _ stored: Data) -> Double? {
        let dims = stored.count / 4
        guard dims > 0, dims == query.count else { return nil }
        var dot = 0.0, qnorm = 0.0, dnorm = 0.0
        stored.withUnsafeBytes { raw in
            let floats = raw.bindMemory(to: Float32.self)
            for i in 0..<dims {
                let a = query[i], b = Double(floats[i])
                dot += a * b; qnorm += a * a; dnorm += b * b
            }
        }
        guard qnorm > 0, dnorm > 0 else { return nil }
        return dot / sqrt(qnorm * dnorm)
    }

    @objc func search(_ call: CAPPluginCall) {
        let characterId = call.getString("characterId") ?? ""
        guard !characterId.isEmpty else { call.reject("剧情检索缺少角色 id", "INVALID_CHARACTER"); return }
        guard let raw = call.options["queryVector"] as? [NSNumber], !raw.isEmpty else { call.reject("剧情检索缺少查询向量", "INVALID_VECTOR"); return }
        let query = raw.map { $0.doubleValue }
        var limit = call.getInt("limit") ?? 10
        if limit <= 0 { call.resolve(["results": []]); return }
        limit = min(limit, 100)
        DispatchQueue.global(qos: .userInitiated).async {
            guard FileManager.default.fileExists(atPath: self.dbURL.path) else { call.resolve(["results": []]); return }
            var db: OpaquePointer?
            guard sqlite3_open_v2(self.dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { call.reject("无法打开剧情库", "DB_OPEN"); return }
            defer { sqlite3_close(db) }
            let sql = """
                SELECT c.id,c.document_id,c.text_zh,c.embedding_text,c.speakers_json,c.event_title,c.chapter_title,v.vector
                FROM chunks c JOIN chunk_vectors v ON v.chunk_id=c.id
                JOIN documents d ON d.id=c.document_id
                WHERE EXISTS (SELECT 1 FROM chunk_characters cc WHERE cc.chunk_id=c.id AND cc.character_id IN (?, 'global'))
                GROUP BY c.id ORDER BY c.id
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { call.reject("剧情库结构不匹配", "DB_SCHEMA"); return }
            sqlite3_bind_text(stmt, 1, characterId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            var scored: [(Double, [String: Any])] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let blob = sqlite3_column_blob(stmt, 7) else { continue }
                let bytes = Int(sqlite3_column_bytes(stmt, 7))
                let vector = Data(bytes: blob, count: bytes)
                guard let score = self.cosine(query, vector) else { continue }
                let id = Int(sqlite3_column_int64(stmt, 0))
                let documentId = Int(sqlite3_column_int64(stmt, 1))
                let text = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let embeddingText = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                let speakersJSON = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? "[]"
                let speakers = (try? JSONSerialization.jsonObject(with: Data(speakersJSON.utf8))) as? [String] ?? []
                var row: [String: Any] = ["id": id, "documentId": documentId, "text": text, "embeddingText": embeddingText, "speakers": speakers, "score": score]
                if let event = sqlite3_column_text(stmt, 5) { row["eventTitle"] = String(cString: event) } else { row["eventTitle"] = NSNull() }
                if let chapter = sqlite3_column_text(stmt, 6) { row["chapterTitle"] = String(cString: chapter) } else { row["chapterTitle"] = NSNull() }
                scored.append((score, row))
            }
            sqlite3_finalize(stmt)
            scored.sort { $0.0 > $1.0 }
            let results = scored.prefix(limit).map { $0.1 }
            DispatchQueue.main.async { call.resolve(["results": results]) }
        }
    }
}
