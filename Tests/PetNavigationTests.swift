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
        // Drive repeated frame steps with the same gate as PetScene. Inject an
        // obstacle after leaving the origin, then replay cancellation in motion.
        var control = NavTicket()
        let run = control.begin()
        var cursor = start
        var waypoints = Array(direct.dropFirst())
        var velocity = NavStride()
        var currentMap = open
        var detoured = false
        for tick in 0..<900 {
            if tick == 60 {
                precondition(cursor.x > 0.6 && cursor.x < 1.0)
                var handoff = control
                let inFlight = handoff.advance(run,on: open,age: 0.05,tracking: true,
                                               from: cursor,toward: end,length: 0.015)
                guard case .move = inFlight else { preconditionFailure("Expected motion before takeover") }
                handoff.cancel()
                precondition(handoff.advance(run,on: open,age: 0.05,tracking: true,
                                             from: cursor,toward: end,length: 0.015) == .stop)
                currentMap = changed
                precondition(!currentMap.valid(from: cursor,via: waypoints))
                guard let replacement = currentMap.route(from: cursor,to: .point(end)) else {
                    preconditionFailure("Could not route around a new table")
                }
                precondition(replacement.first == cursor && replacement.last == end)
                waypoints = Array(replacement.dropFirst())
                velocity = NavStride()
                detoured = true
            }
            guard let target = waypoints.first else { break }
            let left = navDistance(cursor,target)
            if left < 0.0005 { waypoints.removeFirst(); continue }
            let distance = velocity.step(remaining: left,yawError: 0,delta: 1/60,cruise: 0.94)
            let proposal = control.advance(run,on: currentMap,age: 0.08,tracking: true,
                                           from: cursor,toward: target,length: distance)
            guard case .move(let nextPoint) = proposal else { preconditionFailure("Stopped on a valid route") }
            precondition(navDistance(cursor,nextPoint) <= 0.016)
            cursor = nextPoint
        }
        precondition(detoured && waypoints.isEmpty && navDistance(end,cursor) < 0.001)
        func attempt(_ age: TimeInterval, _ tracking: Bool) -> NavAdvance {
            control.advance(run,on: open,age: age,tracking: tracking,from: cursor,toward: start,length: 0.015)
        }
        precondition(attempt(0.4,true) == .wait && attempt(0.7,true) == .stop)
        precondition(attempt(0.1,false) == .stop)
        guard case .move = attempt(0.1,true) else { preconditionFailure() }
        control.cancel() // joystick input while a previous scan is still outstanding
        precondition(attempt(0.1,true) == .stop)
        _ = control.begin()
        precondition(attempt(0.1,true) == .stop)
        let obstructed = NavGrid(corner)
        precondition(!obstructed.valid(from: P(0.7,0),via: [end]))
        precondition(obstructed.route(from: P(0.7,0),to: .point(end)) == nil)
        // Hybrid manual commands may traverse unknown cells, never known solids.
        let unknown = NavGrid(NavSurvey())
        let remote = P(-8,0)
        let target = P(0,0)
        precondition(unknown.route(from: remote,to: .point(target)) == nil)
        precondition(unknown.unknownWaypoint(from: remote,to: .point(target)) == target)
        let greetPoint = unknown.unknownWaypoint(from: remote,to: .owner(target))!
        precondition(abs(navDistance(greetPoint,target) - NavPolicy.nearOwner) < 0.001)
        var hybrid = NavTicket()
        let hybridID = hybrid.begin()
        precondition(hybrid.advance(hybridID,on: unknown,age: 0.1,tracking: true,
                                   from: remote,toward: target,length: 0.02) == .stop)
        guard case .move(let firstStep) = hybrid.advance(hybridID,on: unknown,age: 0.1,tracking: true,
                                   from: remote,toward: target,length: 0.02,allowUnknown: true) else {
            preconditionFailure("Manual fallback refused unknown space")
        }
        precondition(navDistance(firstStep,remote) <= 0.021)
        var observedWall = NavSurvey()
        observedWall.blocked = [NavCell(3,0)]
        let wall = NavGrid(observedWall,radius: 0)
        precondition(!wall.clearOfKnownObstacles(P(0.19,0),P(0.23,0)))
        precondition(hybrid.advance(hybridID,on: wall,age: 0.1,tracking: true,
                                   from: P(0.19,0),toward: P(1,0),length: 0.04,allowUnknown: true) == .stop)
        precondition(!NavGrid(observedWall).clearOfKnownObstacles(P(0,0.2),P(0.01,0.2)))
        precondition(hybrid.advance(hybridID,on: unknown,age: 0.4,tracking: true,
                                   from: remote,toward: target,length: 0.02,allowUnknown: true) == .wait)
        precondition(hybrid.advance(hybridID,on: unknown,age: 0.1,tracking: false,
                                   from: remote,toward: target,length: 0.02,allowUnknown: true) == .stop)
        // As soon as new mapped walkable cells cover the dog, ordinary A* wins.
        precondition(open.route(from: remote,to: .point(end)) == nil)
        precondition(open.unknownWaypoint(from: remote,to: .point(end)) != nil)
        precondition(changed.route(from: start,to: .point(end)) != nil)
        hybrid.cancel()
        precondition(hybrid.advance(hybridID,on: unknown,age: 0.1,tracking: true,
                                   from: remote,toward: target,length: 0.02,allowUnknown: true) == .stop)
        print("PASS: unknown-space manual fallback, obstacle clearance, strict fetch gate, fresh tracking and smart route recovery")
        print("PASS: mid-walk detour, full closure, stale data, tracking loss, joystick and late completion")
        print("PASS: mesh rasterization, depth persistence and gait bounds")
        print("PASS: straight, four legs, dynamic invalidation, L-wall, blocked, unknown, corner, clearance, recall, downgrade and interruption")
    }
}
