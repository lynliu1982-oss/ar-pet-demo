import SwiftUI
import RealityKit
import ARKit
import UIKit
import AVFoundation
import QuartzCore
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

enum PetKind: String, CaseIterable, Identifiable {
    case golden, spaniel
    var id: String { rawValue }
    var title: String { self == .golden ? "金毛" : "史宾格" }
    var resourcePrefix: String { self == .golden ? "" : "spaniel-" }
    var actions: [PetAction] {
        switch self {
        case .golden: return [.walk, .run, .jump, .turnHead, .paw, .bark]
        case .spaniel: return [.walk, .run, .sit, .eat, .bark]
        }
    }
    // Native gait cycle lengths from each rig's 24 fps clips.
    func duration(_ action: PetAction) -> Double {
        switch (self, action) {
        case (.golden, .walk): return 1.34
        case (.golden, .run): return 0.94
        case (.spaniel, .walk): return 0.67
        case (.spaniel, .run): return 0.375
        case (_, .jump): return 1.5
        case (_, .turnHead): return 2.0
        case (_, .paw): return 2.5
        case (_, .sit): return 6.67
        case (_, .eat): return 4.17
        case (_, .bark): return 1.15
        }
    }
    // Golden speeds measured from contact-phase toe motion in the original
    // 24 fps rig: walk ~0.94 m/s, run ~4.2 m/s at native playback rate.
    // Spaniel cycles are about half as long; speeds are scaled to a similar
    // stride length and need on-device confirmation.
    func playbackRate(_ action: PetAction) -> Float {
        guard action == .run else { return 1.0 }
        return self == .golden ? 0.45 : 0.60
    }
    func nativeSpeed(_ action: PetAction) -> Float {
        switch (self, action) {
        case (.golden, .walk): return 0.94
        case (.golden, .run): return 4.2
        case (.spaniel, .walk): return 0.85
        case (.spaniel, .run): return 3.2
        default: return 0
        }
    }
    func speed(_ action: PetAction) -> Float {
        nativeSpeed(action) * playbackRate(action)
    }
}

enum PetAction: String, CaseIterable, Identifiable {
    case walk, run, jump, turnHead, paw, sit, eat, bark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .walk: return "走"
        case .run: return "跑"
        case .jump: return "跳"
        case .turnHead: return "转头"
        case .paw: return "握手"
        case .sit: return "坐下"
        case .eat: return "吃饭"
        case .bark: return "叫"
        }
    }
    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .jump: return "arrow.up"
        case .turnHead: return "arrow.left.and.right"
        case .paw: return "pawprint.fill"
        case .sit: return "figure.seated.side"
        case .eat: return "fork.knife"
        case .bark: return "speaker.wave.2.fill"
        }
    }
}

