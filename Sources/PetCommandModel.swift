import Foundation
import simd

enum PetAction: String, CaseIterable, Identifiable, Hashable {
    case walk, run, jump, turnHead, paw, bark, lieDown, roll, spin, scratchEar, shakeOff, playBow, eat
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
        case .eat: return "吃饭"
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
        case .eat: return "fork.knife"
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
        case .eat: return 4.17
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


enum PetLibraryAction: String, CaseIterable, Identifiable, Hashable {
    case bark
    case bite
    case death
    case fall
    case fetch
    case flip
    case howl
    case idleAlert = "idle-alert"
    case idle
    case jump
    case playBow = "play-bow"
    case run
    case scratchEar = "scratch-ear"
    case shakeOff = "shake-off"
    case sit
    case sleep
    case sneak
    case swim
    case trot
    case walk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bark: return "原版吠叫"
        case .bite: return "咬"
        case .death: return "装死"
        case .fall: return "跌倒"
        case .fetch: return "叼取"
        case .flip: return "翻腾"
        case .howl: return "嚎叫"
        case .idleAlert: return "警觉待机"
        case .idle: return "原版待机"
        case .jump: return "原版跳跃"
        case .playBow: return "原版玩耍"
        case .run: return "原版跑"
        case .scratchEar: return "原版挠耳"
        case .shakeOff: return "原版抖毛"
        case .sit: return "原版坐姿"
        case .sleep: return "睡觉"
        case .sneak: return "潜行"
        case .swim: return "游泳"
        case .trot: return "小跑"
        case .walk: return "原版走"
        }
    }
}

enum PetRigFamily: String { case quadruped, biped, winged, other }
enum PetSpecies: String { case dog, cat, bird, other }
enum PetVocalization: Equatable { case bark, meow, chirp, silent }

enum PetIntent: Equatable {
    case attention, come, sit, stand, lookAtOwner, stop
    case perform(PetAction)
    case library(PetLibraryAction)
    case joystick(SIMD2<Float>), joystickEnd
    case moveTo(SIMD3<Float>)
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
        case .spaniel: return [.walk, .run, .bark, .spin, .eat]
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
    // Posture transitions are derived from the spaniel's sit performance.
    // It can face the camera and share bark audio, but cannot play golden clips.
    func clip(for name: String) -> String? {
        guard self == .spaniel else { return name }
        switch name {
        case "idle", "bark", "lookUp", "turnHead": return "spaniel-idle"
        case "walk": return "spaniel-walk"
        case "run": return "spaniel-run"
        case "eat": return "spaniel-eat"
        case "sitDown": return "spaniel-sit-down"
        case "sitIdle": return "spaniel-sit-idle"
        case "standUp": return "spaniel-stand-up"
        default: return nil
        }
    }
}

struct PetProfile {
    var name: String
    let rig: PetRigFamily
    let species: PetSpecies
    // These are the clips actually present on this individual's rig.
    let availableActions: Set<PetAction>
    private(set) var dogKind: PetKind?

    init(name: String, rig: PetRigFamily, species: PetSpecies, availableActions: Set<PetAction>) {
        self.name = name
        self.rig = rig
        self.species = species
        self.availableActions = availableActions
    }

    init(dog kind: PetKind, name: String) {
        self.init(name: name, rig: .quadruped, species: .dog, availableActions: kind.availableActions)
        dogKind = kind
    }

    static let demoDog = PetProfile(dog: .golden, name: "豆豆")

    var supportsFetch: Bool {
        guard species == .dog, rig == .quadruped, availableActions.contains(.walk) else { return false }
        // Spaniel picks up with its native eat clip, independently of bank routing.
        return dogKind == .spaniel ? availableActions.contains(.eat) : dogKind?.supportsLibrary == true
    }
}

enum PetBehavior: Equatable {
    case vocalize(PetVocalization)
    case come, sit, stand, lookAtOwner, stop
    case play(PetAction)
    case library(PetLibraryAction)
    case joystick(SIMD2<Float>), joystickEnd
    case moveTo(SIMD3<Float>)
}

