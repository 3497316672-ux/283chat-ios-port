import SwiftUI
import Capacitor

class NativeBridgeViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(NativeCorePlugin())
        bridge?.registerPluginInstance(ReplyNotifyPlugin())
        bridge?.registerPluginInstance(BackupFilePlugin())
        bridge?.registerPluginInstance(MemoryFilePlugin())
    }
}

public struct CapacitorView: UIViewControllerRepresentable {
    public func makeUIViewController(context: Context) -> CAPBridgeViewController {
        NativeBridgeViewController()
    }

    public func updateUIViewController(_ vc: CAPBridgeViewController, context: Context) {}
}
