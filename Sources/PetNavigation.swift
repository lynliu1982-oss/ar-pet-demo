import Foundation

typealias NavPoint = SIMD2<Float> // horizontal world X, Z in metres

func navDistance(_ a: NavPoint, _ b: NavPoint) -> Float {
    let d = a - b
    return (d.x * d.x + d.y * d.y).squareRoot()
}

enum NavPolicy {
    static let pitch: Float = 0.08
    static let floorTolerance: Float = 0.055
    static let height: Float = 0.85
    static let radius: Float = 0.28 // half width plus lateral tracking margin
    static let nearOwner: Float = 0.65
    static let farOwner: Float = 0.95
    static func available(mesh: Bool, depth: Bool) -> Bool { mesh && depth }
}

// Only the current command may consume a planner response.
struct NavTicket {
    private var generation: UInt64 = 0
    private(set) var active = false
    mutating func begin() -> UInt64 {
        generation &+= 1
        active = true
        return generation
    }
    mutating func cancel() { active = false }
    func accepts(_ id: UInt64) -> Bool { active && generation == id }
}

enum NavGoal: Equatable {
    case point(NavPoint)
    case owner(NavPoint)
    var position: NavPoint {
        switch self { case .point(let p), .owner(let p): return p }
    }
    var isOwner: Bool { if case .owner = self { return true }; return false }
}

struct NavCell: Hashable {
    let x: Int
    let z: Int
    init(_ x: Int, _ z: Int) { self.x = x; self.z = z }
    init(_ p: NavPoint) {
        let d = p / NavPolicy.pitch
        self.init(Int(floor(d.x + 0.5)), Int(floor(d.y + 0.5)))
    }
    var center: NavPoint { NavPoint(Float(x), Float(z)) * NavPolicy.pitch }
    func offset(_ dx: Int, _ dz: Int) -> Self { Self(x + dx, z + dz) }
    static let steps = [(1,0),(0,1),(-1,0),(0,-1),(1,1),(-1,1),(-1,-1),(1,-1)]
}

struct NavSurvey {
    var floor = Set<NavCell>()
    var blocked = Set<NavCell>()

    mutating func obstacle(at p: NavPoint, bottom: Float, top: Float) {
        if top > NavPolicy.floorTolerance && bottom <= NavPolicy.height {
            blocked.insert(NavCell(p))
        }
    }

    // Vertices use world x/z and y relative to the dog's support plane.
    mutating func surface(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>,
                          permitsFloor: Bool) {
        let low = min(a.y,b.y,c.y), high = max(a.y,b.y,c.y)
        let tolerance = NavPolicy.floorTolerance
        guard high >= -tolerance, low <= NavPolicy.height else { return }
        let p = NavPoint(a.x,a.z), q = NavPoint(b.x,b.z), r = NavPoint(c.x,c.z)
        if high > tolerance {
            triangle(p,q,r,ground: false)
        } else if permitsFloor && low >= -tolerance {
            let u = b - a, v = c - a
            let x = u.y*v.z - u.z*v.y, y = u.z*v.x - u.x*v.z, z = u.x*v.y - u.y*v.x
            // Reject ramps steeper than about 12 degrees.
            guard x*x + z*z <= 0.045*y*y else { return }
            triangle(p,q,r,ground: true)
        }
    }