// Layer 1: the rig determines physical capabilities. Layer 2: species selects
// the behavior and species-specific sound, with actual asset availability checked.
enum PetCommandRouter {
    static func rigAllows(_ intent: PetIntent, rig: PetRigFamily) -> Bool {
        switch intent {
        case .attention, .stop, .joystickEnd: return true
        case .come, .sit, .stand, .lookAtOwner, .joystick, .moveTo: return rig == .quadruped
        case .library: return rig == .quadruped
        case let .perform(action):
            switch action {
            case .walk, .run, .jump, .paw, .lieDown, .roll, .scratchEar, .shakeOff, .playBow, .bark, .turnHead, .spin, .eat:
                return rig == .quadruped
            }
        }
    }

    static func resolve(_ intent: PetIntent, profile: PetProfile) -> PetBehavior? {
        guard rigAllows(intent, rig: profile.rig) else { return nil }
        switch intent {
        case .attention:
            switch profile.species {
            case .dog: return .vocalize(.bark)
            case .cat: return .vocalize(.meow)
            case .bird: return .vocalize(.chirp)
            case .other: return .vocalize(.silent)
            }
        case .come: return profile.availableActions.contains(.walk) ? .come : nil
        case .sit: return (profile.dogKind != nil || profile.availableActions.contains(.lieDown)) ? .sit : nil
        case .stand: return profile.availableActions.contains(.walk) ? .stand : nil
        case .lookAtOwner: return profile.availableActions.contains(.walk) ? .lookAtOwner : nil
        case .stop: return .stop
        case .joystick(let value):
            return profile.availableActions.contains(.walk) ? .joystick(value) : nil
        case .joystickEnd: return .joystickEnd
        case .moveTo(let point):
            return profile.availableActions.contains(.walk) ? .moveTo(point) : nil
        case .library(let action): return profile.dogKind?.supportsLibrary == true ? .library(action) : nil
        case .perform(let action):
            if action == .bark {
                switch profile.species {
                case .dog: return profile.availableActions.contains(.bark) ? .vocalize(.bark) : nil
                case .cat: return .vocalize(.meow)
                case .bird: return .vocalize(.chirp)
                case .other: return nil
                }
            }
            guard profile.availableActions.contains(action) else { return nil }
            return .play(action)
        }
    }
}

