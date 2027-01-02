import Combine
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
    // Actions actually present on each dog's rig. The spaniel ships
    // idle/walk/run/sit/eat clips (bark reuses the shared audio from idle);
    // it has no jump/paw/roll/scratch/shake/play-bow or motion-bank clips.
    var availableActions: Set<PetAction> {
        switch self {
        case .golden: return [.walk, .run, .jump, .paw, .lieDown, .roll, .scratchEar, .shakeOff, .playBow, .bark]
        case .spaniel: return [.walk, .run, .bark, .lieDown, .spin, .eat]
        }
    }
    var supportsLibrary: Bool { self == .golden }
    // Native gait speed (m/s) at playback rate 1. Golden measured from the
    // rig; spaniel cycles are about half as long, scaled to a similar stride
    // length and still to be confirmed on device.
    func nativeSpeed(running: Bool) -> Float {
        switch (self, running) {
        case (.golden, false): return 0.94
        case (.golden, true): return 4.2
        case (.spaniel, false): return 0.85
        case (.spaniel, true): return 3.2
        }
    }
    // Map a golden clip name to this dog's bundled clip. Spaniel posture
    // clips are derived from its sit performance (sit-down/sit-idle/stand-up);
    // lying reuses the sitting clips because the spaniel has no lie clip.
    func clip(for name: String) -> String {
        guard self == .spaniel else { return name }
        switch name {
        case "idle", "bark", "lookUp", "turnHead": return "spaniel-idle"
        case "walk": return "spaniel-walk"
        case "run": return "spaniel-run"
        case "eat": return "spaniel-eat"
        case "sitDown", "lieDown": return "spaniel-sit-down"
        case "sitIdle", "lieIdle": return "spaniel-sit-idle"
        case "standUp", "riseFromLie": return "spaniel-stand-up"
        default: return "spaniel-idle"
        }
    }
}

