import CoreDomain
import Foundation
import ServiceManagement

/// "Open at Login" backed by `SMAppService.mainApp` (macOS 13+): no helper bundle, and the user
/// can always see and revoke it in System Settings > General > Login Items.
public struct MacLoginItemService: LoginItemServiceProtocol {
    public init() {}

    public func currentState() -> LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .notRegistered: return .disabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            guard service.status != .enabled else { return }
            try service.register()
        } else {
            guard service.status != .notRegistered else { return }
            try service.unregister()
        }
    }

    public static func openLoginItemsSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
