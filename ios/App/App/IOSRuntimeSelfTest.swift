import Foundation
import UIKit
import Capacitor

/// Receives a JSON report from the simulator-only JavaScript bridge probe and writes it to Documents.
/// Registered only for simulator builds, so normal iPhone/Release never exposes this test hook.
@objc(IOSTestReporterPlugin)
public class IOSTestReporterPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "IOSTestReporterPlugin"
    public let jsName = "IOSTestReporter"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "report", returnType: CAPPluginReturnPromise)
    ]

    @objc func report(_ call: CAPPluginCall) {
        guard let json = call.getString("json"), let data = json.data(using: .utf8) else {
            call.reject("Missing self-test JSON", "INVALID_REPORT")
            return
        }
        do {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            let name = call.getString("name") ?? "ios-runtime-selftest.json"
            guard ["ios-runtime-selftest.json", "ios-ui-reload-selftest.json", "ios-real-api-selftest.json"].contains(name) else {
                call.reject("Unsupported report name", "INVALID_NAME")
                return
            }
            try data.write(to: docs.appendingPathComponent(name), options: .atomic)
            call.resolve(["written": true])
        } catch {
            call.reject("Could not write self-test result", "IO_ERROR", error)
        }
    }
}