@MainActor
final class PetScene: NSObject, ObservableObject {
    @Published var placed = false
    @Published var selected: PetAction?
    @Published private(set) var profile = PetProfile.demoDog
    @Published private(set) var petKind: PetKind = .golden
    @Published var status = "缓慢移动手机扫描地面，再轻点地面放置狗狗"
    @Published private(set) var lookPreset: PetLookPreset = .optimized
    @Published private(set) var lookReady = false
    @Published private(set) var lookStatus = "准备材质…"
    @Published private(set) var lightingCompensation: Double = 0
    @Published private(set) var groundingShadows = true
    private let lookController = PetLookController()
    private var lookTask: Task<Void, Never>?
    let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private var anchor: AnchorEntity?
    private let mover = Entity()
    private let soundEmitter = Entity()
    private var barkResource: AudioFileResource?
    private var barkPlayback: AudioPlaybackController?
    private var fallbackAudio: AVAudioPlayer?
    private var barkEchoUntil: Double = 0
    private var hasSceneMesh = false
    private var hasNavigationDepth = false
    @Published private var options = ComparisonOptions.read() {
        didSet {
            guard options != oldValue else { return }
            options.save()
            restartTiming()
            if !options.debug { navigationOverlay = nil }
            if options.needsDepth != oldValue.needsDepth {
                if !options.needsDepth { Task { [mapper] in await mapper.releaseMap() } }
                if hasSceneMesh, let config = view.session.configuration as? ARWorldTrackingConfiguration {
                    configureNavigation(config)
                    view.session.run(config, options: [])
                }
            }
        }
    }
    var isClassic: Bool { options.isClassic }
    var navigationDebug: Bool { options.debug }
    var companionEnabled: Bool { options.companion }
    var navigationEnabled: Bool { options.navigation }
    var bankEnabled: Bool { !options.pauseBank }
    var fetchEnabled: Bool { options.fetch }
    private var timingSubscription: (any Cancellable)?
    private(set) var timing = SceneTiming()
    func restartTiming() {
        timing = SceneTiming()
        workload = PetWorkload()
        workload.physics = view.environment.sceneUnderstanding.options.contains(.physics)
    }
    @Published private(set) var navigationOverlay: NavDebug?
    private var navigationTicket = NavTicket()
    private enum ScanResponse { case ready(NavReview?) }
    private var scanResponse: ScanResponse?
    private let mapper = NavMapper()
    private var currentModel: Entity? {
        didSet { if currentModel !== oldValue { readMouth = nil; mouthModel = nil } }
    }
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
    private(set) var workload = PetWorkload()
    private var bankPlaying = false
    private var bankSerial: UInt64 = 0
    @Published private(set) var companionActivity = ""
    private var companionSessionActive = true
    private var companionTimer: Task<Void, Never>?
    private var companionOwnsCommand = false
    private var previousChoice: CompanionChoice?
    @Published private(set) var fetching = false
    private var fetchGeneration: UInt64 = 0
    private var toyBall: ModelEntity?
    private var carryTask: Task<Void, Never>?
    private var pendingModels = [String: Task<Entity, Error>]()
    private var restTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private weak var mouthModel: Entity?
    private var readMouth: (() -> SIMD3<Float>?)?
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
        // ARView already performs automatic ambient light/color adaptation.
        // Explicitly retain the native grounding shadow instead of layering an artificial dark plane.
        config.isLightEstimationEnabled = true
        view.renderOptions.remove(.disableGroundingShadows)
        view.environment.lighting.intensityExponent = 0
        prepareLookResources()
        hasSceneMesh = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        if hasSceneMesh {
            hasNavigationDepth = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
            configureNavigation(config)
            view.environment.sceneUnderstanding.options.insert(.collision)
            view.environment.sceneUnderstanding.options.insert(.occlusion)
        }
        soundEmitter.position = SIMD3<Float>(0, 0.52, 0.43)
        timingSubscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            guard let self, UIApplication.shared.applicationState == .active else { return }
            self.timing.record(CACurrentMediaTime())
        }
        mover.addChild(soundEmitter)
        view.session.run(config)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(place(_:))))
        Task { @MainActor [weak self] in _ = try? await self?.load("sitIdle") }
    }

    private func prepareLookResources() {
        guard !lookReady, lookTask == nil else { return }
        lookTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.lookTask = nil }
            do {
                try await self.lookController.prepare()
                self.lookReady = true
                self.lookStatus = "材质可切换"
                self.applyLookToAllLoadedModels()
            } catch {
                self.lookReady = false
                self.lookPreset = .original
                self.lookStatus = "优化材质加载失败，已保留原始材质"
                self.applyLookToAllLoadedModels()
            }
        }
    }

    private func applyLookToAllLoadedModels() {
        var count = 0
        for (name, entity) in models where !name.hasPrefix("spaniel-") {
            count += lookController.apply(to: entity, preset: lookPreset)
        }
        if lookReady && lookPreset != .original && !models.isEmpty && count == 0 {
            lookStatus = "未发现可修改的 PBR 材质"
        } else if lookReady {
            lookStatus = "材质：" + lookPreset.title
        }
    }

    func setLookPreset(_ preset: PetLookPreset) {
        lookPreset = preset
        if !lookReady && preset != .original { prepareLookResources() }
        applyLookToAllLoadedModels()
    }

    func setLightingCompensation(_ value: Double) {
        lightingCompensation = min(0.5, max(-0.5, value))
        // A small optional user compensation; zero is native automatic AR lighting.
        view.environment.lighting.intensityExponent = Float(lightingCompensation)
    }

    func setGroundingShadows(_ enabled: Bool) {
        groundingShadows = enabled
        if enabled { view.renderOptions.remove(.disableGroundingShadows) }
        else { view.renderOptions.insert(.disableGroundingShadows) }
    }

    @objc private func place(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: view)
        let hits = view.raycast(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal)
        if placed && navigationEnabled && !canNavigate {
            stopCommand(message: navigationHint)
            return
        }
        let hit = hits.first ?? view.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first
        guard let hit else {
            if placed && navigationEnabled { stopCommand(message: "请先扫描地面，再点击已扫描的位置") }
            else { status = "尚未找到地面，请继续缓慢移动手机" }
            return
        }
        if navigationEnabled, let plane = hit.anchor as? ARPlaneAnchor,
           plane.classification == .table || plane.classification == .seat || plane.classification == .ceiling {
            if placed { stopCommand(message: "请点击与狗狗同一高度的地面") }
            else { status = "请在地面放置狗狗" }
            return
        }
        let world = SIMD3<Float>(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
        guard abs(world.x) < 10000, abs(world.y) < 10000, abs(world.z) < 10000 else { return }
        if placed {
            if !navigationEnabled {
                let p = mover.position(relativeTo: nil)
                guard simd_length(SIMD2<Float>(world.x - p.x,world.z - p.z)) > 0.15 else { return }
            }
            dispatch(.moveTo(world))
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

    // Start one asynchronous USDZ request per clip, shared by prefetch and playback.
    // Cache the result even when the first waiting command has been superseded.
    private func load(_ name: String) async throws -> Entity {
        try Task.checkCancellation()
        if let cached = models[name] {
            cacheOrder.removeAll { $0 == name }
            cacheOrder.append(name)
            return cached
        }
        if let request = pendingModels[name] { return try await request.value }
        guard let url = Bundle.main.url(forResource: name, withExtension: "usdz") else {
            throw NSError(domain: "ARPetDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到 \(name).usdz"])
        }
        // Bound peak residency before requesting another skinned model.
        while let busy = pendingModels.values.first {
            _ = try? await busy.value
            try Task.checkCancellation()
            await Task.yield()
            if let cached = models[name] { return cached }
            if let shared = pendingModels[name] { return try await shared.value }
        }
        while models.count >= 3, let victim = cacheOrder.first(where: { models[$0] !== currentModel }) {
            models.removeValue(forKey: victim)
            cacheOrder.removeAll { $0 == victim }
        }
        lookController.discardUnusedMaterials()
        let loadStart = CACurrentMediaTime()
        let request = Task { @MainActor () throws -> Entity in
            if #available(iOS 18, *) {
                return try await Entity(contentsOf: url)
            }
            for try await entity in Entity.loadAsync(contentsOf: url).values { return entity }
            throw CancellationError()
        }
        pendingModels[name] = request
        defer { pendingModels[name] = nil }
        let entity = try await request.value
        models[name] = entity
        if !name.hasPrefix("spaniel-") {
            _ = lookController.apply(to: entity, preset: lookPreset)
        }
        cacheOrder.append(name)
        workload.modelMS = (CACurrentMediaTime() - loadStart) * 1000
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
    private func show(_ name: String, loop: Bool, speed: Float = 1, resting: Bool = false) async -> Bool {
        guard !Task.isCancelled, placed else { return false }
        if !resting { restTask?.cancel() }
        let name = petKind.clip(for: name)
        do {
            let entity = try await load(name)
            guard !Task.isCancelled, placed else { return false }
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
            guard !Task.isCancelled, placed else { return false }
            status = "模型加载失败：\(error.localizedDescription)"
            return false
        }
    }

    private func cancelInactivity() {
        cancelCompanionTimer()
        inactivityTask?.cancel()
        inactivityTask = nil
    }

    private func showRestLoop() {
        selected = nil
        let clip: String
        switch posture {
        case .standing: clip = "idle"; status = "狗狗站着 · 拖动摇杆控制"
        case .sitting: clip = "sitIdle"; status = "狗狗坐着 · 随时可以叫它起来"
        case .lying: clip = "lieIdle"; status = "狗狗趴着休息 · 随时可以叫它起来"
        }
        restTask?.cancel()
        restTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            _ = await self.show(clip, loop: true, resting: true)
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
            guard await self.show(clip, loop: false) else {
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

    private func scheduleInactivity(since arrival: TimeInterval? = nil) {
        cancelInactivity()
        guard placed, joystickTask == nil else { return }
        companionOwnsCommand = false
        companionActivity = ""
        scheduleCompanion()
        let start = arrival ?? CACurrentMediaTime()
        inactivityTask = Task { @MainActor [weak self] in
            let untilSit = max(0, 3 - (CACurrentMediaTime() - start))
            try? await Task.sleep(nanoseconds: UInt64(untilSit * 1_000_000_000))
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

    private func playIdle(since arrival: TimeInterval? = nil) {
        posture = .standing
        showRestLoop()
        if joystickTask == nil { scheduleInactivity(since: arrival) }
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
            let session = AVAudioSession.sharedInstance()
            // Do not switch the mic off while an on-device recognition session is active.
            if session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
            }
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

    private func requestClassic(_ target: SIMD2<Float>, owner: Bool) {
        let current = mover.position(relativeTo: nil)
        switch ClassicMove.resolve(from: SIMD2(current.x,current.z), to: target, owner: owner) {
        case .stay: stopCommand()
        case .lookUp: requestLookAtOwner()
        case let .walk(yaw,metres,greet):
            walkOrRun(.walk,angle: yaw,distance: metres,lookOnArrival: greet)
        }
    }


    private func walkOrRun(_ action: PetAction, angle: Float, distance: Float, lookOnArrival: Bool = false) {
        guard placed, action.speed > 0 else { return }
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        commandTask = Task { @MainActor [weak self] in
            guard let self, await self.ensureStanding(), !Task.isCancelled else { return }
            await self.performWalkOrRun(action, angle: angle, distance: distance, lookOnArrival: lookOnArrival)
        }
    }

    private func performWalkOrRun(_ action: PetAction, angle: Float, distance: Float, lookOnArrival: Bool = false) async {
        guard placed else { return }
        stopBark()
        mover.stopAllAnimations(recursive: false)
        let current = mover.position(relativeTo: nil)
        let alternatives: [Float] = [0, .pi / 4, -.pi / 4, .pi / 2, -.pi / 2, 3 * .pi / 4, -3 * .pi / 4, .pi]
        var route: (Float, Float)?
        for offset in alternatives {
            let step = offset == 0 ? distance : min(distance, 0.85)
            // Long targets are not rejected by a distant unscanned segment;
            // check the next short segment again during actual movement.
            if pathClear(from: current, angle: angle + offset, distance: min(step, 0.85)) {
                route = (angle + offset, step)
                break
            }
        }
        guard let (direction, travel) = route else {
            playIdle()
            status = "前方有墙或障碍 · 狗狗停下了"
            return
        }
        guard await show(action.rawValue, loop: true, speed: 0.30) else { return }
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
                guard let frame = self.view.session.currentFrame,
                      case .normal = frame.camera.trackingState, self.anchor?.isAnchored == true else {
                    self.playIdle()
                    self.status = "定位不稳定 · 已停止移动"
                    return
                }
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
                let native: Float = self.petKind.nativeSpeed(running: action == .run)
                self.playback?.speed = max(steering.error > 0.20 ? 0.25 : 0.10, motionSpeed / native)
                let step = steering.error > 0.70 ? 0 : min(remaining, motionSpeed * dt)
                self.mover.position += self.heading(steering.angle) * step
                remaining -= step
                last = now
            }
            guard let self, !Task.isCancelled else { return }
            if lookOnArrival {
                if let camera = self.view.session.currentFrame?.camera.transform {
                    let current = self.mover.position(relativeTo: nil)
                    let distance = simd_length(SIMD2<Float>(camera.columns.3.x - current.x, camera.columns.3.z - current.z))
                    if distance <= 1.0 {
                        await self.lookAtOwnerOnce(ensureStand: false)
                        return
                    }
                }
                self.playIdle()
                self.status = "附近有障碍或距离较远 · 狗狗停下了"
            } else {
                self.playIdle()
            }
        }
    }

    // Screen-relative joystick direction: pushing up follows the camera's
    // horizontal forward vector; the dog then senses from its own location.
    private func setJoystick(_ input: SIMD2<Float>) {
        guard placed else { return }
        let magnitude = simd_length(input)
        if magnitude < 0.12 {
            stopJoystick()
            return
        }
        cancelNavigation()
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
                let nativeSpeed: Float = self.petKind.nativeSpeed(running: running)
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
                    guard await self.show(action.rawValue, loop: true, speed: animationRate) else {
                        if Task.isCancelled { return }
                        self.stopJoystick(returnToIdle: false)
                        return
                    }
                    self.selected = action
                    lastCheck = 0
                    continue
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

    private func stopJoystick(returnToIdle: Bool = true) {
        joystickInput = SIMD2<Float>(repeating: 0)
        let wasActive = joystickTask != nil
        joystickTask?.cancel()
        joystickTask = nil
        if wasActive && returnToIdle && placed {
            if postureTask == nil && posture == .standing { playIdle() }
            else { scheduleInactivity() }
        }
    }


    func configurePetName(_ name: String) {
        guard LocalPetCommandParser.validName(name) else { return }
        profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func switchPet(_ kind: PetKind) {
        guard kind != petKind else { return }
        petKind = kind
        profile.availableActions = kind.availableActions
        cancelFetch()
        cancelCompanionTimer()
        companionOwnsCommand = false
        companionActivity = ""
        cancelNavigation()
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        restTask?.cancel()
        postureTask?.cancel()
        postureTask = nil
        postureSerial += 1
        posture = .standing
        selected = nil
        stopBark()
        if placed {
            showRestLoop()
            scheduleInactivity()
            status = kind == .spaniel ? "史宾格来了 · 走/跑/坐/吃/叫，摇杆和语音照常" : "金毛回来了 · 全部动作可用"
        } else {
            status = "已选\(kind.title) · 缓慢移动手机扫描地面，再轻点地面放置狗狗"
        }
    }

    // All external movement, button and voice commands enter here.
    func dispatch(_ intent: PetIntent) {
        guard placed else { return }
        guard let behavior = PetCommandRouter.resolve(intent, profile: profile) else {
            status = "该宠物暂不支持这个动作"
            return
        }
        if case .library = behavior, !petKind.supportsLibrary {
            status = "史宾格暂不支持动作库 · 它有走/跑/坐/吃/叫"; return
        }
        if case .library = behavior, !bankEnabled { status = "动作库已关闭"; return }
        // Manual commands always win. Ignore neutral joystick updates and release events.
        if case .joystick(let input) = behavior, simd_length(input) < 0.12 {
            stopJoystick()
            return
        }
        if case .joystickEnd = behavior {
            stopJoystick()
            return
        }
        cancelFetch()
        cancelCompanionTimer()
        companionOwnsCommand = false
        companionActivity = ""
        switch behavior {
        case .joystick, .joystickEnd: break // Ignore the dead zone and delayed release events.
        default: cancelNavigation()
        }
        switch behavior {
        case .play(let action): play(action)
        case .library(let action): playLibraryAction(action)
        case .joystick(let input): setJoystick(input)
        case .joystickEnd: stopJoystick()
        case .stop: stopCommand()
        case .sit: requestSit()
        case .stand: requestStand()
        case .lookAtOwner: requestLookAtOwner()
        case .come:
            guard let camera = view.session.currentFrame?.camera.transform.columns.3 else {
                stopCommand(message: "暂时无法定位你的位置")
                return
            }
            let owner = NavPoint(camera.x,camera.z)
            if navigationEnabled { requestNavigation(.owner(owner)) }
            else { requestClassic(owner, owner: true) }
        case .moveTo(let target):
            if !navigationEnabled {
                requestClassic(NavPoint(target.x,target.z), owner: false)
                return
            }
            guard abs(target.y - mover.position(relativeTo: nil).y) <= NavPolicy.floorTolerance else {
                stopCommand(message: "仅支持同一层已扫描地面")
                return
            }
            requestNavigation(.point(NavPoint(target.x,target.z)))
        case .vocalize(let sound):
            respondToOwner(sound)
        }
    }

    private func stopCommand(message: String? = nil) {
        cancelFetch()
        companionOwnsCommand = false
        companionActivity = ""
        cancelNavigation()
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        stopBark()
        mover.stopAllAnimations(recursive: false)
        commandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let pending = self.postureTask { await pending.value }
            guard !Task.isCancelled, self.placed else { return }
            self.showRestLoop()
            self.scheduleInactivity()
            if let message { self.status = message }
        }
    }

    private func requestSit() {
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        stopBark()
        commandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if let pending = self.postureTask { await pending.value }
            guard !Task.isCancelled, self.placed else { return }
            if self.posture == .lying { await self.changePosture("riseFromLie", to: .sitting) }
            if self.posture == .standing { await self.changePosture("sitDown", to: .sitting) }
            guard !Task.isCancelled, self.posture == .sitting else { return }
            self.showRestLoop()
            self.scheduleInactivity()
        }
    }

    // Only suppress a likely self-bark recognition during the dog's audio reply.
    // Ordinary movement commands and buttons are still accepted.
    func acceptVoice(_ intent: PetIntent) -> String {
        if CACurrentMediaTime() < barkEchoUntil {
            if intent == .attention || intent == .perform(.bark) { return "忽略自身叫声回音" }
        }
        guard placed else { return "未执行：尚未放置宠物" }
        guard let behavior = PetCommandRouter.resolve(intent, profile: profile) else { return "未执行：骨骼或物种不支持该动作" }
        if case .vocalize(let sound) = behavior, sound == .meow || sound == .chirp {
            return "未执行：该物种的声画资源尚未安装"
        }
        if case .library = behavior, !petKind.supportsLibrary { return "未执行：史宾格暂不支持动作库" }
        if case .library = behavior, !bankEnabled { return "未执行：动作库已关闭" }
        if case .come = behavior, navigationEnabled, !canNavigate {
            stopCommand(message: navigationHint)
            return navigationHint
        }
        if case .come = behavior, view.session.currentFrame == nil { return "未执行：暂时无法定位主人" }
        dispatch(intent)
        return "已下达：\(behavior.commandTitle)"
    }

    private func requestStand() {
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        stopBark()
        commandTask = Task { @MainActor [weak self] in
            guard let self, await self.ensureStanding(), !Task.isCancelled else { return }
            self.showRestLoop()
            self.status = "\(self.profile.name) 站起来了"
            self.scheduleInactivity()
        }
    }

    // Turn gradually toward the phone's current ground-projected position.
    // A real gait clip supplies a turning-in-place step, with no root teleport.
    private func faceOwner(toward target: NavPoint? = nil) async -> Bool {
        guard placed, view.session.currentFrame != nil else { return false }
        var last = CACurrentMediaTime()
        var gaitStarted = false
        for _ in 0..<135 {
            guard !Task.isCancelled, placed, let camera = view.session.currentFrame?.camera.transform else { return false }
            let now = CACurrentMediaTime()
            let current = mover.position(relativeTo: nil)
            let dx = (target?.x ?? camera.columns.3.x) - current.x
            let dz = (target?.y ?? camera.columns.3.z) - current.z
            if abs(dx) + abs(dz) < 0.08 { return true }
            let desired = atan2(dx, dz)
            let front = mover.orientation.act(SIMD3<Float>(0, 0, 1))
            let yaw = atan2(front.x, front.z)
            let difference = abs(atan2(sin(desired - yaw), cos(desired - yaw)))
            if difference < 0.035 { return true }
            if difference > 0.22 && !gaitStarted {
                guard await show("walk", loop: true, speed: 0.28) else { return false }
                gaitStarted = true
            }
            _ = steerToward(desired, dt: Float(min(max(now - last, 0.001), 0.05)))
            last = now
            try? await Task.sleep(nanoseconds: 16_666_667)
        }
        return !Task.isCancelled && placed
    }

    private func requestLookAtOwner() {
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        stopBark()
        commandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.lookAtOwnerOnce(ensureStand: true)
        }
    }

    private func lookAtOwnerOnce(ensureStand: Bool, arrival: TimeInterval? = nil) async {
        cancelInactivity()
        if ensureStand {
            guard await ensureStanding(), !Task.isCancelled else { return }
        }
        guard await faceOwner(), !Task.isCancelled else {
            if !Task.isCancelled && placed { playIdle(since: arrival) }
            return
        }
        // End the original gait before the standing-aligned silent head lift.
        guard await show("lookUp", loop: false) else { if Task.isCancelled { return }; playIdle(since: arrival); return }
        status = "\(profile.name) 正在看你"
        try? await Task.sleep(nanoseconds: 2_340_000_000)
        guard !Task.isCancelled else { return }
        playIdle(since: arrival)
    }

    private func respondToOwner(_ sound: PetVocalization) {
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        stopBark()
        commandTask = Task { @MainActor [weak self] in
            guard let self, await self.ensureStanding(), !Task.isCancelled, self.placed else { return }
            self.status = "\(self.profile.name) 听到了，转向你"
            guard await self.faceOwner(), !Task.isCancelled else { return }
            switch sound {
            case .bark:
                // The baked clip is aligned to standing idle, lifts the head, then has exactly two jaw pulses.
                guard await self.show("bark", loop: false) else { if Task.isCancelled { return }; self.playIdle(); return }
                self.status = "\(self.profile.name) 在回应你"
                self.barkEchoUntil = CACurrentMediaTime() + 2.2
                self.playBark()
                try? await Task.sleep(nanoseconds: 1_160_000_000)
            case .meow, .chirp:
                // The current app ships a dog only; never reuse a dog sound for another species.
                self.status = "该物种的声音资源尚未安装"
            case .silent:
                await self.lookAtOwnerOnce(ensureStand: false)
                return
            }
            guard !Task.isCancelled else { return }
            self.playIdle()
        }
    }

    // Lifecycle stop (not a user command) used when the AR view is removed.
    func suspendInteraction() {
        timing.pause()
        let wasBusy = fetching || navigationTicket.active || joystickTask != nil || selected != nil
        cancelFetch()
        companionSessionActive = false
        companionOwnsCommand = false
        companionActivity = ""
        cancelCompanionTimer()
        cancelNavigation()
        if wasBusy && placed && postureTask == nil { showRestLoop() }
        stopJoystick(returnToIdle: false)
        finishTask?.cancel()
        commandTask?.cancel()
        cancelInactivity()
        stopBark()
    }

    // Third-party animation bank uses RealityKit sampled joint transforms on the same
    // model entity. The native curated AR actions retain their locomotion and posture logic.
    private func playLibraryAction(_ action: PetLibraryAction) {
        stopJoystick(returnToIdle: false)
        cancelInactivity()
        finishTask?.cancel()
        commandTask?.cancel()
        stopBark()
        commandTask = Task { @MainActor [weak self] in
            guard let self, self.bankEnabled, !Task.isCancelled else { return }
            self.bankSerial &+= 1
            let serial = self.bankSerial
            self.bankPlaying = true
            defer { if self.bankSerial == serial { self.bankPlaying = false } }
            guard await self.ensureStanding(), !Task.isCancelled, self.bankEnabled else { return }
            do {
                let entity = try await self.load("idle")
                guard let rig = PetMotionBank.findRig(entity) else { throw PetMotionBank.MotionError.incompatible }
                let (animation, duration) = try await PetMotionBank.animation(action, on: rig)
                try Task.checkCancellation()
                self.restTask?.cancel()
                self.playback?.stop()
                self.currentModel?.removeFromParent()
                self.mover.addChild(entity)
                self.currentModel = entity
                self.selected = nil
                self.status = "第三方动作预览（原库无音频）：\(action.title)"
                self.playback = rig.playAnimation(animation, transitionDuration: 0.12, startsPaused: false)
                // Source previews are silent. The normal bark intent uses the calibrated
                // species audio and synchronized jaw clip, not an unmatched audio overlay.
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, duration) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self.playIdle()
            } catch {
                guard !Task.isCancelled else { return }
                self.playIdle()
                self.status = error.localizedDescription
            }
        }
    }

    private func play(_ action: PetAction) {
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
                guard await self.show(clip, loop: false) else { return }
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
                if !Task.isCancelled { self.scheduleInactivity() }
                return
            }
            guard await self.ensureStanding(), !Task.isCancelled else { return }
            if action == .spin { await self.performSpin() }
            else { await self.performStandingAction(action) }
        }
    }

    private func performSpin() async {
        // Use the actual walk gait and curve the dog's ground path; body yaw changes on every frame.
        guard await show("walk", loop: true, speed: 0.55) else { return }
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

    private func performStandingAction(_ action: PetAction) async {
        stopBark()
        mover.stopAllAnimations(recursive: false)
        if action == .bark {
            // Audio and the authored head/jaw clip start in the same action.
            guard await show("bark", loop: false) else { if !Task.isCancelled { playIdle() }; return }
            playBark()
        } else {
            guard await show(action.rawValue, loop: false) else { return }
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
        restTask?.cancel()
        readMouth = nil
        cancelFetch()
        companionOwnsCommand = false
        companionActivity = ""
        previousChoice = nil
        cancelCompanionTimer()
        cancelNavigation()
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

extension PetScene {
    func trimModelCache() {
        models = models.filter { $0.value === currentModel }
        cacheOrder.removeAll { models[$0] == nil }
        readMouth = nil
        PetMotionBank.clearCache()
        lookController.discardUnusedMaterials()
    }

    // Enable reconstruction physics only while a ball can actually collide.
    private func setBallPhysics(_ enabled: Bool) {
        workload.physics = enabled && hasSceneMesh
        if enabled && hasSceneMesh { view.environment.sceneUnderstanding.options.insert(.physics) }
        else { view.environment.sceneUnderstanding.options.remove(.physics) }
    }

    private func freezeBall(_ ball: ModelEntity) {
        ball.physicsMotion = nil
        ball.physicsBody = nil
        ball.collision = nil
        setBallPhysics(false)
    }

    private func settleReturnedBall(_ ball: ModelEntity, ground: Float) {
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self, weak ball] in
            var settle = FetchSettle()
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 70_000_000)
                guard !Task.isCancelled, let self, let ball, self.toyBall === ball else { return }
                if settle.observe(ball.position(relativeTo: nil), ground: ground) {
                    self.freezeBall(ball)
                    return
                }
            }
            guard !Task.isCancelled, let ball, let self, self.toyBall === ball else { return }
            self.freezeBall(ball)
            ball.removeFromParent()
            self.toyBall = nil
        }
    }

    private func cancelFetch() {
        guard fetching || toyBall != nil else { return }
        fetchGeneration &+= 1
        if fetching {
            commandTask?.cancel()
            cancelNavigation()
        }
        settleTask?.cancel()
        settleTask = nil
        carryTask?.cancel()
        carryTask = nil
        fetching = false
        toyBall?.removeFromParent()
        toyBall = nil
        setBallPhysics(false)
    }

    func setFetchEnabled(_ enabled: Bool) {
        guard !enabled || ballAvailable else { return }
        options.fetch = enabled
        if !enabled {
            if fetching { stopCommand() } else { cancelFetch() }
        }
    }

    // Native physics against the actual LiDAR reconstruction.
    func throwBall(horizontal: CGFloat = 0, upward: CGFloat = 0) {
        guard fetchEnabled, ballAvailable else { return }
        guard #available(iOS 26.0, *), placed, companionSessionActive, hasNavigationHardware,
              let frame = view.session.currentFrame, ownerLocation(at: CACurrentMediaTime()) != nil,
              let anchor, profile.species == .dog,
              PetCommandRouter.resolve(.library(.fetch), profile: profile) != nil else {
            status = "捡球需要 iOS 26、LiDAR 与已扫描地面"
            return
        }
        cancelFetch()
        cancelNavigation()
        cancelInactivity()
        stopJoystick(returnToIdle: false)
        commandTask?.cancel()
        finishTask?.cancel()
        stopBark()
        companionOwnsCommand = false
        companionActivity = ""
        let ground = mover.position(relativeTo: nil).y
        let camera = frame.camera.transform
        let f = SIMD3<Float>(-camera.columns.2.x, 0, -camera.columns.2.z)
        guard simd_length(f) > 0.08 else {
            status = "请稍微抬起手机，瞄向前方"
            scheduleInactivity()
            return
        }
        let forward = simd_normalize(f)
        let right = SIMD3<Float>(-forward.z, 0, forward.x)
        let launch = FetchPolicy.launch(horizontal: Float(horizontal), upward: Float(upward))
        let direction = simd_normalize(forward + right * launch.side)
        let cameraPoint = SIMD3<Float>(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        var origin = cameraPoint + direction * 0.42
        origin.y = max(ground + 0.40, min(ground + 1.45, cameraPoint.y - 0.18))
        let sphere = MeshResource.generateSphere(radius: FetchPolicy.radius)
        let ball = ModelEntity(mesh: sphere, materials: [SimpleMaterial(color: .systemOrange, roughness: 0.45, isMetallic: false)])
        let shape = ShapeResource.generateSphere(radius: FetchPolicy.radius)
        ball.collision = CollisionComponent(shapes: [shape])
        let material = PhysicsMaterialResource.generate(friction: 0.60, restitution: 0.52)
        var body = PhysicsBodyComponent(massProperties: PhysicsMassProperties(shape: shape, mass: 0.06), material: material, mode: .dynamic)
        body.linearDamping = 0.45
        body.angularDamping = 0.75
        let ballBody = body
        ball.physicsBody = ballBody
        workload.throwsCount += 1
        setBallPhysics(true)
        anchor.addChild(ball)
        ball.setPosition(origin, relativeTo: nil)
        ball.physicsMotion = PhysicsMotionComponent(linearVelocity: direction * launch.speed + SIMD3<Float>(0, launch.up, 0))
        toyBall = ball
        fetching = true
        let generation = fetchGeneration
        let id = navigationTicket.begin()
        status = "球已抛出 · 等它停下来"
        commandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var delivered = false
            defer {
                if self.fetchGeneration == generation {
                    self.carryTask?.cancel()
                    self.carryTask = nil
                    self.fetching = false
                    self.navigationTicket.cancel()
                    self.scanResponse = nil
                    if !delivered {
                    self.setBallPhysics(false)
                        self.toyBall?.removeFromParent()
                        self.toyBall = nil
                    }
                    if !Task.isCancelled && self.placed {
                        let message = self.status
                        self.playIdle()
                        self.status = message
                    }
                }
            }
            guard await self.ensureStanding(), !Task.isCancelled else { return }
            self.showRestLoop()
            guard let landed = await self.waitForBall(ball, ground: ground, origin: origin),
                  !Task.isCancelled, self.navigationTicket.accepts(id),
                  let snapshot = self.navigationSnapshot(ground) else {
                if !Task.isCancelled { self.status = "球未在已扫描地面稳定停下 · 请重新抛球" }
                return
            }
            self.freezeBall(ball)
            let position = self.mover.position(relativeTo: nil)
            let ballPoint = NavPoint(landed.x, landed.z)
            let started = CACurrentMediaTime()
            let pickup = await self.mapper.fetchDestination(snapshot, from: NavPoint(position.x,position.z), ball: ballPoint)
            guard !Task.isCancelled, self.navigationTicket.accepts(id) else { return }
            self.workload.fetchMS = (CACurrentMediaTime() - started) * 1000
            guard let stance = pickup else {
                if !Task.isCancelled { self.status = "球的位置不可达 · 请换个方向抛球" }
                return
            }
            self.status = "去找球"
            guard await self.follow(.point(stance), id: id) != nil,
                  !Task.isCancelled, self.navigationTicket.accepts(id),
                  await self.faceOwner(toward: ballPoint) else { return }
            guard await self.pickUpBall(ball), !Task.isCancelled else {
                if !Task.isCancelled { self.status = "嘴部没有碰到球 · 请重新抛球" }
                return
            }
            self.startCarrying(ball)
            guard let currentOwner = self.ownerLocation(at: CACurrentMediaTime()) else { return }
            self.status = "叼球回到主人身边"
            self.scanResponse = nil
            guard await self.follow(.owner(currentOwner), id: id) != nil,
                  !Task.isCancelled, self.navigationTicket.accepts(id),
                  await self.faceOwner() else { return }
            self.carryTask?.cancel()
            self.carryTask = nil
            self.setBallPhysics(true)
            ball.collision = CollisionComponent(shapes: [shape])
            ball.physicsBody = ballBody
            ball.physicsMotion = PhysicsMotionComponent()
            self.settleReturnedBall(ball, ground: ground)
            delivered = true
            self.status = "\(self.profile.name) 把球带回来啦"
        }
    }

    private func waitForBall(_ ball: ModelEntity, ground: Float, origin: SIMD3<Float>) async -> SIMD3<Float>? {
        var settle = FetchSettle()
        for _ in 0..<160 {
            try? await Task.sleep(nanoseconds: 70_000_000)
            guard !Task.isCancelled, fetching, placed, ownerLocation(at: CACurrentMediaTime()) != nil else { return nil }
            let center = ball.position(relativeTo: nil)
            guard center.y >= ground - 0.18, simd_distance(center, origin) <= 4.5 else { return nil }
            if settle.observe(center, ground: ground) { return center }
        }
        return nil
    }

    // Resolve the two skeletal pins once per active model. Per-frame work is
    // limited to reading their current positions and updating the ball.
    private func liveMouth() -> SIMD3<Float>? {
        guard #available(iOS 26.0, *), let model = currentModel else { return nil }
        if mouthModel === model, let readMouth { return readMouth() }
        guard let rig = PetMotionBank.findRig(model) else { return nil }
        let names = rig.jointNames
        guard let jawName = names.first(where: { $0.split(separator: "/").last == "jaw" }),
              let headName = names.first(where: { $0.split(separator: "/").last == "head" }) else { return nil }
        let jaw = rig.pins["arpet-jaw"] ?? rig.pins.set(named: "arpet-jaw", skeletalJointName: jawName)
        let head = rig.pins["arpet-head"] ?? rig.pins.set(named: "arpet-head", skeletalJointName: headName)
        mouthModel = model
        readMouth = {
            guard let p = jaw.position(relativeTo: nil), let h = head.position(relativeTo: nil) else { return nil }
            let direction = p - h
            return simd_length(direction) > 0.005 ? p + simd_normalize(direction) * 0.055 : p
        }
        return readMouth?()
    }

    private func pickUpBall(_ ball: ModelEntity) async -> Bool {
        if petKind == .spaniel {
            // No motion-bank fetch clip on the spaniel rig; it dips its head
            // with the eat performance and carries the ball the same way.
            guard await show("eat", loop: false) else { return false }
            selected = nil
            status = "正在叼球"
            var held = false
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < PetAction.eat.duration {
                guard !Task.isCancelled, fetching, placed else { return false }
                if let mouth = liveMouth() {
                    if !held, simd_distance(mouth, ball.position(relativeTo: nil)) <= FetchPolicy.contactDistance {
                        held = true
                        ball.physicsBody = nil
                        ball.physicsMotion = nil
                        ball.collision = nil
                    }
                    if held { ball.setPosition(mouth, relativeTo: nil) }
                }
                try? await Task.sleep(nanoseconds: 16_666_667)
            }
            return held
        }
        do {
            let entity = try await load("idle")
            guard let rig = PetMotionBank.findRig(entity) else { return false }
            let (animation, duration) = try await PetMotionBank.animation(.fetch, on: rig)
            try Task.checkCancellation()
            restTask?.cancel()
            playback?.stop()
            currentModel?.removeFromParent()
            mover.addChild(entity)
            currentModel = entity
            playback = rig.playAnimation(animation, transitionDuration: 0.12, startsPaused: false)
            selected = nil
            status = "正在叼球"
            var held = false
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < duration {
                guard !Task.isCancelled, fetching, placed else { return false }
                if let mouth = liveMouth() {
                    if !held, simd_distance(mouth, ball.position(relativeTo: nil)) <= FetchPolicy.contactDistance {
                        held = true
                        ball.physicsBody = nil
                        ball.physicsMotion = nil
                        ball.collision = nil
                    }
                    if held { ball.setPosition(mouth, relativeTo: nil) }
                }
                try? await Task.sleep(nanoseconds: 16_666_667)
            }
            return held
        } catch {
            return false
        }
    }

    private func startCarrying(_ ball: ModelEntity) {
        carryTask?.cancel()
        carryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.fetching, self.placed {
                if let mouth = self.liveMouth() { ball.setPosition(mouth, relativeTo: nil) }
                try? await Task.sleep(nanoseconds: 16_666_667)
            }
        }
    }

    func setCompanionEnabled(_ enabled: Bool) {
        guard enabled != companionEnabled else { return }
        options.companion = enabled
        if enabled {
            if inactivityTask != nil { scheduleCompanion() }
        } else {
            cancelCompanionTimer()
            if companionOwnsCommand { stopCommand() }
            companionOwnsCommand = false
            companionActivity = ""
        }
    }

    func setCompanionSessionActive(_ active: Bool) {
        companionSessionActive = active
        if active {
            if inactivityTask != nil { scheduleCompanion() }
            else if placed, selected == nil, joystickTask == nil, !navigationTicket.active {
                scheduleInactivity()
            }
        } else {
            cancelCompanionTimer()
            if companionOwnsCommand || fetching { stopCommand() }
        }
    }

    private func cancelCompanionTimer() {
        companionTimer?.cancel()
        companionTimer = nil
    }

    private func scheduleCompanion() {
        cancelCompanionTimer()
        guard companionEnabled, companionSessionActive, placed, joystickTask == nil else { return }
        let delay = CompanionPolicy.delay(after: previousChoice, random: Double.random(in: 0..<1))
        companionTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.companionEnabled, self.companionSessionActive,
                  self.placed, self.inactivityTask != nil, self.joystickTask == nil else { return }
            if self.navigationTicket.active || self.postureTask != nil {
                self.scheduleCompanion()
                return
            }
            await self.chooseCompanionBehavior()
        }
    }

    private func chooseCompanionBehavior() async {
        let started = CACurrentMediaTime()
        guard let owner = ownerLocation(at: CACurrentMediaTime()) else {
            scheduleCompanion()
            return
        }
        let position = mover.position(relativeTo: nil)
        guard abs(position.x) < 10000, abs(position.y) < 10000, abs(position.z) < 10000 else {
            scheduleCompanion()
            return
        }
        let dog = NavPoint(position.x, position.z)
        let intents = CompanionPolicy.choices(profile: profile, nearOwner: navDistance(owner, dog) < 1.1,
                                             canNavigate: canNavigate, previous: previousChoice)
        guard let choice = intents.randomElement() else { scheduleCompanion(); return }
        var intent: PetIntent?
        switch choice {
        case .explore:
            if let frame = navigationSnapshot(position.y),
               let target = await mapper.companionDestination(frame, from: dog, owner: owner),
               !Task.isCancelled, CACurrentMediaTime() - frame.timestamp < 0.65 {
                intent = .moveTo(SIMD3<Float>(target.x, position.y, target.y))
            }
        case .approach: intent = .come
        case .observe: intent = .lookAtOwner
        case .sit: intent = .sit
        case .rest: intent = .perform(.lieDown)
        case .groom(let action): intent = .perform(action)
        }
        guard !Task.isCancelled, companionEnabled, companionSessionActive, placed,
              inactivityTask != nil, joystickTask == nil, !navigationTicket.active else { return }
        workload.decisions += 1
        workload.decisionMS = (CACurrentMediaTime() - started) * 1000
        companionTimer = nil
        guard let intent, PetCommandRouter.resolve(intent, profile: profile) != nil else {
            scheduleCompanion()
            return
        }
        previousChoice = choice
        dispatch(intent)
        companionOwnsCommand = true
        companionActivity = choice.title
    }
}


