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
        print("Fetch policy assertions passed")
    }
}
