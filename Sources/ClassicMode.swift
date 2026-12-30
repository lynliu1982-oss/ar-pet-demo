import Foundation

// A new key prevents earlier builds' opt-out defaults from silently enabling
// work during the first comparison. Voice, appearance and name are untouched.
struct ComparisonOptions: Codable, Equatable {
    var navigation = false
    var companion = false
    var fetch = false
    var debug = false
    var pauseBank = false

    var isClassic: Bool { self == Self() }
    var needsDepth: Bool { navigation || (fetch && !pauseBank) }

    private static let key = "arpet.comparison.v1"
    static func read(_ defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
              var result = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        // Retire the visual map, including persisted settings from previous builds.
        result.debug = false
        if result.pauseBank { result.fetch = false }
        return result
    }
    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

// Build 8 projects the goal onto the dog's XZ plane and chooses one short
// straight route. The existing gait and six-ray collision tests execute it.
enum ClassicMove: Equatable {
    case stay
    case lookUp
    case walk(yaw: Float, metres: Float, greet: Bool)

    static func resolve(from start: SIMD2<Float>, to target: SIMD2<Float>, owner: Bool) -> Self {
        let d = target - start
        let length = (d.x*d.x + d.y*d.y).squareRoot()
        guard length.isFinite else { return .stay }
        let stop: Float = owner ? 0.65 : 0.15
        guard length > stop else { return owner ? .lookUp : .stay }
        return .walk(yaw: atan2(d.x,d.y), metres: min(length-stop,owner ? 5 : 3), greet: owner)
    }
}

// Measure intervals between scene callbacks, without streaming samples to
// SwiftUI or accumulating frames. A change of configuration starts a new run.
struct SceneTiming {
    private var previous: Double?
    private(set) var longest: Double = 0
    private(set) var stalls = 0
    private(set) var seconds: Double = 0
    mutating func record(_ now: Double) {
        guard now.isFinite else { return }
        defer { previous = now }
        guard let previous, now > previous else { return }
        let delta = now - previous
        seconds += delta
        longest = max(longest,delta)
        if delta > 0.100 { stalls += 1 }
    }
    mutating func pause() { previous = nil }
}