extension PetScene {
    var cachedModels: Int { models.count }
    var obstacleCells: Int { navigationOverlay?.review.grid.solid.count ?? 0 }
    var hasNavigationHardware: Bool { NavPolicy.available(mesh: hasSceneMesh,depth: hasNavigationDepth) }
    var ballAvailable: Bool {
        if #available(iOS 26, *) { return hasNavigationHardware && bankEnabled }
        return false
    }
    var ballRequirement: String {
        if !bankEnabled { return "请先取消暂停动作库" }
        return "需要 iOS 26 和 LiDAR"
    }
    private var navigationHint: String {
        "智能绕障需要 LiDAR 和场景深度 · 关闭后可使用普通行走"
    }

    private func configureNavigation(_ config: ARWorldTrackingConfiguration) {
        guard hasSceneMesh else { return }
        config.sceneReconstruction = options.needsDepth && ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
            ? .meshWithClassification : .mesh
        if options.needsDepth && hasNavigationHardware { config.frameSemantics.insert(.sceneDepth) }
        else { config.frameSemantics.remove(.sceneDepth) }
    }

    func setNavigationEnabled(_ enabled: Bool) {
        guard enabled != navigationEnabled else { return }
        if !enabled {
            cancelCompanionTimer()
            if !fetching {
                if navigationTicket.active { stopCommand(message: "已切换到 8 号普通行走") }
                else { cancelNavigation() }
            }
        }
        var next = options
        next.navigation = enabled
        if !enabled { next.debug = false }
        options = next
        if !enabled && inactivityTask != nil { scheduleCompanion() }
    }

