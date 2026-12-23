import SwiftUI
import Capacitor

class NativeBridgeViewController: CAPBridgeViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        IOSRuntimeSelfTest.scheduleIfRequested(webView: webView)
    }

    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(NativeCorePlugin())
        bridge?.registerPluginInstance(ReplyNotifyPlugin())
        bridge?.registerPluginInstance(BackupFilePlugin())
        bridge?.registerPluginInstance(MemoryFilePlugin())
        bridge?.registerPluginInstance(LoreCorePlugin())
        bridge?.registerPluginInstance(WakeBridgePlugin())
        IOSRuntimeSelfTest.scheduleIfRequested(webView: webView)
    }
}

public struct CapacitorView: UIViewControllerRepresentable {
    public func makeUIViewController(context: Context) -> CAPBridgeViewController {
        NativeBridgeViewController()
    }

    public func updateUIViewController(_ vc: CAPBridgeViewController, context: Context) {}
}
