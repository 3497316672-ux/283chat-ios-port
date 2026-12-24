import SwiftUI
import Capacitor

class NativeBridgeViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(NativeCorePlugin())
        bridge?.registerPluginInstance(ReplyNotifyPlugin())
        bridge?.registerPluginInstance(BackupFilePlugin())
        bridge?.registerPluginInstance(MemoryFilePlugin())
        bridge?.registerPluginInstance(LoreCorePlugin())
        bridge?.registerPluginInstance(WakeBridgePlugin())
        #if targetEnvironment(simulator)
        bridge?.registerPluginInstance(IOSTestReporterPlugin())
        #endif
    }
}

public struct CapacitorView: UIViewControllerRepresentable {
    public func makeUIViewController(context: Context) -> CAPBridgeViewController {
        NativeBridgeViewController()
    }

    public func updateUIViewController(_ vc: CAPBridgeViewController, context: Context) {}
}
