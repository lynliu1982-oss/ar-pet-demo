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

enum PetAction: String, CaseIterable, Identifiable {
    case walk, run, jump, turnHead, paw, bark, lieDown, roll, spin, scratchEar, shakeOff, playBow
    var id: String { rawValue }
    var title: String {
        switch self {
        case .walk: return "走"
        case .run: return "跑"
        case .jump: return "跳"
        case .turnHead: return "转头"
        case .paw: return "握手"
        case .bark: return "叫"
        case .lieDown: return "趴下"
        case .roll: return "卧倒"
        case .spin: return "转圈"
        case .scratchEar: return "挠耳朵"
        case .shakeOff: return "抖毛"
        case .playBow: return "邀请玩耍"
        }
    }
    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .jump: return "arrow.up"
        case .turnHead: return "arrow.left.and.right"
        case .paw: return "pawprint.fill"
        case .bark: return "speaker.wave.2.fill"
        case .lieDown: return "moon.zzz.fill"
        case .roll: return "arrow.uturn.backward"
        case .spin: return "arrow.clockwise"
        case .scratchEar: return "ear"
        case .shakeOff: return "waveform"
        case .playBow: return "heart.fill"
        }
    }
    var duration: Double {
        switch self {
        case .walk: return 1.34
        case .run: return 0.94
        case .jump: return 1.5
        case .turnHead: return 2.0
        case .paw: return 4.0
        case .bark: return 1.15
        case .lieDown: return 2.5
        case .roll: return 8.0
        case .spin: return 3.5
        case .scratchEar: return 3.333333
        case .shakeOff: return 3.708333
        case .playBow: return 4.125
        }
    }
    // Measured from contact-phase toe motion in the original 24 fps rig.
    // walk: ~0.94 m/s and run: ~4.2 m/s at native playback rate.
    var playbackRate: Float { self == .run ? 0.45 : 1.0 }
    var speed: Float {
        switch self {
        case .walk: return 0.94
        case .run: return 4.2 * playbackRate
        default: return 0
        }
    }
    var distance: Float { speed * Float(duration) }
}

