import Foundation
import RealityKit
import UIKit

enum PetLookPreset: String, CaseIterable, Identifiable {
    case original, matte, softNormals, optimized
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: return "原始"
        case .matte: return "毛发哑光"
        case .softNormals: return "柔化毛发"
        case .optimized: return "优化"
        }
    }
    var usesRoughness: Bool { self == .matte || self == .optimized }
    var usesSoftNormal: Bool { self == .softNormals || self == .optimized }
}

// The original USDZ material is saved separately for each ModelComponent.
// Only the fur roughness/normal textures are replaced: mesh, skinning,
// animation, PBR base-color and metallic values stay unchanged.
@MainActor
final class PetLookController {
    private final class Original {
        weak var entity: Entity?
        let materials: [any Material]
        init(entity: Entity, materials: [any Material]) {
            self.entity = entity
            self.materials = materials
        }
    }
    private var originals: [ObjectIdentifier: Original] = [:]
    private var roughnessMap: TextureResource?
    private var softNormalMap: TextureResource?
    var ready: Bool { roughnessMap != nil && softNormalMap != nil }

    func prepare() async throws {
        if ready { return }
        let roughnessOptions = TextureResource.CreateOptions(semantic: .scalar)
        let normalOptions = TextureResource.CreateOptions(semantic: .normal)
        if #available(iOS 18.0, *) {
            let rough = try await TextureResource(named: "arpet-fur-roughness.png", in: .main, options: roughnessOptions)
            let normal = try await TextureResource(named: "arpet-fur-normal-soft.png", in: .main, options: normalOptions)
            roughnessMap = rough
            softNormalMap = normal
        } else {
            // Compatibility path loads the two small shared resources only once.
            roughnessMap = try TextureResource.load(named: "arpet-fur-roughness.png", in: .main, options: roughnessOptions)
            softNormalMap = try TextureResource.load(named: "arpet-fur-normal-soft.png", in: .main, options: normalOptions)
        }
    }

    func discardUnusedMaterials() {
        originals = originals.filter { $0.value.entity != nil }
    }

    @discardableResult
    func apply(to root: Entity, preset: PetLookPreset) -> Int {
        originals = originals.filter { $0.value.entity != nil }
        var changedCount = 0
        func walk(_ entity: Entity) {
            if var component = entity.components[ModelComponent.self] {
                let key = ObjectIdentifier(entity)
                // Avoid retaining discarded LRU-cache entities. Identity check protects address reuse.
                if originals[key]?.entity !== entity {
                    originals[key] = Original(entity: entity, materials: component.materials)
                }
                if let stored = originals[key]?.materials {
                    if preset == .original || !ready {
                        component.materials = stored
                    } else {
                        component.materials = stored.map { material -> any Material in
                            guard var pbr = material as? PhysicallyBasedMaterial else { return material }
                            if preset.usesRoughness, let roughnessMap {
                                pbr.roughness = .init(scale: 1.0, texture: .init(roughnessMap))
                            }
                            if preset.usesSoftNormal, let softNormalMap {
                                pbr.normal = .init(texture: .init(softNormalMap))
                            }
                            changedCount += 1
                            return pbr
                        }
                    }
                    entity.components.set(component)
                }
            }
            for child in entity.children { walk(child) }
        }
        walk(root)
        return changedCount
    }
}
