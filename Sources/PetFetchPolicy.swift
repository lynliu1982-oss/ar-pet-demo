import Foundation

enum FetchPolicy {
    static let radius: Float = 0.065
    static let contactDistance: Float = 0.16
    static func launch(horizontal: Float, upward: Float) -> (side: Float, speed: Float, up: Float) {
        let side = min(0.75, max(-0.75, horizontal / 180))
        let power = min(1, max(0, upward / 180))
        return (side, 0.9 + 1.5 * power, 1.1 + 1.3 * power)
    }
    static func pickup(grid: NavGrid, from dog: NavPoint, ball: NavPoint) -> NavPoint? {
        guard grid.free.contains(NavCell(ball)) else { return nil }
        let options = grid.free.filter {
            let d = navDistance($0.center, ball)
            return d >= 0.30 && d <= 0.52 && grid.clear($0.center, ball)
        }.sorted { navDistance($0.center,dog) < navDistance($1.center,dog) }.prefix(12)
        for option in options {
            if Task.isCancelled { return nil }
            if grid.route(from: dog, to: .point(option.center)) != nil { return option.center }
        }
        return nil
    }
}

struct FetchSettle {
    private var previous: SIMD3<Float>?
    private var quiet = 0
    mutating func observe(_ center: SIMD3<Float>, ground: Float) -> Bool {
        defer { previous = center }
        let nearFloor = abs(center.y - ground - FetchPolicy.radius) < 0.09
        guard let previous, nearFloor else { quiet = 0; return false }
        let delta = center - previous
        let squared = delta.x * delta.x + delta.y * delta.y + delta.z * delta.z
        quiet = squared < 0.000025 ? quiet + 1 : 0
        return quiet >= 8
    }
}
