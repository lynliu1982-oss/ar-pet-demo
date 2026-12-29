import Foundation

@main
enum PetNavigationTests {
    static func main() {
        typealias P = NavPoint
        func room() -> NavSurvey {
            var m = NavSurvey()
            for x in -16...70 {
                for z in -24...24 { m.floor.insert(NavCell(x,z)) }
            }
            return m
        }
        let start = P.zero, end = P(4.12,0)
        func verify(_ route: [P], _ map: NavGrid) {
            precondition(route.first == start && route.last == end)
            for (a,b) in zip(route, route.dropFirst()) {
                precondition(map.clear(a,b))
            }
        }
        let open = NavGrid(room())
        let direct = open.route(from: start, to: .point(end))!
        verify(direct,open)
        precondition(direct.count == 2)
        var table = room()
        for x in [20,34] {
            for z in [-2,2] { table.blocked.insert(NavCell(x,z)) }
        }
        let changed = NavGrid(table)
        precondition(!changed.valid(from: start, via: Array(direct.dropFirst())))
        let detour = changed.route(from: start, to: .point(end))!
        verify(detour,changed)
        precondition(detour.count > 2)
        precondition(changed.valid(from: start, via: Array(detour.dropFirst())))
        var corner = room()
        for z in -24...5 { corner.blocked.insert(NavCell(21,z)) }
        for x in 21...36 { corner.blocked.insert(NavCell(x,5)) }
        let bend = NavGrid(corner)
        let around = bend.route(from: start,to: .point(end))!
        verify(around,bend)
        precondition(around.contains { $0.y > 0.50 })
        for z in 6...24 { corner.blocked.insert(NavCell(21,z)) }
        precondition(NavGrid(corner).route(from: start,to: .point(end)) == nil)
        var gap = room()
        for z in -24...24 { gap.floor.remove(NavCell(30,z)) }
        precondition(NavGrid(gap).route(from: start,to: .point(end)) == nil)
        precondition(open.route(from: start,to: .point(P(7,0))) == nil)
        precondition(open.route(from: start,to: .point(P(0,0))) != nil)
        var diagonal = NavSurvey()
        diagonal.floor = [NavCell(0,0),NavCell(1,1)]
        let pinch = NavGrid(diagonal, radius: 0)
        precondition(!pinch.clear(start,P(0.08,0.08)))
        precondition(pinch.route(from: start,to: .point(P(0.08,0.08))) == nil)
        var narrow = room()
        for z in -24...24 where abs(z) >= 3 { narrow.blocked.insert(NavCell(23,z)) }
        precondition(NavGrid(narrow).route(from: start,to: .point(end)) == nil)
        var ceiling = room()
        ceiling.obstacle(at: P(1,0), bottom: 1.25, top: 1.4)
        precondition(NavGrid(ceiling).clear(start,end))
        ceiling.obstacle(at: P(1,0), bottom: 0.35, top: 0.53)
        precondition(!NavGrid(ceiling).clear(start,end))
        let come = changed.route(from: start,to: .owner(end))!
        let d = navDistance(come.last!,end)
        precondition(d >= 0.65 && d <= 0.95)
        precondition(changed.valid(from: start,via: Array(come.dropFirst())))
        precondition(NavGrid(corner).route(from: start,to: .owner(P(1.88,0))) == nil)
        precondition(!NavPolicy.available(mesh: false,depth: true))
        precondition(!NavPolicy.available(mesh: true,depth: false))
        var token = NavTicket()
        let pending = token.begin()
        precondition(token.accepts(pending))
        token.cancel()
        precondition(!token.accepts(pending))
        let next = token.begin()
        precondition(token.accepts(next) && !token.accepts(pending))
        var scan = NavSurvey()
        typealias V = SIMD3<Float>
        let a = V(-1,0,-1), b = V(1,0,-1), c = V(0,0,1)
        scan.surface(a,b,c,permitsFloor: false)
        precondition(scan.floor.isEmpty)
        scan.surface(a,b,c,permitsFloor: true)
        precondition(scan.floor.contains(NavCell(0,0)) && !scan.floor.contains(NavCell(12,10)))
        scan.surface(V(0,0,-1),V(0,0,1),V(0,2,0),permitsFloor: false)
        precondition(scan.blocked.contains(NavCell(0,0)))
        var depth = NavDepthHistory()
        let box: Set<NavCell> = [NavCell(17,0)]
        depth.observe(blocked: box, floor: box)
        depth.observe(blocked: [], floor: [])
        depth.observe(blocked: [], floor: box)
        precondition(depth.blocked == box)
        depth.observe(blocked: [], floor: box)
        precondition(depth.blocked.isEmpty)
        var gait = NavStride()
        precondition(gait.step(remaining: 2, yawError: 1, delta: 0.1, cruise: 0.94) == 0)
        var distance: Float = 1.409
        for _ in 0..<180 {
            let step = gait.step(remaining: distance,yawError: 0,delta: 1/60,cruise: 0.94)
            precondition(step >= 0 && step <= 0.94/60 && step <= distance)
            distance -= step
        }
        precondition(distance == 0)
        print("PASS: mesh rasterization, depth persistence and gait bounds")
        print("PASS: straight, four legs, dynamic invalidation, L-wall, blocked, unknown, corner, clearance, recall, downgrade and interruption")
    }
}
