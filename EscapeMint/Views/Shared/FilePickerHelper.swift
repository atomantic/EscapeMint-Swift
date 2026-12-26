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
    onCreate: ((NSOpenPanel) -> Void)? = nil,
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

    onCreate?(panel)

    let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
        onDismiss?()
        if response == .OK, let url = panel.url {
            completion(url)
        }
    }

    if let window = NSApp.keyWindow {
        panel.beginSheetModal(for: window, completionHandler: handleResponse)
    } else {
        panel.begin(completionHandler: handleResponse)
    }
    return panel
}
#endif
