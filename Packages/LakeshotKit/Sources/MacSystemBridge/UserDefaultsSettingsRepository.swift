import CoreDomain
import Foundation

/// Thread-safe persistence adapter for LakeshotSettings.
public final class UserDefaultsSettingsRepository: SettingsRepositoryProtocol, Sendable {
    private let storageKey = "com.mainlake.lakeshot.settings.v1"

    public init() {}

    public func loadSettings() -> LakeshotSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(LakeshotSettings.self, from: data) else {
            return LakeshotSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: LakeshotSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
