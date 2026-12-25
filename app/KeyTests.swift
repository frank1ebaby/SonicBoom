// Which Test in Settings ▸ TTS API Providers may show its result (0.10.1, R3-03).

import Foundation

/// The latest test of each engine. An older one, or one from before the model or key changed, has
/// no place to report any more: its result would read as the new choice's.
struct KeyTests {
    private var latest: [EngineKind: (id: UUID, name: String)] = [:]

    /// `name` is what the test ran with, for its result.
    mutating func start(_ engine: EngineKind, id: UUID, name: String) { latest[engine] = (id, name) }

    mutating func forget(_ engine: EngineKind) { latest[engine] = nil }

    /// The test that just ended, or nil if its result no longer counts.
    mutating func finish(_ id: UUID) -> (engine: EngineKind, name: String)? {
        guard let test = latest.first(where: { $0.value.id == id }) else { return nil }
        latest[test.key] = nil
        return (test.key, test.value.name)
    }
}
