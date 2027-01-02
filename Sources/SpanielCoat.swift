import Combine
import Foundation
import RealityKit
import UIKit

// Bind the coat explicitly after RealityKit loads the skinned mesh. The USD
// importer is not relied upon to translate the embedded material network.
@MainActor
enum SpanielCoat {
    private static var cached: PhysicallyBasedMaterial?

    private static func material() async throws -> PhysicallyBasedMaterial {
        if let cached { return cached }
        func image(_ name: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: name, withExtension: "jpg") else {
                throw NSError(domain: "SpanielCoat", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "缺少史宾格贴图：\(name)"])
            }
            return url
        }
        func texture(_ name: String, semantic: TextureResource.Semantic) async throws -> TextureResource {
            let url = try image(name)
            for try await value in TextureResource.loadAsync(contentsOf: url, withName: name,
                                  options: .init(semantic: semantic)).values {
                return value
            }
            throw CancellationError()
        }
        let color = try await texture("spaniel-coat", semantic: .color)
        let normal = try await texture("spaniel-normal", semantic: .normal)
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(color))
        material.normal = .init(texture: .init(normal))
        material.roughness = .init(floatLiteral: 0.72)
        material.metallic = .init(floatLiteral: 0)
        cached = material
        return material
    }

    static func apply(to root: Entity) async throws {
        let coat = try await material()
        var count = 0
        func visit(_ entity: Entity) {
            if var model = entity.components[ModelComponent.self] {
                if model.materials.isEmpty {
                    model.materials = [coat]
                } else {
                    for i in model.materials.indices { model.materials[i] = coat }
                }
                entity.components.set(model)
                count += 1
            }
            for child in entity.children { visit(child) }
        }
        visit(root)
        guard count > 0 else {
            throw NSError(domain: "SpanielCoat", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "史宾格没有可绑定贴图的网格"])
        }
    }
}
