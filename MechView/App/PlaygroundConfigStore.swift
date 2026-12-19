import Foundation
import MechViewKit

/// Keeps the Prompt Playground's settings as ONE JSON blob of `GeminiRunConfig` in `UserDefaults`
/// and hands it to the pipeline as a `Sendable` copy. A missing or unreadable blob means the
/// default config, never a crash.
struct PlaygroundConfigStore: RunConfigProviding {
    static let key = "mechview.playground.config.v1"

    // `UserDefaults` is documented as thread-safe but is not marked `Sendable` in this SDK.
    // It is only read and written whole (one key), so sharing the reference is safe.
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func runConfig() -> GeminiRunConfig {
        guard let data = defaults.data(forKey: Self.key),
              let config = try? JSONDecoder().decode(GeminiRunConfig.self, from: data) else {
            return GeminiRunConfig()
        }
        return config
    }

    func save(_ config: GeminiRunConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func reset() {
        defaults.removeObject(forKey: Self.key)
    }
}