    // Rasterize the projected triangle. Only actual triangle interiors add floor.
    // Edges are sampled separately for near-vertical and sub-cell obstructions.
    mutating func triangle(_ a: NavPoint, _ b: NavPoint, _ c: NavPoint, ground: Bool) {
        if !ground {
            edge(a,b); edge(b,c); edge(c,a)
        }
        let u = b - a, v = c - a
        let det = u.x * v.y - u.y * v.x
        guard abs(det) > 0.000001 else { return }
        let A = NavCell(a), B = NavCell(b), C = NavCell(c)
        let xmin = min(A.x,B.x,C.x), xmax = max(A.x,B.x,C.x)
        let zmin = min(A.z,B.z,C.z), zmax = max(A.z,B.z,C.z)
        for z in zmin...zmax {
            for x in xmin...xmax {
                let cell = NavCell(x,z)
                let r = cell.center - a
                let s = (r.x * v.y - r.y * v.x) / det
                let t = (u.x * r.y - u.y * r.x) / det
                if s >= -0.0001 && t >= -0.0001 && s + t <= 1.0001 {
                    if ground { floor.insert(cell) } else { blocked.insert(cell) }
                }
            }
        }
    }

    mutating func edge(_ a: NavPoint, _ b: NavPoint) {
        let count = max(1, Int(ceil(navDistance(a,b) / (NavPolicy.pitch * 0.4))))
        for i in 0...count { blocked.insert(NavCell(a + (b-a) * (Float(i)/Float(count)))) }
    }
}

struct NavGrid {
    let free: Set<NavCell>
    let solid: Set<NavCell>
    private let observedFloor: Set<NavCell>
    private let obstacleRadius: Float
    init(_ survey: NavSurvey, radius: Float = NavPolicy.radius) {
        let measured = survey.floor.subtracting(survey.blocked)
        solid = survey.blocked
        observedFloor = survey.floor
        obstacleRadius = max(0,radius)
        guard radius > 0 else { free = measured; return }
        // Erode from boundary cells, including holes in the scan. Unknown is never free.
        let r = radius / NavPolicy.pitch
        let n = Int(ceil(r)) + 1
        var disk: [(Int,Int)] = []
        for x in -n...n {
            for z in -n...n {
                // The dog and obstacle can both be on their near cell edges.
                let dx = max(0,abs(x)-1), dz = max(0,abs(z)-1)
                if Float(dx*dx+dz*dz) <= r*r { disk.append((x,z)) }
            }
        }
        var result = measured
        var boundary = Set<NavCell>()
        for p in measured {
            for (dx,dz) in NavCell.steps {
                let other = p.offset(dx,dz)
                if !measured.contains(other) { boundary.insert(other) }
            }
        }
        for p in boundary {
            for (x,z) in disk { result.remove(p.offset(x,z)) }
        }
        free = result
    }

    // Grid traversal in parametric segment order. On a corner crossing test
    // BOTH adjacent cells, exactly as for diagonal A* expansion.
    private func traverse(_ a: NavPoint, _ b: NavPoint, permits: (NavCell) -> Bool) -> Bool {
        var c = NavCell(a)
        let end = NavCell(b)
        guard permits(c) && permits(end) else { return false }
        let delta = b - a, pitch = NavPolicy.pitch
        let sx = delta.x < 0 ? -1 : 1, sz = delta.y < 0 ? -1 : 1
        let tx = delta.x == 0 ? Float.infinity : pitch / abs(delta.x)
        let tz = delta.y == 0 ? Float.infinity : pitch / abs(delta.y)
        var x = (c.center.x + Float(sx)*pitch*0.5 - a.x) / delta.x
        var z = (c.center.y + Float(sz)*pitch*0.5 - a.y) / delta.y
        while c != end {
            if c.x == end.x { c = c.offset(0,sz); z += tz }
            else if c.z == end.z { c = c.offset(sx,0); x += tx }
            else if abs(x-z) < 0.00001 {
                guard permits(c.offset(sx,0)), permits(c.offset(0,sz)) else { return false }
                c = c.offset(sx,sz); x += tx; z += tz
            } else if x < z { c = c.offset(sx,0); x += tx }
            else { c = c.offset(0,sz); z += tz }
            if !permits(c) { return false }
        }
        return true
    }

    func clear(_ a: NavPoint, _ b: NavPoint) -> Bool {
        traverse(a,b) { free.contains($0) }
    }