@MainActor
final class PetScene: NSObject, ObservableObject {
    @Published var placed = false
    @Published var selected: PetAction?
    @Published var petKind: PetKind = .golden
    @Published var status = "缓慢移动手机扫描地面，再轻点地面放置狗狗"
    let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private var anchor: AnchorEntity?
    private let mover = Entity()
    private let soundEmitter = Entity()
    private var barkResource: AudioFileResource?
    private var barkPlayback: AudioPlaybackController?
    private var fallbackAudio: AVAudioPlayer?
    private var hasSceneMesh = false
    private var currentModel: Entity?
    private var models: [String: Entity] = [:]
    private var playback: AnimationPlaybackController?
    private var finishTask: Task<Void, Never>?
    private var joystickTask: Task<Void, Never>?
    private var joystickInput = SIMD2<Float>(repeating: 0)
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        guard ARWorldTrackingConfiguration.isSupported else {
            status = "此设备不支持 AR 世界追踪，请使用真机"
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        config.environmentTexturing = .automatic
        hasSceneMesh = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        if hasSceneMesh {
            config.sceneReconstruction = .mesh
            view.environment.sceneUnderstanding.options.insert(.collision)
            view.environment.sceneUnderstanding.options.insert(.occlusion)
        }
        soundEmitter.position = SIMD3<Float>(0, 0.52, 0.43)
        mover.addChild(soundEmitter)
        view.session.run(config)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(place(_:))))
    }

    @objc private func place(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: view)
        let hits = view.raycast(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal)
        let hit = hits.first ?? view.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first
        guard let hit else {
            status = "尚未找到地面，请继续缓慢移动手机"
            return
        }
        let world = SIMD3<Float>(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
        if placed {
            // A floor tap after placement directs the dog, not the phone.
            let current = mover.position(relativeTo: nil)
            var offset = world - current
            offset.y = 0
            let distance = simd_length(offset)
            guard distance > 0.15 else { return }
            walkOrRun(.walk, angle: atan2(offset.x, offset.z), distance: min(distance, 3.0))
            return
        }
        // A translation-only anchor keeps the dog's local Y vertical and
        // local X/Z aligned with the AR world for ground locomotion.
        let newAnchor = AnchorEntity(world: world)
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
    private func show(_ name: String, loop: Bool, speed: Float = 1) -> Bool {
        // Spaniel has no bark clip; it barks from idle with the shared audio.
        let resource = petKind.resourcePrefix + (petKind == .spaniel && name == "bark" ? "idle" : name)
        do {
            let entity = try load(resource)
            guard let animated = animatedChild(entity),
                  let animation = animated.availableAnimations.first else {
                status = "动画资源未能加载：\(resource)"
                return false
            }
            playback?.stop()
            currentModel?.removeFromParent()
            mover.addChild(entity)
            currentModel = entity
            playback = animated.playAnimation(loop ? animation.repeat() : animation,
                                                transitionDuration: 0.10,
                                                startsPaused: false)
            playback?.speed = speed
            return true
        } catch {
            status = "模型加载失败：\(error.localizedDescription)"
            return false
        }
    }

    private func playIdle() {
        selected = nil
        if show("idle", loop: true) {
            status = "拖动摇杆控制狗狗 · 也可轻点地面"
        }
    }

    private func stopBark() {
        barkPlayback?.stop()
        barkPlayback = nil
        fallbackAudio?.stop()
        fallbackAudio = nil
    }

    private func playBark() {
        stopBark()
        guard let url = Bundle.main.url(forResource: "bark", withExtension: "m4a") else {
            status = "未找到狗叫音频"
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            if barkResource == nil {
                barkResource = try AudioFileResource.load(contentsOf: url, withName: "dog-bark",
                                                          inputMode: .spatial, loadingStrategy: .preload, shouldLoop: false)
            }
            if let resource = barkResource {
                barkPlayback = soundEmitter.playAudio(resource)
            }
        } catch {
            // Ensure audio remains audible even if a device's spatial engine rejects the resource.
            fallbackAudio = try? AVAudioPlayer(contentsOf: url)
            fallbackAudio?.prepareToPlay()
            fallbackAudio?.play()
        }
    }

    private func heading(_ angle: Float) -> SIMD3<Float> {
        SIMD3<Float>(sin(angle), 0, cos(angle))
    }

    // The sensing origin is the dog, not the camera. Six rays at two heights
    // and three lateral offsets sample the virtual dog's forward body envelope.
    private func pathClear(from worldPosition: SIMD3<Float>, angle: Float, distance: Float) -> Bool {
        let forward = heading(angle)
        let right = SIMD3<Float>(cos(angle), 0, -sin(angle))
        let reach = distance + 0.30
        if hasSceneMesh {
            for height in [Float(0.22), 0.46] {
                for lateral in [Float(-0.14), 0, 0.14] {
                    let origin = worldPosition + right * lateral + SIMD3<Float>(0, height, 0)
                    let hits = view.scene.raycast(origin: origin, direction: forward, length: reach,
                                                  query: .nearest, mask: .sceneUnderstanding, relativeTo: nil)
                    if !hits.isEmpty { return false }
                }
            }
        }
        // Vertical plane fallback on non-LiDAR devices, and for walls whose
        // plane has been detected before the reconstructed mesh is ready.
        let walls = view.session.currentFrame?.anchors.compactMap { $0 as? ARPlaneAnchor }.filter { $0.alignment == .vertical } ?? []
        for wall in walls {
            let inverse = simd_inverse(wall.transform)
            let center = wall.center
            let extent = wall.extent
            guard extent.x > 0.20, extent.z > 0.20 else { continue }
            for height in [Float(0.22), 0.46] {
                let start = worldPosition + SIMD3<Float>(0, height, 0)
                let a = inverse * SIMD4<Float>(start.x, start.y, start.z, 1)
                let end = start + forward * reach
                let b = inverse * SIMD4<Float>(end.x, end.y, end.z, 1)
                // Let the dog move away from a wall even if it starts close.
                if abs(a.y) < 0.22 && a.y * b.y > 0 && abs(b.y) > abs(a.y) { continue }
                let count = max(1, Int(ceil(reach / 0.09)))
                for step in 0...count {
                    let fraction = Float(step) / Float(count)
                    let p = a + (b - a) * fraction
                    if abs(p.y) < 0.22 &&
                        abs(p.x - center.x) < extent.x * 0.5 + 0.18 &&
                        abs(p.z - center.z) < extent.z * 0.5 + 0.12 { return false }
                }
            }
        }
        return true
    }

    private func walkOrRun(_ action: PetAction, angle: Float, distance: Float) {
        guard placed, petKind.speed(action) > 0 else { return }
        stopJoystick(returnToIdle: false)
        finishTask?.cancel()
        stopBark()
        mover.stopAllAnimations(recursive: false)
        let current = mover.position(relativeTo: nil)
        let alternatives: [Float] = [0, .pi / 4, -.pi / 4, .pi / 2, -.pi / 2, 3 * .pi / 4, -3 * .pi / 4, .pi]
        var route: (Float, Float)?
        for offset in alternatives {
            let step = offset == 0 ? distance : min(distance, 0.85)
            if pathClear(from: current, angle: angle + offset, distance: step) {
                route = (angle + offset, step)
                break
            }
        }
        guard let (direction, travel) = route else {
            playIdle()
            status = "前方有墙或障碍 · 狗狗停下了"
            return
        }
        mover.orientation = simd_quatf(angle: direction, axis: SIMD3<Float>(0, 1, 0))
        guard show(action.rawValue, loop: true, speed: petKind.playbackRate(action)) else { return }
        selected = action
        status = abs(direction - angle) > 0.01 ? "发现障碍 · 狗狗绕向空路" : "正在移动：\(action.title)"
        let vector = heading(direction)
        // Advance meters per second in the same clock as the gait.
        // Rechecking a short segment during movement reacts to newly mapped walls.
        finishTask = Task { @MainActor [weak self] in
            var remaining = travel
            var last = CACurrentMediaTime()
            var checked = last
            while remaining > 0.001 {
                try? await Task.sleep(nanoseconds: 16_666_667)
                guard !Task.isCancelled, let self else { return }
                let now = CACurrentMediaTime()
                if now - checked > 0.12 {
                    let lookahead = min(remaining, 0.40)
                    if !self.pathClear(from: self.mover.position(relativeTo: nil), angle: direction, distance: lookahead) {
                        self.playIdle()
                        self.status = "前方出现障碍 · 狗狗停下了"
                        return
                    }
                    checked = now
                }
                let step = min(remaining, self.petKind.speed(action) * Float(min(now - last, 0.05)))
                self.mover.position += vector * step
                remaining -= step
                last = now
            }
            self?.playIdle()
        }
    }

    // Screen-relative joystick direction: pushing up follows the camera's
    // horizontal forward vector; the dog then senses from its own location.
    func setJoystick(_ input: SIMD2<Float>) {
        guard placed else { return }
        let magnitude = simd_length(input)
        if magnitude < 0.12 {
            stopJoystick()
            return
        }
        joystickInput = magnitude > 1 ? input / magnitude : input
        guard joystickTask == nil else { return }
        finishTask?.cancel()
        stopBark()
        mover.stopAllAnimations(recursive: false)
        joystickTask = Task { @MainActor [weak self] in
            var last = CACurrentMediaTime()
            var lastCheck = 0.0
            var lastDesired: Float?
            var safeAngle: Float?
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_666_667)
                guard !Task.isCancelled, let self, self.placed else { return }
                let now = CACurrentMediaTime()
                let dt = Float(min(max(0, now - last), 0.05))
                last = now
                let input = self.joystickInput
                let power = min(1, simd_length(input))
                if power < 0.12 { continue }
                var cameraForward = SIMD3<Float>(0, 0, -1)
                if let camera = self.view.session.currentFrame?.camera.transform {
                    let projected = SIMD3<Float>(-camera.columns.2.x, 0, -camera.columns.2.z)
                    if simd_length(projected) > 0.05 { cameraForward = simd_normalize(projected) }
                }
                let cameraRight = SIMD3<Float>(-cameraForward.z, 0, cameraForward.x)
                let worldDirection = simd_normalize(cameraRight * input.x + cameraForward * input.y)
                let desired = atan2(worldDirection.x, worldDirection.z)
                let running = power > 0.78
                let action: PetAction = running ? .run : .walk
                let intensity = (power - 0.12) / 0.88
                // Keep gait playback at the same speed as physical translation.
                let metersPerSecond: Float = running ? (1.0 + 0.9 * intensity) : (0.22 + 0.72 * intensity)
                let nativeSpeed: Float = self.petKind.nativeSpeed(action)
                let animationRate = metersPerSecond / nativeSpeed
                let angleChanged: Bool
                if let previous = lastDesired {
                    let delta = desired - previous
                    angleChanged = abs(atan2(sin(delta), cos(delta))) > 0.18
                } else { angleChanged = true }
                if angleChanged || now - lastCheck > 0.12 {
                    let position = self.mover.position(relativeTo: nil)
                    let offsets: [Float] = [0, .pi / 6, -.pi / 6, .pi / 3, -.pi / 3, .pi / 2, -.pi / 2]
                    safeAngle = offsets.first(where: { self.pathClear(from: position, angle: desired + $0, distance: max(0.18, metersPerSecond * 0.20)) }).map { desired + $0 }
                    lastCheck = now
                    lastDesired = desired
                }
                guard let angle = safeAngle else {
                    if self.selected != nil { self.playIdle() }
                    let message = "前方有障碍 · 请改变方向"
                    if self.status != message { self.status = message }
                    continue
                }
                self.mover.orientation = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
                if self.selected != action {
                    guard self.show(action.rawValue, loop: true, speed: animationRate) else {
                        self.stopJoystick(returnToIdle: false)
                        return
                    }
                    self.selected = action
                } else {
                    self.playback?.speed = animationRate
                }
                self.mover.position += self.heading(angle) * (metersPerSecond * dt)
                let delta = angle - desired
                let avoiding = abs(atan2(sin(delta), cos(delta))) > 0.1
                let message = avoiding ? "正在绕开障碍" : (running ? "摇杆控制 · 跑" : "摇杆控制 · 走")
                if self.status != message { self.status = message }
            }
        }
    }

    func stopJoystick(returnToIdle: Bool = true) {
        joystickInput = SIMD2<Float>(repeating: 0)
        let wasActive = joystickTask != nil
        joystickTask?.cancel()
        joystickTask = nil
        if wasActive && returnToIdle && placed {
            playIdle()
        }
    }

    func play(_ action: PetAction) {
        guard placed else { return }
        stopJoystick(returnToIdle: false)
        if petKind.speed(action) > 0 {
            let forward = mover.orientation.act(SIMD3<Float>(0, 0, 1))
            walkOrRun(action, angle: atan2(forward.x, forward.z), distance: petKind.speed(action) * Float(petKind.duration(action)))
            return
        }
        finishTask?.cancel()
        stopBark()
        mover.stopAllAnimations(recursive: false)
        if action == .bark {
            // Audio and the authored head/jaw clip start in the same action.
            if !show("bark", loop: false) { _ = show("idle", loop: true) }
            playBark()
        } else {
            guard show(action.rawValue, loop: false) else { return }
        }
        selected = action
        status = "正在表演：\(action.title)"
        let duration = petKind.duration(action)
        finishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.playIdle()
        }
    }

    func switchPet(_ kind: PetKind) {
        guard kind != petKind else { return }
        stopJoystick(returnToIdle: false)
        finishTask?.cancel()
        stopBark()
        petKind = kind
        selected = nil
        if placed {
            playIdle()
            status = "已切换到\(kind.title) · 拖动摇杆控制狗狗"
        } else {
            status = "已切换到\(kind.title) · 轻点地面放置狗狗"
        }
    }

    func reset() {
        stopJoystick(returnToIdle: false)
        finishTask?.cancel()
        stopBark()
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

struct DirectionJoystick: View {
    let enabled: Bool
    let onMove: (SIMD2<Float>) -> Void
    let onEnd: () -> Void
    @State private var knob = CGSize.zero
    private let diameter: CGFloat = 112
    private let travel: CGFloat = 36

    var body: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(.white.opacity(0.30), lineWidth: 1))
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .offset(y: -44)
            Image(systemName: "arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .offset(y: 44)
            Image(systemName: "arrow.left")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .offset(x: -44)
            Image(systemName: "arrow.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .offset(x: 44)
            Circle()
                .fill(Color.yellow)
                .frame(width: 39, height: 39)
                .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                .offset(knob)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .opacity(enabled ? 1 : 0.45)
        .allowsHitTesting(enabled)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    let x = value.location.x - diameter / 2
                    let y = value.location.y - diameter / 2
                    let length = sqrt(x * x + y * y)
                    let scale = length > travel ? travel / length : 1
                    knob = CGSize(width: x * scale, height: y * scale)
                    onMove(SIMD2<Float>(Float(knob.width / travel), Float(-knob.height / travel)))
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.75)) { knob = .zero }
                    onEnd()
                }
        )
        .onChange(of: enabled) { value in
            if !value { knob = .zero; onEnd() }
        }
        .accessibilityLabel("狗狗移动摇杆")
        .accessibilityHint("拖动以控制方向和速度，松手停下")
    }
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
                    HStack(spacing: 4) {
                        ForEach(PetKind.allCases) { kind in
                            Button(kind.title) { pet.switchPet(kind) }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .foregroundStyle(pet.petKind == kind ? Color.black : Color.white)
                                .background(pet.petKind == kind ? Color.yellow : Color.white.opacity(0.13),
                                            in: Capsule())
                        }
                    }
                    .padding(4)
                    .background(.ultraThinMaterial, in: Capsule())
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
                HStack(spacing: 14) {
                    DirectionJoystick(enabled: pet.placed, onMove: { pet.setJoystick($0) }, onEnd: { pet.stopJoystick() })
                    VStack(alignment: .leading, spacing: 4) {
                        Text("移动控制").font(.caption.weight(.semibold))
                        Text("轻推走 · 重推跑\n松手停止").font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    Spacer()
                }
                .padding(.horizontal, 18)
                HStack(spacing: 7) {
                    ForEach(pet.petKind.actions) { action in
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
        .onDisappear { pet.stopJoystick() }
    }
}
