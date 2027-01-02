import ARKit
import Metal
import CoreVideo
import simd

// ARKit's immutable anchor snapshots and read-locked depth buffers are consumed
// by one worker. Never enqueue an ARFrame, the captured image or a RealityKit entity.
struct NavSnapshot: @unchecked Sendable {
    let anchors: [ARAnchor]
    let depth: ARDepthData?
    let transform: simd_float4x4
    let intrinsics: simd_float3x3
    let imageSize: CGSize
    let timestamp: TimeInterval
    let ground: Float

    init?(_ frame: ARFrame, ground: Float, allowUnknown: Bool = false) {
        guard case .normal = frame.camera.trackingState else { return nil }
        guard allowUnknown || frame.sceneDepth != nil else { return nil }
        self.depth = frame.sceneDepth
        self.anchors = frame.anchors
        transform = frame.camera.transform
        intrinsics = frame.camera.intrinsics
        imageSize = frame.camera.imageResolution
        timestamp = frame.timestamp
        self.ground = ground
    }
}

struct NavReview {
    let grid: NavGrid
    let measured: Set<NavCell>
    let time: TimeInterval
    let valid: Bool
}

actor NavMapper {
    private final class Tile {
        weak var source: ARMeshAnchor?
        let data: NavSurvey

        init(_ anchor: ARMeshAnchor, _ survey: NavSurvey) {
            source = anchor
            data = survey
        }
    }

    private var tiles = [UUID:Tile]()
    private var level: Float?
    private var recent = NavDepthHistory()
    private var lastTime = -Double.infinity

    func releaseMap() {
        tiles.removeAll()
        recent = NavDepthHistory()
        level = nil
        lastTime = -Double.infinity
    }

    func plan(_ grid: NavGrid, from start: NavPoint, to goal: NavGoal) -> [NavPoint]? {
        grid.route(from: start, to: goal)
    }

    func review(_ snapshot: NavSnapshot, from start: NavPoint, via path: [NavPoint],
                to goal: NavGoal, debug: Bool, allowUnknown: Bool = false) -> NavReview? {
        guard !Task.isCancelled else { return nil }
        if level != snapshot.ground || snapshot.timestamp - lastTime > 1 {
            tiles.removeAll()
            recent = NavDepthHistory()
            level = snapshot.ground
        }
        var active = [UUID:Tile]()
        var survey = NavSurvey()
        for anchor in snapshot.anchors {
            if Task.isCancelled { return nil }
            if let mesh = anchor as? ARMeshAnchor {
                let tile: Tile
                if let old = tiles[mesh.identifier], old.source === mesh {
                    tile = old
                } else {
                    guard let data = rasterize(mesh, snapshot.ground) else { return nil }
                    tile = Tile(mesh,data)
                }
                active[mesh.identifier] = tile
                survey.floor.formUnion(tile.data.floor)
                survey.blocked.formUnion(tile.data.blocked)
            } else if let plane = anchor as? ARPlaneAnchor {
                guard addObstruction(plane, snapshot.ground, to: &survey) else { return nil }
            }
        }
        tiles = active
        guard !Task.isCancelled else { return nil }
        let samples = project(snapshot)
        guard allowUnknown || (!active.isEmpty && samples != nil) else { return nil }
        if snapshot.timestamp > lastTime {
            // A missing depth image does not clear a previously detected obstacle.
            if let samples { recent.observe(blocked: samples.blocked, floor: samples.floor) }
            lastTime = snapshot.timestamp
        }
        survey.blocked.formUnion(recent.blocked)
        let grid = NavGrid(survey)
        let valid = grid.valid(from: start, via: path) &&
            (!goal.isOwner || grid.canGreet(path.last ?? start,goal.position))
        return NavReview(grid: grid, measured: debug ? survey.floor : [],
                         time: snapshot.timestamp, valid: valid)
    }

    func companionDestination(_ snapshot: NavSnapshot, from dog: NavPoint, owner: NavPoint) -> NavPoint? {
        guard let survey = review(snapshot, from: dog, via: [], to: .point(dog), debug: false),
              !Task.isCancelled else { return nil }
        return CompanionPolicy.destination(grid: survey.grid, from: dog, owner: owner)
    }

    func fetchDestination(_ snapshot: NavSnapshot, from dog: NavPoint, ball: NavPoint) -> NavPoint? {
        guard let survey = review(snapshot, from: dog, via: [], to: .point(ball), debug: false),
              !Task.isCancelled else { return nil }
        return FetchPolicy.pickup(grid: survey.grid, from: dog, ball: ball)
    }

    private func rasterize(_ anchor: ARMeshAnchor, _ ground: Float) -> NavSurvey? {
        let mesh = anchor.geometry
        let vertices = mesh.vertices
        let faces = mesh.faces
        guard vertices.format == .float3, faces.indexCountPerPrimitive == 3,
              faces.bytesPerIndex == 2 || faces.bytesPerIndex == 4 else { return nil }
        guard vertices.stride >= 12, vertices.offset >= 0,
              vertices.count == 0 || vertices.offset + (vertices.count - 1) * vertices.stride + 12 <= vertices.buffer.length,
              faces.count <= faces.buffer.length / (3 * faces.bytesPerIndex) else { return nil }
        let base = vertices.buffer.contents().advanced(by: vertices.offset)
        let indices = faces.buffer.contents()
        let transform = anchor.transform
        var points = [SIMD3<Float>]()
        points.reserveCapacity(vertices.count)
        for i in 0..<vertices.count {
            // Packed float3 can have a 12-byte stride. Never read it as a padded SIMD3.
            let p = base.advanced(by: i * vertices.stride).assumingMemoryBound(to: Float.self)
            let world = transform * SIMD4<Float>(p[0],p[1],p[2],1)
            guard abs(world.x) < 10000, abs(world.y) < 10000, abs(world.z) < 10000 else { return nil }
            points.append(SIMD3<Float>(world.x,world.y - ground,world.z))
        }
        func vertex(_ index: Int) -> Int {
            if faces.bytesPerIndex == 4 { return Int(indices.load(fromByteOffset: 4*index, as: UInt32.self)) }
            return Int(indices.load(fromByteOffset: 2*index, as: UInt16.self))
        }
        var survey = NavSurvey()
        let tags = mesh.classification
        if let tags, tags.count > 0 {
            guard tags.stride >= 1, tags.offset >= 0,
                  tags.offset + (tags.count - 1) * tags.stride < tags.buffer.length else { return nil }
        }
        let labels = tags?.buffer.contents()
        for face in 0..<faces.count {
            if face % 256 == 0 && Task.isCancelled { return nil }
            let i = vertex(face*3), j = vertex(face*3+1), k = vertex(face*3+2)
            guard i < points.count, j < points.count, k < points.count else { return nil }
            var permitsFloor = true
            if let tags, let labels, face < tags.count {
                let code = Int(labels.load(fromByteOffset: tags.offset + face*tags.stride, as: UInt8.self))
                permitsFloor = code == ARMeshClassification.none.rawValue || code == ARMeshClassification.floor.rawValue
            }
            survey.surface(points[i], points[j], points[k], permitsFloor: permitsFloor)
        }
        return survey
    }

    private func addObstruction(_ plane: ARPlaneAnchor, _ ground: Float, to survey: inout NavSurvey) -> Bool {
        // A plane's extent may span open doors or holes. Use the fitted polygon,
        // only as negative evidence, never to fill an unobserved patch of ground.
        let geometry = plane.geometry
        let transform = plane.transform
        if plane.alignment == .horizontal {
            let h = transform.columns.3.y - ground
            if h <= NavPolicy.floorTolerance || h > NavPolicy.height { return true }
        }
        let vertices = geometry.vertices
        let indices = geometry.triangleIndices
        func point(_ i: Int) -> SIMD3<Float>? {
            let index = Int(indices[i])
            guard index >= 0 && index < vertices.count else { return nil }
            let p = vertices[index]
            let v = transform * SIMD4<Float>(p,1)
            guard abs(v.x) < 10000, abs(v.y) < 10000, abs(v.z) < 10000 else { return nil }
            return SIMD3<Float>(v.x,v.y - ground,v.z)
        }
        for i in 0..<geometry.triangleCount {
            guard let a = point(i*3), let b = point(i*3+1), let c = point(i*3+2) else { return false }
            survey.surface(a,b,c, permitsFloor: false)
        }
        return true
    }

    private func project(_ snapshot: NavSnapshot) -> NavSurvey? {
        guard let depthData = snapshot.depth else { return nil }
        let map = depthData.depthMap
        guard let confidence = depthData.confidenceMap,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(map,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(map,.readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence,.readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        guard w == CVPixelBufferGetWidth(confidence), h == CVPixelBufferGetHeight(confidence),
              let depth = CVPixelBufferGetBaseAddress(map),
              let quality = CVPixelBufferGetBaseAddress(confidence) else { return nil }
        let ds = CVPixelBufferGetBytesPerRow(map), qs = CVPixelBufferGetBytesPerRow(confidence)
        guard w > 0, h > 0, ds >= 4*w, qs >= w else { return nil }
        let sx = Float(snapshot.imageSize.width) / Float(w)
        let sy = Float(snapshot.imageSize.height) / Float(h)
        let k = snapshot.intrinsics
        guard k.columns.0.x > 0, k.columns.1.y > 0 else { return nil }
        var samples = NavSurvey()
        var usable = 0
        // Both buffers use sensor orientation, independent of UI orientation.
        for y in stride(from: 0, to: h, by: 2) {
            let row = depth.advanced(by: ds*y).assumingMemoryBound(to: Float.self)
            let grades = quality.advanced(by: qs*y).assumingMemoryBound(to: UInt8.self)
            let cy = (k.columns.2.y - (Float(y)+0.5)*sy) / k.columns.1.y
            for x in stride(from: 0, to: w, by: 2) {
                let d = row[x]
                guard Int(grades[x]) >= ARConfidenceLevel.high.rawValue, d > 0.15, d <= 5 else { continue }
                usable += 1
                let cx = ((Float(x)+0.5)*sx - k.columns.2.x) / k.columns.0.x
                let p = snapshot.transform * SIMD4<Float>(cx*d,cy*d,-d,1)
                guard abs(p.x) < 10000, abs(p.y) < 10000, abs(p.z) < 10000 else { return nil }
                let height = p.y - snapshot.ground
                let location = NavPoint(p.x,p.z)
                samples.obstacle(at: location,bottom: height,top: height)
                if abs(height) < 0.035 { samples.floor.insert(NavCell(location)) }
            }
        }
        return usable >= 12 ? samples : nil
    }
}
