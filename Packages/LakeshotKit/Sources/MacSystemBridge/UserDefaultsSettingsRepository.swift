import CoreDomain
import Foundation

/// Thread-safe persistence adapter for LakeshotSettings.
public final class UserDefaultsSettingsRepository: SettingsRepositoryProtocol, Sendable {
    private let storageKey = "com.mainlake.lakeshot.settings.v1"

    public init() {}

    public func loadSettings() -> LakeshotSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = Self.decodeTolerantly(data) else {
            return LakeshotSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: LakeshotSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }

    /// Decodes settings saved by any earlier version: values the user saved win, and any field that
    /// version did not know yet takes its current default — instead of the whole file being discarded
    /// (which reset every preference after an update that added a setting).
    public static func decodeTolerantly(
        _ data: Data,
        defaults: LakeshotSettings = LakeshotSettings()
    ) -> LakeshotSettings? {
        let decoder = JSONDecoder()
        if let exact = try? decoder.decode(LakeshotSettings.self, from: data) {
            return exact
        }
        guard let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaultsData = try? JSONEncoder().encode(defaults),
              let defaultsObject = try? JSONSerialization.jsonObject(with: defaultsData) as? [String: Any] else {
            return nil
        }
        let merged = overlay(stored, onto: defaultsObject)
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged) else {
            return nil
        }
        return try? decoder.decode(LakeshotSettings.self, from: mergedData)
    }

    /// Recursively lays saved values over defaults. Nested objects are merged key by key when they
    /// describe the same shape (share a key); otherwise the saved object replaces the default whole,
    /// which is what an enum with payloads (`{"muted":{}}` vs `{"entireSystem":{}}`) needs.
    private static func overlay(_ stored: [String: Any], onto defaults: [String: Any]) -> [String: Any] {
        var result = defaults
        for (key, storedValue) in stored {
            if let storedDict = storedValue as? [String: Any],
               let defaultDict = defaults[key] as? [String: Any],
               !Set(storedDict.keys).isDisjoint(with: defaultDict.keys) {
                result[key] = overlay(storedDict, onto: defaultDict)
            } else {
                result[key] = storedValue
            }
        }
        return result
    }
}
