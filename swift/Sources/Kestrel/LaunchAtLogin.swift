import Foundation
import ServiceManagement

/// Starts Kestrel when the user logs in (ServiceManagement, macOS 13 and later).
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Registers or unregisters the main app and returns the resulting state.
    @discardableResult
    static func set(_ on: Bool) -> Bool {
        do {
            if on {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Kestrel: launch at login change failed: \(error.localizedDescription)")
        }
        return isEnabled
    }
}
