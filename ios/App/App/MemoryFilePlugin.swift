import Foundation
import UIKit
import UniformTypeIdentifiers
import Capacitor

@objc(MemoryFilePlugin)
public class MemoryFilePlugin: CAPPlugin, CAPBridgedPlugin, UIDocumentPickerDelegate {
    public let identifier = "MemoryFilePlugin"
    public let jsName = "MemoryFile"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "openMemoryPack", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "saveMemoryPack", returnType: CAPPluginReturnPromise)
    ]
    private var pendingCall: CAPPluginCall?
    private var exportURL: URL?

    @objc func openMemoryPack(_ call: CAPPluginCall) {
        pendingCall = call
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        DispatchQueue.main.async { self.bridge?.viewController?.present(picker, animated: true) }
    }

    @objc func saveMemoryPack(_ call: CAPPluginCall) {
        guard let text = call.getString("data"), let data = text.data(using: .utf8) else { call.reject("记忆包内容无效", "INVALID_DATA"); return }
        let rawName = call.getString("fileName") ?? "memory-pack.283mem"
        let name = rawName.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try data.write(to: url, options: .atomic) } catch { call.reject("无法写入记忆包文件", "IO_ERROR", error); return }
        pendingCall = call
        exportURL = url
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = self
        DispatchQueue.main.async { self.bridge?.viewController?.present(picker, animated: true) }
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let call = pendingCall else { return }
        pendingCall = nil
        guard let first = urls.first else { call.resolve(["cancelled": true]); return }
        if let exportURL = exportURL {
            self.exportURL = nil
            call.resolve(["cancelled": false, "fileName": first.lastPathComponent.isEmpty ? exportURL.lastPathComponent : first.lastPathComponent])
            return
        }
        let scoped = first.startAccessingSecurityScopedResource()
        defer { if scoped { first.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: first), let text = String(data: data, encoding: .utf8) else { call.reject("无法读取记忆包文件", "READ_FAILED"); return }
        call.resolve(["cancelled": false, "fileName": first.lastPathComponent, "data": text])
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pendingCall?.resolve(["cancelled": true])
        pendingCall = nil
        exportURL = nil
    }
}