    // Only explicit user movement may cross unknown space. Never treat a
    // measured obstacle as free, including the dog's clearance envelope.
    func clearOfKnownObstacles(_ a: NavPoint, _ b: NavPoint) -> Bool {
        guard !solid.isEmpty else { return true }
        let r = obstacleRadius / NavPolicy.pitch
        let n = Int(ceil(r)) + 1
        return traverse(a,b) { cell in
            if solid.contains(cell) { return false }
            guard r > 0 else { return true }
            for x in -n...n {
                for z in -n...n {
                    let dx = max(0,abs(x)-1), dz = max(0,abs(z)-1)
                    if Float(dx*dx+dz*dz) <= r*r && solid.contains(cell.offset(x,z)) { return false }
                }
            }
            return true
        }
    }

    // Prefer the existing strict route. If it is unavailable because some
    // space was never scanned, a manual command can approach the target.
    // This is a destination, not a validated straight-line path: each frame
    // still checks known obstacles, and new surveys retry normal A*.
    func unknownWaypoint(from start: NavPoint, to goal: NavGoal) -> NavPoint? {
        let target = goal.position
        let distance = navDistance(start,target)
        guard distance.isFinite, clearOfKnownObstacles(start,start) else { return nil }
        let stop = goal.isOwner ? NavPolicy.nearOwner : 0
        let end = distance <= stop || distance < 0.0005 ? start :
            start + (target-start) * ((distance-stop)/distance)
        if !free.contains(NavCell(start)) { return end }
        if !traverse(start,end,permits: { observedFloor.contains($0) || solid.contains($0) }) {
            return end
        }
        return nil // no optimistic shortcut through a wholly observed blocked route
    }

    func valid(from start: NavPoint, via path: [NavPoint]) -> Bool {
        var previous = start
        for p in path {
            guard clear(previous,p) else { return false }
            previous = p
        }
        return !path.isEmpty
    }

    func canGreet(_ p: NavPoint, _ owner: NavPoint) -> Bool {
        let d = navDistance(p,owner)
        return d >= NavPolicy.nearOwner && d <= NavPolicy.farOwner &&
            free.contains(NavCell(p)) && traverse(p,owner) { !solid.contains($0) }
    }

    func route(from start: NavPoint, to goal: NavGoal, pickup: ClosedRange<Float>? = nil) -> [NavPoint]? {
        let origin = NavCell(start), target = goal.position, end = NavCell(target)
        guard free.contains(origin) else { return nil }
        if !goal.isOwner {
            guard free.contains(end) else { return nil }
            if pickup == nil && clear(start,target) { return [start,target] }
            if let pickup, pickup.contains(navDistance(start,target)), clear(start,target) { return [start,start] }
        } else if canGreet(start,target) { return [start,start] }

        // One A* search considers every reachable stance on the pickup ring.
        func reached(_ cell: NavCell) -> Bool {
            if let pickup { return pickup.contains(navDistance(cell.center,target)) && clear(cell.center,target) }
            return goal.isOwner ? canGreet(cell.center,target) : cell == end
        }
        func estimate(_ cell: NavCell) -> Float {
            if let pickup { return max(0,navDistance(cell.center,target) - pickup.upperBound) }
            if goal.isOwner { return max(0,navDistance(cell.center,target) - NavPolicy.farOwner) }
            return navDistance(cell.center,end.center)
        }
        var frontier = NavHeap()
        var costs: [NavCell:Float] = [origin:0]
        var via: [NavCell:NavCell] = [:]
        frontier.push(origin,0,estimate(origin))
        while let node = frontier.pop() {
            if Task.isCancelled { return nil }
            let current = node.cell
            guard costs[current] == node.cost else { continue }
            if reached(current) {
                var raw = [(goal.isOwner || pickup != nil) ? current.center : target]
                var p = current
                while let previous = via[p] {
                    raw.append(p.center)
                    p = previous
                }
                raw.append(origin.center)
                raw.append(start)
                var path = [start]
                var k = raw.count - 1
                while k > 0 {
                    var j = 0
                    while j < k && !clear(raw[k],raw[j]) { j += 1 }
                    guard j < k else { return nil }
                    path.append(raw[j])
                    k = j
                }
                return path
            }
            for (dx,dz) in NavCell.steps {
                let next = current.offset(dx,dz)
                guard free.contains(next) else { continue }
                let diagonal = dx != 0 && dz != 0
                if diagonal && (!free.contains(current.offset(dx,0)) || !free.contains(current.offset(0,dz))) { continue }
                let cost = node.cost + NavPolicy.pitch * (diagonal ? 1.41421356 : 1)
                if cost < (costs[next] ?? .infinity) {
                    costs[next] = cost
                    via[next] = current
                    frontier.push(next,cost,cost + estimate(next))
                }
            }
        }
        return nil
    }
}

