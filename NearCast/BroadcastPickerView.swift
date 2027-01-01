import ReplayKit
import SwiftUI

/// Wraps RPSystemBroadcastPickerView and dynamically resolves the embedded Broadcast Extension
/// bundle identifier so it continues working even after sideloading tools rewrite Bundle IDs.
struct BroadcastPickerRepresentable: UIViewRepresentable {
    let triggerToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = Self.resolveBroadcastExtensionBundleID()
        picker.showsMicrophoneButton = false
        picker.backgroundColor = .clear
        for subview in picker.subviews {
            if let button = subview as? UIButton {
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.alpha = 0.02
            }
        }
        context.coordinator.pickerView = picker
        context.coordinator.lastTriggerToken = triggerToken
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        context.coordinator.pickerView = uiView
        if triggerToken != context.coordinator.lastTriggerToken {
            context.coordinator.lastTriggerToken = triggerToken
            context.coordinator.triggerPicker()
        }
    }

    final class Coordinator {
        weak var pickerView: RPSystemBroadcastPickerView?
        var lastTriggerToken: Int = 0

        func triggerPicker() {
            guard let picker = pickerView else { return }
            for subview in picker.subviews {
                if let button = subview as? UIButton {
                    button.sendActions(for: .touchUpInside)
                    return
                }
            }
        }
    }

    static func resolveBroadcastExtensionBundleID() -> String? {
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let urls = try? FileManager.default.contentsOfDirectory(
               at: plugInsURL,
               includingPropertiesForKeys: nil
           ) {
            for url in urls where url.pathExtension == "appex" {
                if let bundle = Bundle(url: url),
                   let ext = bundle.infoDictionary?["NSExtension"] as? [String: Any],
                   let point = ext["NSExtensionPointIdentifier"] as? String,
                   point == "com.apple.broadcast-services-upload",
                   let identifier = bundle.bundleIdentifier {
                    return identifier
                }
            }
        }
        if let mainID = Bundle.main.bundleIdentifier {
            return mainID + ".broadcast"
        }
        return nil
    }
}
