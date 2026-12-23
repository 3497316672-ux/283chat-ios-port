import Foundation
import WebKit
import Capacitor

/// Debug-only bridge probe, enabled by a simulator launch environment variable. Never used in normal app flow.
enum IOSRuntimeSelfTest {
    private static var scheduled = false
    static func scheduleIfRequested(webView: WKWebView?) {
        #if targetEnvironment(simulator)
        let enabled = true
        #else
        let enabled = false
        #endif
        guard enabled, !scheduled else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        guard let webView = webView else {
            try? "waiting-for-webview".write(to: docs.appendingPathComponent("ios-runtime-selftest.status"), atomically: true, encoding: .utf8)
            return
        }
        scheduled = true
        try? "scheduled".write(to: docs.appendingPathComponent("ios-runtime-selftest.status"), atomically: true, encoding: .utf8)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            let script = """
            const P = window.Capacitor && window.Capacitor.Plugins;
            if (!P) return JSON.stringify({ok:false,error:"Capacitor.Plugins unavailable"});
            const names = ["NativeCore","LoreCore","WakeBridge","ReplyNotify","BackupFile","MemoryFile"];
            const plugins = Object.fromEntries(names.map(n => [n, !!P[n]]));
            const out = {plugins, ready: document.readyState, bodyStart: document.body.innerText.slice(0,120)};
            try {
              out.config = await P.NativeCore.getConfig();
              out.keyStatus = await P.NativeCore.keyStatus();
              out.databaseEmpty = typeof P.NativeCore.loadDatabase === "function";
              out.loreStatus = await P.LoreCore.status();
              const oldWake = await P.WakeBridge.getSettings();
              const marker = "selftest-" + Date.now();
              await P.WakeBridge.saveSettings({settings: Object.assign({}, oldWake, {__bridgeSelfTest: marker})});
              const savedWake = await P.WakeBridge.getSettings();
              out.wakeSettingsRoundTrip = savedWake.__bridgeSelfTest === marker;
              await P.WakeBridge.saveSettings({settings: oldWake});
              out.wakeStatus = await P.WakeBridge.getStatus();
              out.replyNavigation = await P.ReplyNotify.consumeNavigation();
              const counts = await P.WakeBridge.unreadCounts();
              out.outbox = await P.WakeBridge.drainOutbox();
              out.ok = Object.values(plugins).every(Boolean) && out.wakeSettingsRoundTrip && out.loreStatus && typeof out.loreStatus.imported === "boolean";
            } catch (error) { out.error = String(error); out.ok = false; }
            return JSON.stringify(out);
            """
            webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                let payload: String
                switch result {
                case .success(let value): payload = value as? String ?? String(describing: value)
                case .failure(let error): payload = "{\"ok\":false,\"error\":\"\(error.localizedDescription.replacingOccurrences(of: "\"", with: "\\\""))\"}"
                }
                try? payload.write(to: docs.appendingPathComponent("ios-runtime-selftest.json"), atomically: true, encoding: .utf8)
                print("GCHAT_IOS_SELFTEST_RESULT \(payload)")
            }
        }
    }
}