// Finite vocabulary, longest-token matching. No LLM and no network. A phrase
// must be completely accounted for (including optional polite words), so a
// conversation mentioning a command or a negated command is not blindly acted on.
enum LocalPetCommandParser {
    private enum Token { case name, filler, requestPrefix, requestSuffix, intent(PetIntent) }
    private static let commands: [(String, PetIntent)] = [
        ("到我这里来", .come), ("快来我这里", .come), ("来我这里", .come), ("到我身边", .come), ("到我脚下", .come), ("到我旁边", .come), ("来我身边", .come), ("走过来", .come), ("快过来", .come), ("过来吧", .come), ("到我这里", .come),
        ("过来", .come), ("来这里", .come), ("回来", .come), ("come here", .come), ("come to me", .come), ("come over", .come), ("come to my feet", .come), ("come", .come),
        ("坐下来", .sit), ("坐下", .sit), ("坐着", .sit), ("sit down", .sit), ("sit", .sit),
        ("站起来", .stand), ("站立", .stand), ("起身", .stand), ("站起", .stand), ("站好", .stand), ("起立", .stand), ("起来", .stand), ("站着", .stand), ("stand up", .stand), ("get up", .stand), ("stand", .stand),
        ("趴下来", .perform(.lieDown)), ("趴下", .perform(.lieDown)), ("卧下", .perform(.lieDown)), ("lie down", .perform(.lieDown)), ("lay down", .perform(.lieDown)),
        ("卧倒", .perform(.roll)), ("倒下", .perform(.roll)), ("roll over", .perform(.roll)), ("play dead", .perform(.roll)),
        ("握个手", .perform(.paw)), ("握手", .perform(.paw)), ("伸爪", .perform(.paw)), ("shake hands", .perform(.paw)), ("give paw", .perform(.paw)), ("paw", .perform(.paw)),
        ("跳起来", .perform(.jump)), ("跳跃", .perform(.jump)), ("跳", .perform(.jump)), ("jump", .perform(.jump)),
        ("挠耳朵", .perform(.scratchEar)), ("抓耳朵", .perform(.scratchEar)), ("scratch your ear", .perform(.scratchEar)), ("scratch ear", .perform(.scratchEar)),
        ("抖抖毛", .perform(.shakeOff)), ("抖毛", .perform(.shakeOff)), ("shake off", .perform(.shakeOff)),
        ("邀请玩耍", .perform(.playBow)), ("玩耍", .perform(.playBow)), ("play bow", .perform(.playBow)), ("play", .perform(.playBow)),
        ("吃饭饭", .perform(.eat)), ("吃东西", .perform(.eat)), ("吃饭", .perform(.eat)), ("eat", .perform(.eat)),
        ("叫两声", .perform(.bark)), ("叫一声", .perform(.bark)), ("叫", .perform(.bark)), ("bark", .perform(.bark)),
        ("抬头看我", .lookAtOwner), ("抬头", .lookAtOwner), ("看着我", .lookAtOwner), ("看我", .lookAtOwner), ("look at me", .lookAtOwner), ("look up", .lookAtOwner),
        ("停下来", .stop), ("停止", .stop), ("停下", .stop), ("别动", .stop), ("stop", .stop), ("stay", .stop),
        ("原版叫", .library(.bark)),
        ("原版吠叫", .library(.bark)),
        ("原版汪叫", .library(.bark)),
        ("original bark", .library(.bark)),
        ("咬一下", .library(.bite)),
        ("咬东西", .library(.bite)),
        ("咬咬", .library(.bite)),
        ("bite", .library(.bite)),
        ("装死", .library(.death)),
        ("假装死了", .library(.death)),
        ("装作睡死了", .library(.death)),
        ("pretend dead", .library(.death)),
        ("跌倒", .library(.fall)),
        ("摔倒", .library(.fall)),
        ("倒地", .library(.fall)),
        ("fall down", .library(.fall)),
        ("叼东西", .library(.fetch)),
        ("叼回来", .library(.fetch)),
        ("叼球", .library(.fetch)),
        ("捡球", .library(.fetch)),
        ("捡回来", .library(.fetch)),
        ("fetch", .library(.fetch)),
        ("翻跟头", .library(.flip)),
        ("翻个跟头", .library(.flip)),
        ("翻腾", .library(.flip)),
        ("空翻", .library(.flip)),
        ("flip", .library(.flip)),
        ("嚎叫", .library(.howl)),
        ("长嚎", .library(.howl)),
        ("狼嚎", .library(.howl)),
        ("嗷呜", .library(.howl)),
        ("howl", .library(.howl)),
        ("警觉", .library(.idleAlert)),
        ("警戒", .library(.idleAlert)),
        ("注意", .library(.idleAlert)),
        ("机警", .library(.idleAlert)),
        ("保持警惕", .library(.idleAlert)),
        ("alert", .library(.idleAlert)),
        ("原版待机", .library(.idle)),
        ("原地待机", .library(.idle)),
        ("original idle", .library(.idle)),
        ("原版跳跃", .library(.jump)),
        ("原版跳", .library(.jump)),
        ("original jump", .library(.jump)),
        ("原版玩耍", .library(.playBow)),
        ("原版邀请", .library(.playBow)),
        ("original play bow", .library(.playBow)),
        ("原版跑", .library(.run)),
        ("原版奔跑", .library(.run)),
        ("original run", .library(.run)),
        ("原版挠耳朵", .library(.scratchEar)),
        ("原版挠耳", .library(.scratchEar)),
        ("original scratch ear", .library(.scratchEar)),
        ("原版抖毛", .library(.shakeOff)),
        ("原版甩毛", .library(.shakeOff)),
        ("original shake off", .library(.shakeOff)),
        ("原版坐", .library(.sit)),
        ("原版坐姿", .library(.sit)),
        ("original sit", .library(.sit)),
        ("睡觉", .library(.sleep)),
        ("睡一觉", .library(.sleep)),
        ("睡一会儿", .library(.sleep)),
        ("睡吧", .library(.sleep)),
        ("睡着", .library(.sleep)),
        ("睡个觉", .library(.sleep)),
        ("去睡觉", .library(.sleep)),
        ("休息一下", .library(.sleep)),
        ("sleep", .library(.sleep)),
        ("go to sleep", .library(.sleep)),
        ("take a nap", .library(.sleep)),
        ("潜行", .library(.sneak)),
        ("悄悄走", .library(.sneak)),
        ("偷偷走", .library(.sneak)),
        ("蹑手蹑脚", .library(.sneak)),
        ("轻手轻脚", .library(.sneak)),
        ("sneak", .library(.sneak)),
        ("creep", .library(.sneak)),
        ("游泳", .library(.swim)),
        ("游一下", .library(.swim)),
        ("游起来", .library(.swim)),
        ("swim", .library(.swim)),
        ("小跑", .library(.trot)),
        ("小跑一下", .library(.trot)),
        ("慢跑", .library(.trot)),
        ("跑两步", .library(.trot)),
        ("trot", .library(.trot)),
        ("jog", .library(.trot)),
        ("原版走", .library(.walk)),
        ("原版走路", .library(.walk)),
        ("original walk", .library(.walk))
    ]
    private static let extendedCommands: [(String, PetIntent)] = [
        ("来我脚边", .come),
        ("到我脚边", .come),
        ("来我面前", .come),
        ("到我面前", .come),
        ("来这边", .come),
        ("到这边", .come),
        ("来吧", .come),
        ("过来一点", .come),
        ("走到我身边", .come),
        ("走到我旁边", .come),
        ("到我跟前", .come),
        ("来我跟前", .come),
        ("回来吧", .come),
        ("来我这儿", .come),
        ("到我这儿", .come),
        ("靠近我", .come),
        ("come closer", .come),
        ("come to my side", .come),
        ("come over here", .come),
        ("come back", .come),
        ("坐", .sit),
        ("坐好", .sit),
        ("坐一会儿", .sit),
        ("坐在那里", .sit),
        ("坐在这里", .sit),
        ("坐吧", .sit),
        ("坐一坐", .sit),
        ("坐住", .sit),
        ("坐稳", .sit),
        ("坐在地上", .sit),
        ("坐到地上", .sit),
        ("坐着别动", .sit),
        ("坐下来吧", .sit),
        ("坐下去", .sit),
        ("坐好了", .sit),
        ("take a seat", .sit),
        ("have a seat", .sit),
        ("sit right here", .sit),
        ("sit still", .sit),
        ("stay seated", .sit),
        ("站", .stand),
        ("站起来吧", .stand),
        ("站一下", .stand),
        ("站直", .stand),
        ("站好一点", .stand),
        ("站到四条腿上", .stand),
        ("站一站", .stand),
        ("站着吧", .stand),
        ("起来吧", .stand),
        ("起来一下", .stand),
        ("起身吧", .stand),
        ("从地上起来", .stand),
        ("起来站好", .stand),
        ("别趴着了", .stand),
        ("站好了", .stand),
        ("up", .stand),
        ("stand tall", .stand),
        ("on your feet", .stand),
        ("rise", .stand),
        ("get on your feet", .stand),
        ("看看我", .lookAtOwner),
        ("瞅瞅我", .lookAtOwner),
        ("望着我", .lookAtOwner),
        ("望向我", .lookAtOwner),
        ("盯着我", .lookAtOwner),
        ("注意我", .lookAtOwner),
        ("朝我看", .lookAtOwner),
        ("看这边", .lookAtOwner),
        ("往我这边看", .lookAtOwner),
        ("看向我", .lookAtOwner),
        ("抬头看看我", .lookAtOwner),
        ("抬起头", .lookAtOwner),
        ("面对我", .lookAtOwner),
        ("转向我", .lookAtOwner),
        ("look at me now", .lookAtOwner),
        ("face me", .lookAtOwner),
        ("look my way", .lookAtOwner),
        ("eyes on me", .lookAtOwner),
        ("look toward me", .lookAtOwner),
        ("look up at me", .lookAtOwner),
        ("趴", .perform(.lieDown)),
        ("趴好", .perform(.lieDown)),
        ("趴一会儿", .perform(.lieDown)),
        ("趴一趴", .perform(.lieDown)),
        ("趴在那里", .perform(.lieDown)),
        ("趴在地上", .perform(.lieDown)),
        ("趴到地上", .perform(.lieDown)),
        ("趴着休息", .perform(.lieDown)),
        ("趴下休息", .perform(.lieDown)),
        ("趴着吧", .perform(.lieDown)),
        ("伏下", .perform(.lieDown)),
        ("伏地", .perform(.lieDown)),
        ("伏下来", .perform(.lieDown)),
        ("卧下去", .perform(.lieDown)),
        ("躺下休息", .perform(.lieDown)),
        ("躺着休息", .perform(.lieDown)),
        ("躺下来", .perform(.lieDown)),
        ("伏在地上", .perform(.lieDown)),
        ("把身体放低", .perform(.lieDown)),
        ("身子放低", .perform(.lieDown)),
        ("down", .perform(.lieDown)),
        ("get down", .perform(.lieDown)),
        ("lie on the ground", .perform(.lieDown)),
        ("lie on your belly", .perform(.lieDown)),
        ("settle down", .perform(.lieDown)),
        ("lie still", .perform(.lieDown)),
        ("lie down please", .perform(.lieDown)),
        ("爪爪", .perform(.paw)),
        ("给个爪", .perform(.paw)),
        ("给我爪子", .perform(.paw)),
        ("给我你的爪", .perform(.paw)),
        ("伸出爪子", .perform(.paw)),
        ("握握手", .perform(.paw)),
        ("来握手", .perform(.paw)),
        ("握一下", .perform(.paw)),
        ("握个爪", .perform(.paw)),
        ("给我手", .perform(.paw)),
        ("伸手", .perform(.paw)),
        ("和我握手", .perform(.paw)),
        ("跟我握手", .perform(.paw)),
        ("抬爪", .perform(.paw)),
        ("抬起前爪", .perform(.paw)),
        ("shake", .perform(.paw)),
        ("give me your paw", .perform(.paw)),
        ("give me a paw", .perform(.paw)),
        ("shake my hand", .perform(.paw)),
        ("paw please", .perform(.paw)),
        ("侧卧", .perform(.roll)),
        ("侧身躺下", .perform(.roll)),
        ("侧着躺", .perform(.roll)),
        ("侧倒", .perform(.roll)),
        ("倒在地上", .perform(.roll)),
        ("侧身卧倒", .perform(.roll)),
        ("倒下来", .perform(.roll)),
        ("卧倒吧", .perform(.roll)),
        ("躺倒", .perform(.roll)),
        ("倒地装死", .perform(.roll)),
        ("play dead please", .perform(.roll)),
        ("roll to your side", .perform(.roll)),
        ("lie on your side", .perform(.roll)),
        ("drop down", .perform(.roll)),
        ("跳一下", .perform(.jump)),
        ("跳一跳", .perform(.jump)),
        ("跳个", .perform(.jump)),
        ("蹦起来", .perform(.jump)),
        ("蹦一下", .perform(.jump)),
        ("蹦一蹦", .perform(.jump)),
        ("起跳", .perform(.jump)),
        ("往上跳", .perform(.jump)),
        ("跳高一点", .perform(.jump)),
        ("跳给我看", .perform(.jump)),
        ("蹦跶", .perform(.jump)),
        ("跳跳", .perform(.jump)),
        ("跃起来", .perform(.jump)),
        ("跳一下吧", .perform(.jump)),
        ("hop", .perform(.jump)),
        ("hop up", .perform(.jump)),
        ("jump up", .perform(.jump)),
        ("jump for me", .perform(.jump)),
        ("do a jump", .perform(.jump)),
        ("leap", .perform(.jump)),
        ("汪一声", .perform(.bark)),
        ("汪两声", .perform(.bark)),
        ("叫一下", .perform(.bark)),
        ("叫一叫", .perform(.bark)),
        ("叫叫", .perform(.bark)),
        ("给我叫", .perform(.bark)),
        ("吠叫", .perform(.bark)),
        ("吠一声", .perform(.bark)),
        ("吠两声", .perform(.bark)),
        ("叫唤", .perform(.bark)),
        ("叫出声", .perform(.bark)),
        ("旺一声", .perform(.bark)),
        ("出个声", .perform(.bark)),
        ("speak", .perform(.bark)),
        ("bark twice", .perform(.bark)),
        ("give a bark", .perform(.bark)),
        ("say woof", .perform(.bark)),
        ("bark for me", .perform(.bark)),
        ("走", .perform(.walk)),
        ("走路", .perform(.walk)),
        ("走一走", .perform(.walk)),
        ("走两步", .perform(.walk)),
        ("散步", .perform(.walk)),
        ("往前走", .perform(.walk)),
        ("走起来", .perform(.walk)),
        ("走一下", .perform(.walk)),
        ("walk", .perform(.walk)),
        ("go forward", .perform(.walk)),
        ("take a walk", .perform(.walk)),
        ("跑", .perform(.run)),
        ("跑起来", .perform(.run)),
        ("跑一下", .perform(.run)),
        ("跑一跑", .perform(.run)),
        ("快跑", .perform(.run)),
        ("奔跑", .perform(.run)),
        ("向前跑", .perform(.run)),
        ("run", .perform(.run)),
        ("run forward", .perform(.run)),
        ("start running", .perform(.run)),
        ("暂停", .stop),
        ("停住", .stop),
        ("不要动", .stop),
        ("停在这里", .stop),
        ("停在那里", .stop),
        ("停一停", .stop),
        ("停一下", .stop),
        ("别走了", .stop),
        ("停", .stop),
        ("够了", .stop),
        ("不要走", .stop),
        ("halt", .stop),
        ("freeze", .stop),
        ("stop moving", .stop),
        ("hold still", .stop),
        ("stop now", .stop),
        ("wait", .stop),
        ("stay there", .stop)
    ]
    private static var allCommands: [(String, PetIntent)] { commands + extendedCommands }
    private static let fillers = ["请你", "麻烦你", "给我", "快点", "现在", "一下子", "一下", "好不好", "好吗", "请", "你", "吧", "呀", "啊", "喂", "please", "now", "can you", "could you", "hey", "okay", "good boy"]
    // Only known request wrappers may be removed. Unrelated speech and
    // negative modifiers are deliberately not discarded as arbitrary noise.
    private static let requestPrefixes = [
        "我想让你", "我想让", "我希望你", "我想请你", "我想请", "我想看你",
        "我想看看你", "我想叫你", "你能不能", "你可不可以", "你可以不可以",
        "你能否", "你可以", "你能", "能不能", "可不可以", "可以不可以",
        "能否", "能不能请你", "可以请你", "能不能帮我", "可以帮我",
        "请你帮我", "帮我", "麻烦帮我", "让我看看你",
        "i want you to", "i'd like you to", "would you", "would you please",
        "can you please", "could you please", "could you help me"
    ]
    private static let requestSuffixes = [
        "给我看看", "让我看看", "给我看", "行不行", "可以吗", "行吗",
        "能吗", "好不好呀", "好不好啊", "好不好嘛",
        "for me", "if you can"
    ]
    // Pre-normalize once instead of rebuilding the multilingual command
    // dictionary on every completed utterance.
    private static let baseLexicon: [(String, Token)] = {
        var entries: [(String, Token)] = allCommands.map { (normalized($0.0), .intent($0.1)) }
        entries.append(contentsOf: fillers.map { (normalized($0), .filler) })
        entries.append(contentsOf: requestPrefixes.map { (normalized($0), .requestPrefix) })
        entries.append(contentsOf: requestSuffixes.map { (normalized($0), .requestSuffix) })
        return entries
    }()
    private static let reservedNames = Set(baseLexicon.map { $0.0 })
    static var contextualVocabulary: [String] {
        // Warm the rule table before recognition; keep acoustic bias focused
        // on actions rather than injecting conversational filler phrases.
        _ = baseLexicon
        return allCommands.map { $0.0 }
    }
    static func normalized(_ input: String) -> String {
        let base = input.precomposedStringWithCanonicalMapping.lowercased()
            .applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? input.lowercased()
        return base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { String($0) }.joined()
    }
    static func validName(_ name: String) -> Bool {
        let n = normalized(name)
        return !n.isEmpty && n.count <= 24 && !reservedNames.contains(n)
    }
    static func parse(_ utterance: String, name: String) -> PetIntent? {
        var remainder = normalized(utterance)
        guard !remainder.isEmpty else { return nil }
        // Explicit prohibitions are not a command to perform the prohibited action.
        if ["不要", "不许", "别去", "别跳", "别叫", "donot", "dont", "not"].contains(where: { remainder.hasPrefix($0) }), !["不要动", "不要走"].contains(remainder) { return nil }
        var lexicon = baseLexicon
        if validName(name) { lexicon.append((normalized(name), .name)) }
        lexicon.sort { $0.0.count > $1.0.count }
        var saidName = false
        var sawRequestWrapper = false
        var concrete: [PetIntent] = []
        while !remainder.isEmpty {
            guard let (word, token) = lexicon.first(where: { !$0.0.isEmpty && remainder.hasPrefix($0.0) }) else { return nil }
            remainder = String(remainder.dropFirst(word.count))
            switch token {
            case .name: saidName = true
            case .filler: break
            case .requestPrefix:
                guard concrete.isEmpty else { return nil }
                sawRequestWrapper = true
            case .requestSuffix:
                guard !concrete.isEmpty else { return nil }
            case .intent(let intent): concrete.append(intent)
            }
        }
        if concrete.contains(.stop) { return .stop }
        let strong = concrete.filter { $0 != .attention }
        // If the user said two different tricks at once, don't guess the sequence.
        if let item = strong.first { return strong.allSatisfy { $0 == item } ? item : nil }
        // A request preamble without an actual verb is not a name summon.
        if sawRequestWrapper && concrete.isEmpty { return nil }
        return saidName || concrete.contains(.attention) ? .attention : nil
    }
}