private struct NavHeap {
    struct Node { let cell: NavCell; let cost, score: Float }
    var items: [Node] = []
    mutating func push(_ cell: NavCell, _ cost: Float, _ score: Float) {
        var i = items.count
        items.append(Node(cell: cell, cost: cost, score: score))
        while i > 0 {
            let parent = (i-1)/2
            if items[parent].score <= items[i].score { break }
            items.swapAt(i,parent)
            i = parent
        }
    }
    mutating func pop() -> Node? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        if items.isEmpty { return first }
        items[0] = last
        var i = 0
        while 2*i+1 < items.count {
            var child = 2*i+1
            if child+1 < items.count && items[child+1].score < items[child].score { child += 1 }
            if items[i].score <= items[child].score { break }
            items.swapAt(i,child)
            i = child
        }
        return first
    }
}


// Looking away must not make a newly seen obstacle disappear. Two later
// observations of the floor may remove depth vetoes, never add walkable cells.
struct NavDepthHistory {
    private(set) var blocked = Set<NavCell>()
    private var clearing = Set<NavCell>()

    mutating func observe(blocked hits: Set<NavCell>, floor: Set<NavCell>) {
        let clear = blocked.intersection(floor).subtracting(hits)
        blocked.subtract(clear.intersection(clearing))
        blocked.formUnion(hits)
        clearing = clear
    }
}

// Integrate on the validated line segment only. Do not round a bend into
// an adjacent blocked cell while the dog is still rotating.
struct NavStride {
    private(set) var speed: Float = 0

    mutating func step(remaining: Float, yawError: Float, delta: Float, cruise: Float) -> Float {
        let dt = max(0,min(delta,0.05))
        guard yawError < 0.12, remaining > 0 else { speed = 0; return 0 }
        let desired = min(cruise,sqrt(2 * 3.5 * remaining))
        speed += min(3.2 * dt,max(-4.2 * dt,desired - speed))
        return min(remaining,speed * dt)
    }
}

// Final authority for translation. A stopped/replaced command, stale scan,
// tracking loss or unsafe step cannot update the entity, even after a late result.
enum NavAdvance: Equatable {
    case move(NavPoint)
    case wait
    case stop
}

extension NavTicket {
    func advance(_ id: UInt64, on grid: NavGrid, age: TimeInterval, tracking: Bool,
                 from current: NavPoint, toward end: NavPoint, length: Float, allowUnknown: Bool = false) -> NavAdvance {
        guard accepts(id), tracking, age >= 0, age < 0.65,
              length.isFinite, length >= 0, length <= 0.05 else { return .stop }
        if age > 0.28 || length == 0 { return .wait }
        let distance = navDistance(current,end)
        guard distance > 0 else { return .wait }
        let next = current + (end - current) * min(1,length / distance)
        let clear = allowUnknown ? grid.clearOfKnownObstacles(current,next) : grid.clear(current,next)
        return clear ? .move(next) : .stop
    }
}
