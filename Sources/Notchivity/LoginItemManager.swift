import ServiceManagement
import SwiftUI

@MainActor
final class LoginItemManager: ObservableObject {
    static let shared = LoginItemManager()
    @Published private(set) var isEnabled: Bool
    /// Set for a moment after a change fails, for the row to show.
    @Published private(set) var lastError: String?
    private let service = SMAppService.mainApp

    /// Launch at login needs the bundle in /Applications.
    static var inApplications: Bool { Bundle.main.bundleURL.path.hasPrefix("/Applications/") }

    init() { isEnabled = service.status == .enabled }

    /// macOS may hold a new login item for approval; then its Login Items pane opens, so the
    /// switch snapping back is not left unexplained.
    func setEnabled(_ enabled: Bool) {
        do {
            try enabled ? service.register() : service.unregister()
        } catch {
            lastError = "could not change login item"
            Task {
                try? await Task.sleep(for: .seconds(2))
                lastError = nil
            }
        }
        if enabled, service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        isEnabled = service.status == .enabled
    }
}
