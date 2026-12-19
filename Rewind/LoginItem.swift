import Foundation
import ServiceManagement

/// "Open at login", backed by `SMAppService` (macOS 13 and later).
///
/// The system owns this state: the user can also switch it in System Settings ›
/// General › Login Items. It is therefore read back from the service instead of
/// being stored in UserDefaults.
@MainActor
final class LoginItem: ObservableObject {
    /// False on macOS 12, where `SMAppService` does not exist.
    static var isSupported: Bool {
        if #available(macOS 13.0, *) { return true }
        return false
    }

    @Published private(set) var isEnabled = false
    /// Registered, but switched off by the user in System Settings.
    @Published private(set) var needsApproval = false
    @Published private(set) var errorMessage: String?

    init() {
        refresh()
    }

    func refresh() {
        guard #available(macOS 13.0, *) else { return }
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled
        needsApproval = status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}