    func setBankPaused(_ paused: Bool) {
        guard paused != options.pauseBank else { return }
        if paused {
            if bankPlaying || fetching { stopCommand(message: "已暂停动作库") }
            else { cancelFetch() }
            PetMotionBank.clearCache()
        }
        var next = options
        next.pauseBank = paused
        if paused { next.fetch = false }
        options = next
    }

    func disableExtras() {
        let moving = companionOwnsCommand || fetching || navigationTicket.active
        cancelCompanionTimer()
        if moving { stopCommand(message: "已恢复 8 号经典模式") }
        else { cancelFetch(); cancelNavigation() }
        companionActivity = ""
        companionOwnsCommand = false
        options = ComparisonOptions()
        restartTiming()
    }
}

private extension PetScene {
    var canNavigate: Bool {
        navigationEnabled && hasNavigationHardware
    }

    func cancelNavigation() {
        if navigationTicket.active { commandTask?.cancel() }
        navigationTicket.cancel()
        scanResponse = nil
        if navigationOverlay != nil { navigationOverlay = nil }
    }

    func requestNavigation(_ destination: NavGoal) {
        guard canNavigate else {
            stopCommand(message: navigationHint)
            return
        }
        stopJoystick(returnToIdle: false)
        commandTask?.cancel()
        finishTask?.cancel()
        cancelInactivity()
        stopBark()
        mover.stopAllAnimations(recursive: false)
        let id = navigationTicket.begin()
        commandTask = Task { @MainActor [weak self] in
            guard let self, self.navigationTicket.accepts(id) else { return }
            defer {
                if self.navigationTicket.accepts(id) {
                    self.navigationTicket.cancel()
                    self.scanResponse = nil
                }
            }
            guard await self.ensureStanding(), !Task.isCancelled, self.navigationTicket.accepts(id) else { return }
            self.showRestLoop()
            self.status = "正在检查已扫描地面…"
            let arrival = await self.follow(destination, id: id, allowUnknown: true)
            guard !Task.isCancelled, self.navigationTicket.accepts(id), self.placed else { return }
            if let arrival, destination.isOwner {
                self.selected = nil
                await self.lookAtOwnerOnce(ensureStand: false, arrival: arrival)
            } else {
                let message = self.status
                self.playIdle(since: arrival)
                if arrival == nil { self.status = message }
            }
        }
    }

