import Foundation

@main enum ComparisonTests {
    static func main() {
        let suite = "arpet.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for k in ["navigation","companionEnabled","fetchEnabled","navDebug"] {
            defaults.set(true,forKey: "arpet." + k)
        }
        defaults.set(false,forKey: "arpet.bank")
        defaults.set("豆豆",forKey: "arpet.petName")
        var options = ComparisonOptions.read(defaults)
        precondition(options.isClassic && !options.needsDepth && !options.pauseBank)
        options.companion = true
        precondition(!options.needsDepth && !options.navigation)
        options = ComparisonOptions(fetch: true)
        precondition(options.needsDepth && !options.navigation && !options.companion)
        options.save(defaults)
        precondition(ComparisonOptions.read(defaults) == options)
        options.pauseBank = true
        options.debug = true
        options.save(defaults)
        let filtered = ComparisonOptions.read(defaults)
        precondition(!filtered.fetch && !filtered.debug && filtered.pauseBank && !filtered.needsDepth)
        options = ComparisonOptions(navigation: true, debug: true)
        options.save(defaults)
        let migrated = ComparisonOptions.read(defaults)
        precondition(migrated.navigation && migrated.needsDepth && !migrated.debug)
        precondition(migrated == ComparisonOptions(navigation: true))
        ComparisonOptions().save(defaults)
        precondition(ComparisonOptions.read(defaults).isClassic)
        precondition(defaults.string(forKey:"arpet.petName") == "豆豆")

        typealias P = SIMD2<Float>
        func check(_ target: P, owner: Bool, yaw: Float, distance: Float) {
            let start = P(0.1,0.2)
            guard case let .walk(angle,metres,greet) = ClassicMove.resolve(from:start,to:start+target,owner:owner) else {
                preconditionFailure("Missing classic movement")
            }
            precondition(greet == owner && abs(angle-yaw) < 0.0001 && abs(metres-distance) < 0.0001)
        }
        check(P(0,2),owner:false,yaw:0,distance:1.85)
        check(P(0,2),owner:true,yaw:0,distance:1.35)
        check(P(7,0),owner:false,yaw:.pi/2,distance:6.85)
        check(P(-7,0),owner:true,yaw: -.pi/2,distance:6.35)
        check(P(0,20),owner:false,yaw:0,distance:19.85)
        check(P(0,20),owner:true,yaw:0,distance:19.35)
        precondition(ClassicMove.resolve(from:.zero,to:P(0,0.15),owner:false) == .stay)
        precondition(ClassicMove.resolve(from:.zero,to:P(0,0.65),owner:true) == .lookUp)
        precondition(ClassicMove.resolve(from:.zero,to:P(.nan,0),owner:true) == .stay)
        var timing = SceneTiming()
        for t in [0.0,0.016,0.032,0.25] { timing.record(t) }
        precondition(timing.stalls == 1 && abs(timing.longest - 0.218) < 0.0001)
        timing.pause()
        timing.record(100)
        precondition(timing.stalls == 1 && timing.seconds == 0.25)
        timing = SceneTiming()
        precondition(timing.stalls == 0 && timing.longest == 0)
        print("PASS: Build 8 tap and recall, isolated toggles, upgrade defaults, persistence, reset, scene interval accounting")
    }
}
