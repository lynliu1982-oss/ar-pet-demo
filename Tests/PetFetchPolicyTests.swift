import Foundation
@main struct FetchTests {
    static func main() {
        precondition(FetchPolicy.launch(horizontal: 500, upward: 500).side == 0.75)
        precondition(FetchPolicy.launch(horizontal: 0, upward: 180).speed > FetchPolicy.launch(horizontal: 0, upward: 0).speed)
        var settle = FetchSettle()
        for _ in 0..<12 { precondition(!settle.observe(SIMD3<Float>(0, 0.60, 0), ground: 0)) }
        var settled = false
        for _ in 0..<10 { settled = settle.observe(SIMD3<Float>(0,FetchPolicy.radius,0), ground: 0) }
        precondition(settled)
        precondition(!settle.observe(SIMD3<Float>(0.3,FetchPolicy.radius,0), ground: 0))
        var survey = NavSurvey()
        for x in -25...25 { for z in -25...25 { survey.floor.insert(NavCell(x,z)) } }
        let grid = NavGrid(survey), ball = NavPoint(0.8,0)
        guard let stance = FetchPolicy.pickup(grid: grid, from: .zero, ball: ball) else { preconditionFailure("open pickup") }
        precondition(navDistance(stance, ball) >= 0.30 && navDistance(stance, ball) <= 0.52)
        precondition(FetchPolicy.pickup(grid: NavGrid(NavSurvey()), from: .zero, ball: ball) == nil)
        let nearby = NavPoint(0.4,0)
        precondition(FetchPolicy.pickup(grid: grid, from: nearby, ball: ball) == nearby)
        var wall = survey
        for z in -25...25 { wall.blocked.insert(NavCell(0,z)) }
        let split = NavGrid(wall)
        precondition(FetchPolicy.pickup(grid: split, from: NavPoint(-1,0), ball: ball) == nil)
        for z in -25...0 { wall.blocked.remove(NavCell(0,z)) }
        let detour = NavGrid(wall)
        let origin = NavPoint(-0.95,0.35)
        guard let p = FetchPolicy.pickup(grid: detour, from: origin, ball: ball) else { preconditionFailure("detour") }
        precondition(detour.clear(p,ball) && detour.route(from: origin,to: .point(p)) != nil)
        print("Fetch policy assertions passed")
    }
}
