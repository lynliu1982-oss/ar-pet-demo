import SwiftUI

struct NavDebug {
    let review: NavReview
    let dog: NavPoint
    let goal: NavGoal
    let path: [NavPoint]
    let reason: String
}

struct NavDebugView: View {
    let state: NavDebug?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let state {
                Canvas(rendersAsynchronously: true) { context, size in
                    let all = state.path + [state.goal.position, state.dog]
                    let minX = all.map(\.x).min() ?? 0
                    let maxX = all.map(\.x).max() ?? 0
                    let minZ = all.map(\.y).min() ?? 0
                    let maxZ = all.map(\.y).max() ?? 0
                    let center = NavPoint((minX + maxX)/2,(minZ + maxZ)/2)
                    let scale = min(size.width,size.height) / CGFloat(max(3,maxX - minX + 1,maxZ - minZ + 1))
                    let pitch = CGFloat(NavPolicy.pitch)*scale
                    func point(_ p: NavPoint) -> CGPoint {
                        CGPoint(x: size.width/2 + CGFloat(p.x - center.x)*scale,
                                y: size.height/2 + CGFloat(p.y - center.y)*scale)
                    }
                    func cells(_ data: Set<NavCell>) -> Path {
                        var layer = Path()
                        for c in data {
                            let p = point(c.center)
                            if p.x < -pitch || p.x > size.width + pitch || p.y < -pitch || p.y > size.height + pitch { continue }
                            layer.addRect(CGRect(x: p.x-pitch/2,y: p.y-pitch/2,width: pitch,height: pitch))
                        }
                        return layer
                    }
                    context.fill(cells(state.review.measured), with: .color(.orange.opacity(0.50)))
                    context.fill(cells(state.review.grid.free), with: .color(Color(red: 0.1, green: 0.38, blue: 0.36)))
                    context.fill(cells(state.review.grid.solid), with: .color(.red))
                    var line = Path()
                    line.move(to: point(state.dog))
                    for p in state.path { line.addLine(to: point(p)) }
                    context.stroke(line, with: .color(.cyan), lineWidth: 2)
                    func dot(_ p: NavPoint, _ radius: CGFloat) -> Path {
                        let q = point(p)
                        return Path(ellipseIn: CGRect(x: q.x-radius,y: q.y-radius,width: radius*2,height: radius*2))
                    }
                    if state.goal.isOwner, let end = state.path.last {
                        context.fill(dot(end,3), with: .color(.cyan))
                    }
                    context.stroke(dot(state.goal.position,5), with: .color(.yellow), lineWidth: 2)
                    context.fill(dot(state.dog,3.5), with: .color(.white))
                }
                .frame(width: 154, height: 154)
                .clipped()
                Text("白 狗狗   黄 目标   蓝 路径")
                Text("红 障碍   橙 缓冲   绿 可走")
                Text(state.reason).foregroundStyle(.cyan)
            } else {
                Text("寻路调试 · 点击地面或说过来")
            }
        }
        .font(.caption2)
        .foregroundStyle(.white)
        .padding(8)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
        .padding(.leading, 10)
        .allowsHitTesting(false)
    }
}
