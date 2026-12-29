import Foundation
import RealityKit
import simd

// Source clips share a single skinned golden retriever; the bundle contains only
// quantized local joint transforms, not a replicated mesh or texture per clip.
enum PetMotionBank {
    struct Catalog: Decodable {
        var joints: [String]
        var scales: [[Float]]
        var clips: [Entry]
        struct Entry: Decodable { var id: String; var duration: Double }
    }
    struct Clip: Decodable {
        var id: String
        var fps: Float
        var frameCount: Int
        var duration: Double
        var data: Data
    }
    enum MotionError: LocalizedError {
        case missing(String), incompatible
        var errorDescription: String? {
            switch self {
            case .missing(let id): return "缺少动作资源：\(id)"
            case .incompatible: return "动作骨骼与当前模型不匹配"
            }
        }
    }
    @MainActor
    static func findRig(_ root: Entity) -> ModelEntity? {
        if let model = root as? ModelEntity, model.jointNames.count == 46 { return model }
        for child in root.children {
            if let found = findRig(child) { return found }
        }
        return nil
    }
    private actor Decoder {
        private var catalog: Catalog?
        private func resource(_ name: String) throws -> Data {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw MotionError.missing(name) }
            return try Data(contentsOf: url)
        }
        private func catalogValue() throws -> Catalog {
            if let catalog { return catalog }
            let value = try JSONDecoder().decode(Catalog.self, from: resource("motion-catalog"))
            guard value.joints.count == 46, value.scales.count == 46, value.scales.allSatisfy({ $0.count == 3 }) else { throw MotionError.incompatible }
            catalog = value
            return value
        }
        func decode(_ id: String, names: [String]) throws -> ([JointTransforms],Float,Double) {
            let catalog = try catalogValue()
            let clip = try JSONDecoder().decode(Clip.self, from: resource("motion-" + id))
            guard clip.id == id, catalog.clips.contains(where: { $0.id == clip.id }),
                  clip.fps > 0, clip.frameCount > 1, clip.data.count == clip.frameCount * 46 * 14,
                  names.count == catalog.joints.count else { throw MotionError.incompatible }
            // Some importers prefix a skeleton path. Match unique named leaves, never an unverified joint index.
            func leaf(_ name: String) -> String { name.split(separator: "/").last.map(String.init) ?? name }
            let sourceNames = catalog.joints.map(leaf)
            let targetNames = names.map(leaf)
            var order: [Int] = []
            for name in targetNames {
                let matches = sourceNames.indices.filter { sourceNames[$0] == name }
                guard matches.count == 1, let i = matches.first else { throw MotionError.incompatible }
                order.append(i)
            }
            let bytes = [UInt8](clip.data)
            func value(_ offset: Int) -> Float {
                Float(Int16(bitPattern: UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)))
            }
            var frames: [JointTransforms] = []
            frames.reserveCapacity(clip.frameCount)
            for frame in 0..<clip.frameCount {
                try Task.checkCancellation()
                var transforms: [Transform] = []
                transforms.reserveCapacity(46)
                for j in order {
                    let a = (frame * 46 + j) * 14
                    let t = SIMD3<Float>(value(a), value(a+2), value(a+4)) / 10000
                    let q = SIMD4<Float>(value(a+6), value(a+8), value(a+10), value(a+12)) / 32767
                    guard simd_length(q) > 0.1 else { throw MotionError.incompatible }
                    let scale = catalog.scales[j]
                    transforms.append(Transform(scale: SIMD3<Float>(scale[0],scale[1],scale[2]),
                                                rotation: simd_quatf(vector: simd_normalize(q)), translation: t))
                }
                frames.append(JointTransforms(transforms))
            }
            return (frames,clip.fps,clip.duration)
        }
    }

    private static let decoder = Decoder()
    private struct Cached {
        let id: String
        let names: [String]
        let resource: AnimationResource
        let duration: Double
    }
    @MainActor private static var cache: [Cached] = []
    @MainActor static var cachedCount: Int { cache.count }
    @MainActor private(set) static var lastMS: Double?
    @MainActor static func clearCache() { cache.removeAll(); lastMS = nil }

    @MainActor
    static func animation(_ action: PetLibraryAction, on model: ModelEntity) async throws -> (AnimationResource, Double) {
        try Task.checkCancellation()
        let start = ProcessInfo.processInfo.systemUptime
        defer { if !Task.isCancelled { lastMS = (ProcessInfo.processInfo.systemUptime - start) * 1000 } }
        let names = model.jointNames
        if let match = cache.first(where: { $0.id == action.rawValue && $0.names == names }) {
            return (match.resource,match.duration)
        }
        let (frames,fps,duration) = try await decoder.decode(action.rawValue,names: names)
        try Task.checkCancellation()
        let definition = SampledAnimation<JointTransforms>(jointNames: names, frames: frames, name: action.rawValue,
                          frameInterval: 1 / fps, bindTarget: .jointTransforms)
        let resource = try AnimationResource.generate(with: definition)
        if cache.count >= 2 { cache.removeFirst() }
        cache.append(Cached(id: action.rawValue,names: names,resource: resource,duration: duration))
        return (resource,duration)
    }
}
