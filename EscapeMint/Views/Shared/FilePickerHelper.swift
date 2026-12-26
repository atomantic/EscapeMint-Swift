#if os(macOS)
import AppKit
import UniformTypeIdentifiers

@MainActor
@discardableResult
func showOpenPanel(
    title: String,
    message: String,
    canChooseFiles: Bool,
    canChooseDirectories: Bool,
    allowedContentTypes: [UTType],
    canCreateDirectories: Bool = false,
    treatsFilePackagesAsDirectories: Bool = false,
    onDismiss: (() -> Void)? = nil,
    completion: @escaping (URL) -> Void
) -> NSOpenPanel {
    let panel = NSOpenPanel()
    panel.title = title
    panel.message = message
    panel.canChooseFiles = canChooseFiles
    panel.canChooseDirectories = canChooseDirectories
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = allowedContentTypes
    panel.canCreateDirectories = canCreateDirectories
    panel.treatsFilePackagesAsDirectories = treatsFilePackagesAsDirectories

    if let window = NSApp.keyWindow {
        panel.beginSheetModal(for: window) { response in
            onDismiss?()
            if response == .OK, let url = panel.url {
                completion(url)
            }
        }
    } else {
        let response = panel.runModal()
        onDismiss?()
        if response == .OK, let url = panel.url {
            completion(url)
        }
    }
    return panel
}
#endif