@MainActor
final class PetScene: NSObject, ObservableObject {
    @Published var placed = false
    @Published var selected: PetAction?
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
    private var cacheOrder: [String] = []
    private enum RestPosture { case standing, sitting, lying }
    private var posture: RestPosture = .standing
    private var inactivityTask: Task<Void, Never>?
    private var postureTask: Task<Void, Never>?
    private var postureSerial = 0
    private var commandTask: Task<Void, Never>?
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
        posture = .sitting
        showRestLoop()
        scheduleInactivity()
    }

    private func load(_ name: String) throws -> Entity {
        if let cached = models[name] {
            cacheOrder.removeAll { $0 == name }
            cacheOrder.append(name)
            return cached
        }
        guard let url = Bundle.main.url(forResource: name, withExtension: "usdz") else {
            throw NSError(domain: "ARPetDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到 \(name).usdz"])
        }
        let entity = try Entity.load(contentsOf: url)
        models[name] = entity
        cacheOrder.append(name)
        while models.count > 4, let victim = cacheOrder.first(where: { $0 != name && models[$0] !== currentModel }) {
            models.removeValue(forKey: victim)
            cacheOrder.removeAll { $0 == victim }
        }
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
            playback?.speed = speed
            return true
        } catch {
            status = "模型加载失败：\(error.localizedDescription)"
            return false
        }
    }

    private func cancelInactivity() {
        inactivityTask?.cancel()
        inactivityTask = nil
    }

    private func showRestLoop() {
        selected = nil
        switch posture {
        case .standing:
            if show("idle", loop: true) { status = "狗狗站着 · 拖动摇杆控制" }
        case .sitting:
            if show("sitIdle", loop: true) { status = "狗狗坐着 · 随时可以叫它起来" }
        case .lying:
            if show("lieIdle", loop: true) { status = "狗狗趴着休息 · 随时可以叫它起来" }
        }
    }

    // A transition is one-shot. Any later command waits until it finishes.
    private func changePosture(_ clip: String, to destination: RestPosture) async {
        if let pending = postureTask { await pending.value }
        guard placed, !Task.isCancelled, posture != destination else { return }
        postureSerial += 1
        let serial = postureSerial
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.selected = nil
            guard self.show(clip, loop: false) else {
                if self.postureSerial == serial { self.postureTask = nil }
                return
            }
            self.status = destination == .standing ? "狗狗正在起身" : (destination == .sitting ? "狗狗正在坐下" : "狗狗正在趴下")
            try? await Task.sleep(nanoseconds: 1_250_000_000)
            guard !Task.isCancelled, self.placed, self.postureSerial == serial else { return }
            self.posture = destination
            self.postureTask = nil
            self.showRestLoop()
        }
        postureTask = task
        await task.value
    }

    private func scheduleInactivity() {
        cancelInactivity()
        guard placed, joystickTask == nil else { return }
        let start = CACurrentMediaTime()
        inactivityTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.placed, self.joystickTask == nil else { return }
            if let pending = self.postureTask { await pending.value }
            guard !Task.isCancelled else { return }
            if self.posture == .standing { await self.changePosture("sitDown", to: .sitting) }
            let remaining = max(0, 8 - (CACurrentMediaTime() - start))
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled, self.placed, self.joystickTask == nil else { return }
            if self.posture == .sitting { await self.changePosture("lieDown", to: .lying) }
            // Lie idle loops by itself, not the complete state sequence.
        }
    }

    private func ensureStanding() async -> Bool {
        cancelInactivity()
        if let pending = postureTask { await pending.value }
        guard !Task.isCancelled, placed else { return false }
        if posture == .lying { await changePosture("riseFromLie", to: .sitting) }
        guard !Task.isCancelled, placed else { return false }
        if posture == .sitting { await changePosture("standUp", to: .standing) }
        return !Task.isCancelled && placed && posture == .standing
    }

    private func playIdle() {
        posture = .standing
        showRestLoop()
        if joystickTask == nil { scheduleInactivity() }
    }

    @discardableResult
    private func steerToward(_ destination: Float, dt: Float) -> (angle: Float, error: Float) {
        let fwd = mover.orientation.act(SIMD3<Float>(0, 0, 1))
        let current = atan2(fwd.x, fwd.z)
        let delta = atan2(sin(destination - current), cos(destination - current))
        let limit = 3.5 * max(0, dt)
        let angle = current + min(limit, max(-limit, delta))
        mover.orientation = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
        let remainder = atan2(sin(destination - angle), cos(destination - angle))
        return (angle, abs(remainder))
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
        guard placed, action.speed > 0 else { return }
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        commandTask = Task { @MainActor [weak self] in
            guard let self, await self.ensureStanding(), !Task.isCancelled else { return }
            self.performWalkOrRun(action, angle: angle, distance: distance)
        }
    }

    private func performWalkOrRun(_ action: PetAction, angle: Float, distance: Float) {
        guard placed else { return }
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
        guard show(action.rawValue, loop: true, speed: 0.30) else { return }
        selected = action
        status = abs(direction - angle) > 0.01 ? "发现障碍 · 狗狗绕向空路" : "正在移动：\(action.title)"
        // Advance meters per second in the same clock as the gait.
        // Rechecking a short segment during movement reacts to newly mapped walls.
        finishTask = Task { @MainActor [weak self] in
            var remaining = travel
            var motionSpeed: Float = 0
            var last = CACurrentMediaTime()
            var checked = last
            while remaining > 0.001 {
                try? await Task.sleep(nanoseconds: 16_666_667)
                guard !Task.isCancelled, let self else { return }
                let now = CACurrentMediaTime()
                let dt = Float(min(max(0, now - last), 0.05))
                let steering = self.steerToward(direction, dt: dt)
                if now - checked > 0.12 && steering.error < 0.70 {
                    let lookahead = min(remaining, 0.40)
                    if !self.pathClear(from: self.mover.position(relativeTo: nil), angle: direction, distance: lookahead) {
                        self.playIdle()
                        self.status = "前方出现障碍 · 狗狗停下了"
                        return
                    }
                    checked = now
                }
                let braking = sqrt(2 * 3.7 * remaining)
                let desired = steering.error > 0.70 ? 0 : min(action.speed, braking) * max(0.2, cos(steering.error))
                motionSpeed += min(3.2 * dt, max(-4.2 * dt, desired - motionSpeed))
                let native: Float = action == .run ? 4.2 : 0.94
                self.playback?.speed = max(steering.error > 0.20 ? 0.25 : 0.10, motionSpeed / native)
                let step = steering.error > 0.70 ? 0 : min(remaining, motionSpeed * dt)
                self.mover.position += self.heading(steering.angle) * step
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
        cancelInactivity()
        commandTask?.cancel()
        finishTask?.cancel()
        stopBark()
        mover.stopAllAnimations(recursive: false)
        joystickTask = Task { @MainActor [weak self] in
            guard let self, await self.ensureStanding(), !Task.isCancelled else { return }
            var motionSpeed: Float = 0
            var last = CACurrentMediaTime()
            var lastCheck = 0.0
            var lastDesired: Float?
            var safeAngle: Float?
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_666_667)
                guard !Task.isCancelled, self.placed else { return }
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
                let nativeSpeed: Float = running ? 4.2 : 0.94
                // Use acceleration-limited world speed for gait playback below.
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
                    motionSpeed = 0
                    if self.selected != nil { self.playIdle() }
                    let message = "前方有障碍 · 请改变方向"
                    if self.status != message { self.status = message }
                    continue
                }
                let steering = self.steerToward(angle, dt: dt)
                let desiredSpeed = steering.error > 0.75 ? 0 : metersPerSecond * max(0.2, cos(steering.error))
                motionSpeed += min(3.2 * dt, max(-4.2 * dt, desiredSpeed - motionSpeed))
                let animationRate = max(steering.error > 0.20 ? 0.25 : 0.10, motionSpeed / nativeSpeed)
                if self.selected != action {
                    guard self.show(action.rawValue, loop: true, speed: animationRate) else {
                        self.stopJoystick(returnToIdle: false)
                        return
                    }
                    self.selected = action
                } else {
                    self.playback?.speed = animationRate
                }
                if steering.error < 0.75 {
                    self.mover.position += self.heading(steering.angle) * (motionSpeed * dt)
                }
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
            if postureTask == nil && posture == .standing { playIdle() }
            else { scheduleInactivity() }
        }
    }

    func play(_ action: PetAction) {
        guard placed else { return }
        stopJoystick(returnToIdle: false)
        if action.speed > 0 {
            let forward = mover.orientation.act(SIMD3<Float>(0, 0, 1))
            walkOrRun(action, angle: atan2(forward.x, forward.z), distance: action.distance)
            return
        }
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        commandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if action == .paw || action == .roll {
                if let pending = self.postureTask { await pending.value }
                guard !Task.isCancelled else { return }
                if self.posture == .lying { await self.changePosture("riseFromLie", to: .sitting) }
                if self.posture == .standing { await self.changePosture("sitDown", to: .sitting) }
                guard !Task.isCancelled, self.posture == .sitting else { return }
                let clip = action == .paw ? "pawLibrary" : "rollLibrary"
                guard self.show(clip, loop: false) else { return }
                self.selected = action
                self.status = "正在表演：\(action.title)"
                self.finishTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(action.duration * 1_000_000_000))
                    guard !Task.isCancelled, let self else { return }
                    self.showRestLoop()
                    self.scheduleInactivity()
                }
                return
            }
            if action == .lieDown {
                if let pending = self.postureTask { await pending.value }
                guard !Task.isCancelled else { return }
                if self.posture == .standing { await self.changePosture("sitDown", to: .sitting) }
                guard !Task.isCancelled else { return }
                if self.posture == .sitting { await self.changePosture("lieDown", to: .lying) }
                return
            }
            guard await self.ensureStanding(), !Task.isCancelled else { return }
            if action == .spin { self.performSpin() }
            else { self.performStandingAction(action) }
        }
    }

    private func performSpin() {
        // Use the actual walk gait and curve the dog's ground path; body yaw changes on every frame.
        guard show("walk", loop: true, speed: 0.55) else { return }
        selected = .spin
        status = "正在表演：转圈"
        let forward = mover.orientation.act(SIMD3<Float>(0, 0, 1))
        let initial = atan2(forward.x, forward.z)
        finishTask = Task { @MainActor [weak self] in
            var arc: Float = 0
            var last = CACurrentMediaTime()
            let omega: Float = 1.85
            let radius: Float = 0.28
            while arc < 2 * Float.pi {
                try? await Task.sleep(nanoseconds: 16_666_667)
                guard !Task.isCancelled, let self, self.placed else { return }
                let now = CACurrentMediaTime()
                let dt = Float(min(0.05, max(0, now - last)))
                last = now
                let delta = min(omega * dt, 2 * Float.pi - arc)
                let direction = initial + arc + delta
                if !self.pathClear(from: self.mover.position(relativeTo: nil), angle: direction, distance: 0.18) {
                    self.playIdle()
                    self.status = "附近有障碍，狗狗停下了"
                    return
                }
                let middle = initial + arc + delta * 0.5
                self.mover.position += self.heading(middle) * radius * delta
                arc += delta
                _ = self.steerToward(initial + arc, dt: dt)
            }
            self?.playIdle()
        }
    }

    private func performStandingAction(_ action: PetAction) {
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
        finishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(action.duration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.playIdle()
        }
    }

    func reset() {
        cancelInactivity()
        commandTask?.cancel()
        postureSerial += 1
        postureTask?.cancel()
        postureTask = nil
        posture = .standing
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
    private let diameter: CGFloat = 150
    private let travel: CGFloat = 43

    var body: some View {
        ZStack {
            Color.clear
            Group {
                if #available(iOS 26.0, *) {
                    Circle().fill(.clear)
                        .frame(width: 70, height: 70)
                        .glassEffect(.regular.interactive(), in: .circle)
                } else {
                    Circle().fill(.ultraThinMaterial)
                        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                        .frame(width: 70, height: 70)
                }
            }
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
    @State private var showCredits = false
    var body: some View {
        ZStack {
            ARCameraView(pet: pet).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Text("AR Pet Demo")
                        .font(.headline.weight(.semibold))
                    Spacer()
                    Button { showCredits = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("素材鸣谢")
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
                HStack {
                    Spacer(minLength: 0)
                    VStack(spacing: 9) {
                        ForEach([PetAction.jump, .paw, .lieDown, .roll, .scratchEar, .shakeOff, .playBow]) { action in
                            Button { pet.play(action) } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: action.icon)
                                        .font(.system(size: 19, weight: .semibold))
                                    Text(action.title).font(.caption2.weight(.medium))
                                }
                                .frame(width: 55, height: 55)
                                .foregroundStyle(.white)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 20)
                                        .strokeBorder(pet.selected == action ? .yellow : .white.opacity(0.22), lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(!pet.placed)
                            .opacity(pet.placed ? 1 : 0.45)
                        }
                    }
                    .padding(.trailing, 12)
                }
                Spacer(minLength: 0)
                DirectionJoystick(enabled: pet.placed, onMove: { pet.setJoystick($0) }, onEnd: { pet.stopJoystick() })
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 5)
            .padding(.bottom, 15)
        }
        .sheet(isPresented: $showCredits) {
            NavigationStack {
                List {
                    Section("动作素材") {
                        Link("Animated Dog Sits Rolls Over Shake Paw – LasquetiSpice", destination: URL(string: "https://sketchfab.com/3d-models/d9020159339145e6b9ecd5f3d830830f")!)
                        Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                        Text("骨骼动作经过截取、重定向、姿态对齐和地面接触调整。优化下载由 paprika3D 提供。")
                        Link("Ultimate Animated Animals – Quaternius (CC0)", destination: URL(string: "https://quaternius.com/packs/ultimateanimatedanimals.html")!)
                        Link("Mesh2Motion (CC0) – Scratch Ear, Shake Off, Play Bow", destination: URL(string: "https://github.com/Mesh2Motion/mesh2motion-app")!)
                    }
                }
                .navigationTitle("素材鸣谢")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showCredits = false } } }
            }
        }
        .onDisappear { pet.stopJoystick() }
    }
}
