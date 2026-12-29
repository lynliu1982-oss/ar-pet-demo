import Foundation
import RealityKit
import simd

// Source clips share a single skinned golden retriever; the bundle contains only
// quantized local joint transforms, not a replicated mesh or texture per clip.
@MainActor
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
    private static var catalog: Catalog?
    private static func resource(_ name: String) throws -> Data {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json") else { throw MotionError.missing(name) }
        return try Data(contentsOf: url)
    }
    private static func catalogValue() throws -> Catalog {
        if let catalog { return catalog }
        let value = try JSONDecoder().decode(Catalog.self, from: resource("motion-catalog"))
        guard value.joints.count == 46, value.scales.count == 46, value.scales.allSatisfy({ $0.count == 3 }) else { throw MotionError.incompatible }
        catalog = value
        return value
    }
    static func findRig(_ root: Entity) -> ModelEntity? {
        if let model = root as? ModelEntity, model.jointNames.count == 46 { return model }
        for child in root.children {
            if let found = findRig(child) { return found }
        }
        return nil
    }
    static func animation(_ action: PetLibraryAction, on model: ModelEntity) throws -> (AnimationResource, Double) {
        let catalog = try catalogValue()
        let clip = try JSONDecoder().decode(Clip.self, from: resource("motion-" + action.rawValue))
        let names = model.jointNames
        guard clip.id == action.rawValue, catalog.clips.contains(where: { $0.id == clip.id }),
              clip.fps > 0, clip.frameCount > 1, clip.data.count == clip.frameCount * 46 * 14,
              names.count == catalog.joints.count else { throw MotionError.incompatible }
        // Some importers prefix a skeleton path. Match unique named leaves, never an unverified joint index.
        func leaf(_ name: String) -> String { name.split(separator: "/").last.map(String.init) ?? name }
        let sourceNames = catalog.joints.map(leaf)
        var order: [Int] = []
        for name in names {
            let matches = sourceNames.indices.filter { sourceNames[$0] == leaf(name) }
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
        let definition = SampledAnimation<JointTransforms>(jointNames: names, frames: frames, name: clip.id,
                          frameInterval: 1 / clip.fps, bindTarget: .jointTransforms)
        return (try AnimationResource.generate(with: definition), clip.duration)
    }
}
