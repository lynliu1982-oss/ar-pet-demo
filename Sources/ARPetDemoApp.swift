import SwiftUI
import RealityKit
import ARKit
import UIKit
import simd

@main
struct ARPetDemoApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup {
            DemoView()
                .preferredColorScheme(.dark)
        }
    }
}

enum PetAction: String, CaseIterable, Identifiable {
    case walk, run, jump, turnHead, paw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .walk: return "走"
        case .run: return "跑"
        case .jump: return "跳"
        case .turnHead: return "转头"
        case .paw: return "握手"
        }
    }
    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .jump: return "arrow.up"
        case .turnHead: return "arrow.left.and.right"
        case .paw: return "pawprint.fill"
        }
    }
    var duration: Double {
        switch self {
        case .walk, .run: return 2.0
        case .jump: return 1.5
        case .turnHead: return 2.0
        case .paw: return 2.5
        }
    }
    var distance: Float {
        switch self {
        case .walk: return 0.32
        case .run: return 0.62
        default: return 0
        }
    }
}

@MainActor
final class PetScene: NSObject, ObservableObject {
    @Published var placed = false
    @Published var selected: PetAction?
    @Published var status = "缓慢移动手机扫描地面，再轻点地面放置狗狗"
    let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private var anchor: AnchorEntity?
    private let mover = Entity()
    private var currentModel: Entity?
    private var models: [String: Entity] = [:]
    private var playback: AnimationPlaybackController?
    private var finishTask: Task<Void, Never>?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        guard ARWorldTrackingConfiguration.isSupported else {
            status = "此设备不支持 AR 世界追踪，请使用真机"
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.environmentTexturing = .automatic
        view.session.run(config)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(place(_:))))
    }

    @objc private func place(_ tap: UITapGestureRecognizer) {
        guard !placed else { return }
        let point = tap.location(in: view)
        let hits = view.raycast(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal)
        let hit = hits.first ?? view.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first
        guard let hit else {
            status = "尚未找到地面，请继续缓慢移动手机"
            return
        }
        let newAnchor = AnchorEntity(world: hit.worldTransform)
        mover.transform = .identity
        if let camera = view.session.currentFrame?.camera.transform {
            let offset = SIMD3<Float>(camera.columns.3.x - hit.worldTransform.columns.3.x, 0,
                                      camera.columns.3.z - hit.worldTransform.columns.3.z)
            let angle = atan2(offset.x, offset.z)
            mover.orientation = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
        }
        newAnchor.addChild(mover)
        view.scene.addAnchor(newAnchor)
        anchor = newAnchor
        placed = true
        playIdle()
    }

    private func load(_ name: String) throws -> Entity {
        if let cached = models[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "usdz") else {
            throw NSError(domain: "ARPetDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到 \(name).usdz"])
        }
        let entity = try Entity.load(contentsOf: url)
        models[name] = entity
        return entity
    }

    private func animatedChild(_ root: Entity) -> Entity? {
        if !root.availableAnimations.isEmpty { return root }
        for child in root.children {
            if let found = animatedChild(child) { return found }
        }
        return nil
    }

    @discardableResult
    private func show(_ name: String, loop: Bool) -> Bool {
        do {
            let entity = try load(name)
            guard let animated = animatedChild(entity),
                  let animation = animated.availableAnimations.first else {
                status = "动画资源未能加载：\(name)"
                return false
            }
            playback?.stop()
            currentModel?.removeFromParent()
            mover.addChild(entity)
            currentModel = entity
            playback = animated.playAnimation(loop ? animation.repeat() : animation,
                                                transitionDuration: 0.10,
                                                startsPaused: false)
            return true
        } catch {
            status = "模型加载失败：\(error.localizedDescription)"
            return false
        }
    }

    private func playIdle() {
        selected = nil
        if show("idle", loop: true) {
            status = "狗狗已放置 · 选择一个动作"
        }
    }

    func play(_ action: PetAction) {
        guard placed else { return }
        finishTask?.cancel()
        mover.stopAllAnimations(recursive: false)
        guard show(action.rawValue, loop: action == .walk || action == .run) else { return }
        selected = action
        status = "正在表演：\(action.title)"
        if action.distance > 0 {
            var target = mover.transform
            // The golden retriever asset faces +Z in its own coordinate system.
            target.translation += mover.orientation.act(SIMD3<Float>(0, 0, action.distance))
            mover.move(to: target, relativeTo: mover.parent, duration: action.duration, timingFunction: .linear)
        }
        finishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(action.duration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.playIdle()
        }
    }

    func reset() {
        finishTask?.cancel()
        playback?.stop()
        currentModel?.removeFromParent()
        mover.stopAllAnimations(recursive: false)
        mover.removeFromParent()
        if let anchor { view.scene.removeAnchor(anchor) }
        self.anchor = nil
        currentModel = nil
        placed = false
        selected = nil
        status = "轻点地面重新放置狗狗"
    }
}

struct ARCameraView: UIViewRepresentable {
    @ObservedObject var pet: PetScene
    func makeUIView(context: Context) -> ARView {
        pet.start()
        return pet.view
    }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct DemoView: View {
    @StateObject private var pet = PetScene()
    var body: some View {
        ZStack {
            ARCameraView(pet: pet).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Text("AR Pet Demo")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    Button(action: pet.reset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("重新放置")
                }
                .padding(.horizontal, 18)
                Text(pet.status)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.horizontal)
                Spacer()
                HStack(spacing: 7) {
                    ForEach(PetAction.allCases) { action in
                        Button {
                            pet.play(action)
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: action.icon)
                                    .font(.system(size: 20, weight: .semibold))
                                Text(action.title).font(.caption.weight(.medium))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 64)
                            .foregroundStyle(pet.selected == action ? Color.black : Color.white)
                            .background(pet.selected == action ? Color.yellow : Color.white.opacity(0.13),
                                        in: RoundedRectangle(cornerRadius: 17))
                        }
                        .buttonStyle(.plain)
                        .disabled(!pet.placed)
                        .opacity(pet.placed ? 1 : 0.45)
                    }
                }
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 25))
                .padding(.horizontal, 12)
            }
            .padding(.top, 5)
            .padding(.bottom, 15)
        }
    }
}