extension PetIntent {
    var commandTitle: String {
        switch self {
        case .attention: return "呼唤名字"
        case .come: return "过来"
        case .sit: return "坐下"
        case .stand: return "站起来"
        case .lookAtOwner: return "看着我"
        case .stop: return "停止"
        case .perform(let action): return action.title
        case .library(let action): return action.title
        case .joystick: return "摇杆移动"
        case .joystickEnd: return "停止移动"
        case .moveTo: return "走到指定位置"
        }
    }
}
extension PetBehavior {
    var commandTitle: String {
        switch self {
        case .vocalize(let sound):
            switch sound {
            case .bark: return "转向主人 → 抬头 → 张嘴汪叫两声"
            case .meow: return "转向主人 → 抬头 → 张嘴喵叫"
            case .chirp: return "转向主人 → 鸣叫"
            case .silent: return "转向主人 → 抬头注视"
            }
        case .come: return "走到主人附近 → 转身 → 抬头注视"
        case .sit: return "自然坐下"
        case .stand: return "起身站立"
        case .lookAtOwner: return "转向主人 → 抬头注视"
        case .stop: return "停止当前动作"
        case .play(let action): return "播放骨骼动画：\(action.title)"
        case .library(let action): return "原版动作库预览：\(action.title)"
        case .joystick: return "按方向移动"
        case .joystickEnd: return "停止移动"
        case .moveTo: return "走向目标位置"
        }
    }
}