    // Keep the camera frame reference confined to synchronous helpers.
    func ownerLocation(at now: TimeInterval) -> NavPoint? {
        guard let frame = view.session.currentFrame, case .normal = frame.camera.trackingState,
              now - frame.timestamp < 0.35, anchor?.isAnchored == true else { return nil }
        let p = frame.camera.transform.columns.3
        guard abs(p.x) < 10000, abs(p.z) < 10000 else { return nil }
        return NavPoint(p.x,p.z)
    }

    func navigationSnapshot(_ ground: Float, allowUnknown: Bool = false) -> NavSnapshot? {
        guard let frame = view.session.currentFrame else { return nil }
        return NavSnapshot(frame,ground: ground,allowUnknown: allowUnknown)
    }

    func publishNavigation(_ review: NavReview, dog: NavPoint, goal: NavGoal,
                           path: [NavPoint], reason: String) {
        if navigationDebug {
            navigationOverlay = NavDebug(review: review,dog: dog,goal: goal,path: path,reason: reason)
        }
    }

    // One outstanding review at a time. Only the worker sees AR geometry or
    // performs a search. We stop translating while a replacement route is pending.
    func follow(_ destination: NavGoal, id: UInt64, allowUnknown: Bool = false) async -> TimeInterval? {
        let ground = mover.position(relativeTo: nil).y
        var goal = destination
        var path = [NavPoint]()
        var optimistic = false
        var review: NavReview?
        var pending: Task<Void,Never>?
        defer { pending?.cancel() }
        var gait = NavStride()
        var walking = false
        var reason = goal.isOwner ? "语音召回" : "地面点击"
        var last = CACurrentMediaTime()
        var nextScan = last
        var lastProgress = last
        var replans = [TimeInterval]()
        let scanHint = "地面或深度数据不足 · 请慢慢扫描路线"
        while !Task.isCancelled && navigationTicket.accepts(id) && placed {
            let now = CACurrentMediaTime()
            let dt = Float(min(0.05,max(0,now - last)))
            last = now
            guard let owner = ownerLocation(at: now) else {
                status = "定位不稳定 · 已停止寻路"
                return nil
            }
            let position = mover.position(relativeTo: nil)
            let dog = NavPoint(position.x,position.z)
            guard abs(position.y - ground) <= NavPolicy.floorTolerance else {
                status = "地面高度发生变化 · 请重新扫描"
                return nil
            }
            if case .ready(let update) = scanResponse {
                scanResponse = nil
                pending = nil
                guard let update, now - update.time <= 0.5 else { status = scanHint; return nil }
                review = update
                let ownerMoved = goal.isOwner && (navDistance(owner,goal.position) > 0.24 ||
                    (update.valid && !update.grid.canGreet(path.last ?? dog,owner)))
                if goal.isOwner && (ownerMoved || path.isEmpty) { goal = .owner(owner) }
                if path.isEmpty || !update.valid || ownerMoved || optimistic {
                    let wasOptimistic = optimistic
                    if !path.isEmpty && !wasOptimistic {
                        reason = ownerMoved ? "主人位置变化" : "新障碍或地面缺失"
                        replans.removeAll { now - $0 > 3 }
                        replans.append(now)
                        if replans.count > 6 {
                            status = "路线持续变化 · 请重新扫描后再试"
                            publishNavigation(update,dog: dog,goal: goal,path: [],reason: status)
                            return nil
                        }
                    }
                    let planStart = CACurrentMediaTime()
                    let result = await mapper.plan(update.grid,from: dog,to: goal)
                    guard !Task.isCancelled, navigationTicket.accepts(id), placed else { return nil }
                    workload.planMS = (CACurrentMediaTime() - planStart) * 1000
                    workload.plans += 1
                    if let result {
                        optimistic = false
                        gait = NavStride()
                        if walking { playback?.speed = 0 }
                        path = Array(result.dropFirst())
                        status = path.count > 1 ? "正在绕开障碍" : (goal.isOwner ? "正在向你走来" : "正在走向目标")
                    } else if allowUnknown, let waypoint = update.grid.unknownWaypoint(from: dog,to: goal) {
                        // Do not restart the gait on each scan while in unknown space.
                        // Every subsequent survey tries the strict planner again.
                        optimistic = true
                        if !wasOptimistic {
                            gait = NavStride()
                            if walking { playback?.speed = 0 }
                        }
                        path = [waypoint]
                        status = "未扫描区域 · 正在朝目标移动"
                    } else {
                        status = update.grid.free.contains(NavCell(dog))
                            ? "目标不可达 · 请补扫路线或换个位置"
                            : "附近有已识别障碍 · 狗狗停下了"
                        publishNavigation(update,dog: dog,goal: goal,path: [],reason: reason + " · 不可达")
                        return nil
                    }
                    last = CACurrentMediaTime()
                    publishNavigation(update,dog: dog,goal: goal,path: path,reason: reason)
                    // Re-read tracking, position, and map age after the suspension.
                    continue
                }
                publishNavigation(update,dog: dog,goal: goal,path: path,reason: reason)
            }
            if pending == nil && now >= nextScan {
                guard let frame = navigationSnapshot(ground, allowUnknown: allowUnknown) else { status = scanHint; return nil }
                let remaining = path, target = goal, debug = navigationDebug
                nextScan = now + 0.15
                pending = Task { @MainActor [weak self, mapper] in
                    let scanStart = CACurrentMediaTime()
                    let result = await mapper.review(frame,from: dog,via: remaining,to: target,debug: debug,allowUnknown: allowUnknown)
                    guard let self, !Task.isCancelled, self.navigationTicket.accepts(id) else { return }
                    self.workload.scanMS = (CACurrentMediaTime() - scanStart) * 1000
                    self.workload.cells = result?.grid.free.count ?? 0
                    self.scanResponse = .ready(result)
                }
            }
            guard now - lastProgress < 3.5 else {
                status = "前方无法继续 · 已停止寻路"
                return nil
            }
            if let map = review {
                let age = now - map.time
                guard age < 0.65 else { status = scanHint; return nil }
                guard let point = path.first else { status = "未找到可用路径"; return nil }
                let distance = navDistance(dog,point)
                let ownerChanged = goal.isOwner && (navDistance(owner,goal.position) > 0.24 ||
                    (!optimistic && path.count == 1 && distance < 0.15 && !map.grid.canGreet(point,owner)))
                if age > 0.28 || ownerChanged {
                    gait = NavStride()
                    if walking { playback?.speed = 0 }
                } else if distance < 0.0005 {
                    if path.count == 1 {
                        publishNavigation(map,dog: dog,goal: goal,path: [],reason: reason + " · 已到达")
                        return now
                    }
                    path.removeFirst()
                } else {
                    if !walking {
                        guard await show("walk",loop: true,speed: 0.28) else { return nil }
                        walking = true
                        selected = .walk
                        last = CACurrentMediaTime()
                        continue
                    }
                    let delta = point - dog
                    let steering = steerToward(atan2(delta.x,delta.y),dt: dt)
                    let speed = PetAction.walk.speed
                    let step = gait.step(remaining: distance,yawError: steering.error,delta: dt,cruise: speed)
                    playback?.speed = max(steering.error >= 0.12 ? 0.28 : 0.08,gait.speed / speed)
                    let decision = navigationTicket.advance(id,on: map.grid,age: age,tracking: anchor?.isAnchored == true,
                                                            from: dog,toward: point,length: step,allowUnknown: optimistic)
                    switch decision {
                    case .stop:
                        status = "脚下通路已失效 · 狗狗停下了"
                        return nil
                    case .wait: break
                    case .move(let next):
                        mover.setPosition(SIMD3<Float>(next.x,position.y,next.y),relativeTo: nil)
                        lastProgress = now
                        // Reaching a known walkable cell triggers a prompt smart-route review.
                        if optimistic && !map.grid.free.contains(NavCell(dog)) && map.grid.free.contains(NavCell(next)) {
                            nextScan = now
                        }
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 16_666_667)
        }
        return nil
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
    @StateObject private var voice = PetVoiceController()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("arpet.petName") private var petName = "豆豆"
    @AppStorage("arpet.speechLocale") private var speechLocale = "zh-CN"
    @AppStorage("arpet.voiceAutoEnabled") private var voiceAutoEnabled = true
    @State private var showPerformance = false
    @State private var showCredits = false
    @State private var showPetSettings = false
    @State private var editedName = ""
    @State private var editedLocale = "zh-CN"
    private func startVoiceIfNeeded() {
        guard voiceAutoEnabled, pet.placed, scenePhase == .active,
              !showPetSettings, !showCredits, !voice.active, !voice.starting else { return }
        pet.configurePetName(petName)
        voice.start(name: petName, locale: Locale(identifier: speechLocale)) { intent in
            return pet.acceptVoice(intent)
        }
    }
    private func voiceTraceRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).foregroundStyle(.white.opacity(0.7)).frame(width: 54, alignment: .leading)
            Text(value).foregroundStyle(.white).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    var body: some View {
        GeometryReader { geometry in
        ZStack(alignment: .top) {
            ARCameraView(pet: pet).ignoresSafeArea()
            VStack(spacing: 12) {

                HStack(spacing: 7) {
                    Text(pet.status)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Menu {
                        ForEach(PetKind.allCases) { kind in
                            Button {
                                pet.switchPet(kind)
                            } label: {
                                if pet.petKind == kind { Label(kind.title, systemImage: "checkmark") }
                                else { Text(kind.title) }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "dog.fill")
                            Text(pet.petKind.title)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换金毛或史宾格")
                    if pet.placed {
                        Button {
                            pet.setLookPreset(pet.lookPreset == .original ? .optimized : .original)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "sparkles")
                                Text(pet.lookPreset.title)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("切换原始与优化材质")
                        Menu {
                            ForEach(PetLookPreset.allCases) { preset in
                                Button {
                                    pet.setLookPreset(preset)
                                } label: {
                                    if pet.lookPreset == preset { Label(preset.title, systemImage: "checkmark") }
                                    else { Text(preset.title) }
                                }
                            }
                            Text(pet.lookStatus)
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption.weight(.semibold))
                                .padding(7)
                        }
                        .accessibilityLabel("逐项比较毛发材质")
                    }
                }
                .padding(10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal)
                if pet.placed {
                    if pet.companionEnabled || (pet.fetchEnabled && pet.ballAvailable) {
                    HStack(spacing: 8) {
                    if pet.companionEnabled {
                    Button {
                        pet.setCompanionEnabled(!pet.companionEnabled)
                    } label: {
                        Label(pet.companionActivity.isEmpty ? (pet.companionEnabled ? "自主陪伴 · 开" : "自主陪伴 · 关") : pet.companionActivity,
                              systemImage: pet.companionEnabled ? "heart.fill" : "heart")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(pet.companionEnabled ? .yellow : .white)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .accessibilityLabel(pet.companionEnabled ? "关闭自主陪伴" : "开启自主陪伴")
                    }
                    if pet.fetchEnabled && pet.ballAvailable {
                    HStack(spacing: 8) {
                        Text(pet.fetching ? "捡球中…" : "滑动抛球")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Image(systemName: "tennisball.fill").foregroundStyle(.orange)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .contentShape(Capsule())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                        pet.throwBall(horizontal: value.translation.width, upward: -value.translation.height)
                    })
                    .accessibilityLabel("抛球捡球")
                    .accessibilityHint("点击抛球，滑动改变方向和力度")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { pet.throwBall() }
                    }
                    }
                    .padding(.horizontal, 12)
                    .frame(width: geometry.size.width)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Label(voice.status, systemImage: voice.active ? "waveform" : "mic.slash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(voice.active ? .green : .white)
                        Group {
                            voiceTraceRow("语音转写", voice.transcript.isEmpty ? "等你说话…" : voice.transcript)
                            voiceTraceRow("识别指令", voice.recognizedCommand)
                            voiceTraceRow("对应动作", voice.routedCommand)
                        }
                        .font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal)
                    .allowsHitTesting(false)
                }
                Spacer()
                HStack {
                    Spacer(minLength: 0)
                    ScrollView(showsIndicators: false) {
                    VStack(spacing: 9) {
                    if pet.bankEnabled && pet.petKind.supportsLibrary {
                        Menu {
                            Section("完整犬科动作库 · 20 个原始动作") {
                                ForEach(PetLibraryAction.allCases) { action in
                                    Button(action.title) { pet.dispatch(.library(action)) }
                                }
                            }
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "square.grid.2x2.fill").font(.system(size: 19, weight: .semibold))
                                Text("动作库").font(.caption2.weight(.medium))
                            }
                            .frame(width: 55, height: 55)
                            .foregroundStyle(.white)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                        }
                        .disabled(!pet.placed)
                    }
                        if pet.petKind == .spaniel {
                            ForEach([PetAction.walk, .run, .eat, .bark]) { action in
                                Button { pet.dispatch(.perform(action)) } label: {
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
                            Button { pet.dispatch(.sit) } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: "figure.seated.side")
                                        .font(.system(size: 19, weight: .semibold))
                                    Text("坐下").font(.caption2.weight(.medium))
                                }
                                .frame(width: 55, height: 55)
                                .foregroundStyle(.white)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 20)
                                        .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(!pet.placed)
                            .opacity(pet.placed ? 1 : 0.45)
                        } else {
                        ForEach([PetAction.jump, .paw, .lieDown, .roll, .scratchEar, .shakeOff, .playBow]) { action in
                            Button { pet.dispatch(.perform(action)) } label: {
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
                    }
                    }
                    .frame(width: 67, height: min(365, max(120, geometry.size.height * 0.40)))
                    .padding(.trailing, 12)
                }
                Spacer(minLength: 0)
                DirectionJoystick(enabled: pet.placed, onMove: { pet.dispatch(.joystick($0)) }, onEnd: { pet.dispatch(.joystickEnd) })
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 53)
            .padding(.bottom, 15)
            .frame(width: geometry.size.width, height: geometry.size.height)
                HStack(spacing: 8) {
                    Button {
                        voice.stop()
                        editedName = petName
                        editedLocale = speechLocale
                        showPetSettings = true
                    } label: {
                        HStack(spacing: 5) {
                            Text(petName).font(.headline.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "pencil").font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                    }
                    .accessibilityLabel("设置宠物名字和语音语言")
                    Spacer(minLength: 4)
                    Button {
                        if voice.active || voice.starting {
                            voiceAutoEnabled = false
                            voice.stop()
                        } else {
                            voiceAutoEnabled = true
                            startVoiceIfNeeded()
                        }
                    } label: {
                        Image(systemName: voice.active || voice.starting ? "mic.fill" : "mic.slash")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(voice.active ? .green : .white)
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .disabled(!pet.placed)
                    .opacity(pet.placed ? 1 : 0.45)
                    .accessibilityLabel(voice.active || voice.starting ? "停止语音监听" : "开启本地语音指令")
                    Button { showCredits = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("素材鸣谢")
                Button { showPerformance = true } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("功能与性能设置")
                .layoutPriority(2)
                    Button(action: pet.reset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("重新放置")
                    .layoutPriority(2)
                }
                .padding(.horizontal, 18)
                .frame(width: geometry.size.width, alignment: .center)
                .padding(.top, 5)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .sheet(isPresented: $showPerformance) {
            PetPerformanceView(pet: pet)
                .presentationDetents([.height(580), .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPetSettings) {
            NavigationStack {
                Form {
                    Section("宠物种类") {
                        Picker("种类", selection: Binding(get: { pet.petKind }, set: { pet.switchPet($0) })) {
                            ForEach(PetKind.allCases) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        Text("金毛有完整动作库和经典动作；史宾格有走、跑、坐、吃、叫，摇杆、语音、导航和陪伴照常。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("宠物名字") {
                        TextField("名字", text: $editedName)
                            .textInputAutocapitalization(.never)
                        if !LocalPetCommandParser.validName(editedName) {
                            Text("请使用非空且不同于动作指令的名字（最多24字符）。")
                                .font(.caption).foregroundStyle(.red)
                        }
                    }
                    Section("渲染对比") {
                        Picker("材质", selection: Binding(get: { pet.lookPreset }, set: { pet.setLookPreset($0) })) {
                            ForEach(PetLookPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        HStack {
                            Text("环境光补偿")
                            Spacer()
                            Text(String(format: "%+.2f EV", pet.lightingCompensation))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(get: { pet.lightingCompensation }, set: { pet.setLightingCompensation($0) }), in: -0.5...0.5, step: 0.05)
                        Toggle("接地阴影", isOn: Binding(get: { pet.groundingShadows }, set: { pet.setGroundingShadows($0) }))
                        Button("恢复原生光照与阴影") {
                            pet.setLightingCompensation(0)
                            pet.setGroundingShadows(true)
                        }
                        Text("在相同角度和姿态切换原始、哑光、柔化法线或优化。保留原始网格和骨骼；色温由苹果 AR 自动匹配。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("语音指令语言") {
                        Picker("语言", selection: $editedLocale) {
                            Text("普通话（简体中文）").tag("zh-CN")
                            Text("English (US)").tag("en-US")
                        }
                        Text("默认在 AR 场景放置宠物后开启本地语音。可以手动关闭，退出页面或锁屏时自动停止。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("我的宠物")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showPetSettings = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            petName = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
                            speechLocale = editedLocale
                            pet.configurePetName(petName)
                            showPetSettings = false
                        }
                        .disabled(!LocalPetCommandParser.validName(editedName))
                    }
                }
            }
        }
        .sheet(isPresented: $showCredits) {
            NavigationStack {
                List {
                    Section("动作素材") {
                        Link("Animated Dog Sits Rolls Over Shake Paw – LasquetiSpice", destination: URL(string: "https://sketchfab.com/3d-models/d9020159339145e6b9ecd5f3d830830f")!)
                        Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                        Text("骨骼动作经过截取、重定向、姿态对齐和地面接触调整。优化下载由 paprika3D 提供。")
                        Link("Golden Retriever – Grab3D (CC0)", destination: URL(string: "https://grab3d.com/models/animals/golden-retriever/")!)
                        Link("Ultimate Animated Animals – Quaternius (CC0)", destination: URL(string: "https://quaternius.com/packs/ultimateanimatedanimals.html")!)
                        Link("Mesh2Motion (CC0) – Scratch Ear, Shake Off, Play Bow", destination: URL(string: "https://github.com/Mesh2Motion/mesh2motion-app")!)
                        Link("Large Dog Barking – Sheyvan (CC0, edited)", destination: URL(string: "https://freesound.org/people/Sheyvan/sounds/522921/")!)
                    }
                }
                .navigationTitle("素材鸣谢")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showCredits = false } } }
            }
        }
        .onAppear { pet.configurePetName(petName); pet.setCompanionSessionActive(scenePhase == .active); startVoiceIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            pet.trimModelCache()
        }
        .onChange(of: pet.placed) { placed in
            if placed { startVoiceIfNeeded() } else { voice.stop() }
        }
        .onChange(of: showCredits) { showing in
            pet.setCompanionSessionActive(!showing && !showPetSettings && scenePhase == .active)
            if showing { voice.stop() } else { startVoiceIfNeeded() }
        }
        .onChange(of: showPetSettings) { showing in
            pet.setCompanionSessionActive(!showing && !showCredits && scenePhase == .active)
            if showing { voice.stop() } else { startVoiceIfNeeded() }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { voice.stop(); pet.suspendInteraction() }
            else { pet.setCompanionSessionActive(!showCredits && !showPetSettings); startVoiceIfNeeded() }
        }
        .onDisappear { voice.stop(); pet.suspendInteraction() }
    }
}
