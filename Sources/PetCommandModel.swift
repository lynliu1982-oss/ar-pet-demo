import Foundation
import simd

enum PetAction: String, CaseIterable, Identifiable, Hashable {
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


enum PetRigFamily: String { case quadruped, biped, winged, other }
enum PetSpecies: String { case dog, cat, bird, other }
enum PetVocalization: Equatable { case bark, meow, chirp, silent }

enum PetIntent: Equatable {
    case attention, come, sit, stop
    case perform(PetAction)
    case joystick(SIMD2<Float>), joystickEnd
    case moveTo(SIMD3<Float>)
}

struct PetProfile {
    var name: String
    let rig: PetRigFamily
    let species: PetSpecies
    // These are the clips actually present on this individual's rig.
    let availableActions: Set<PetAction>
    static let demoDog = PetProfile(name: "豆豆", rig: .quadruped, species: .dog,
                                    availableActions: [.walk, .run, .jump, .paw, .lieDown, .roll, .scratchEar, .shakeOff, .playBow, .bark])
}

enum PetBehavior: Equatable {
    case vocalize(PetVocalization)
    case come, sit, stop
    case play(PetAction)
    case joystick(SIMD2<Float>), joystickEnd
    case moveTo(SIMD3<Float>)
}

// Layer 1: the rig determines physical capabilities. Layer 2: species selects
// the behavior and species-specific sound, with actual asset availability checked.
enum PetCommandRouter {
    static func rigAllows(_ intent: PetIntent, rig: PetRigFamily) -> Bool {
        switch intent {
        case .attention, .stop, .joystickEnd: return true
        case .come, .sit, .joystick, .moveTo: return rig == .quadruped
        case let .perform(action):
            switch action {
            case .walk, .run, .jump, .paw, .lieDown, .roll, .scratchEar, .shakeOff, .playBow, .bark, .turnHead, .spin:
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
        case .sit: return profile.availableActions.contains(.lieDown) ? .sit : nil
        case .stop: return .stop
        case .joystick(let value):
            return profile.availableActions.contains(.walk) ? .joystick(value) : nil
        case .joystickEnd: return .joystickEnd
        case .moveTo(let point):
            return profile.availableActions.contains(.walk) ? .moveTo(point) : nil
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
    private enum Token { case name, filler, intent(PetIntent) }
    private static let commands: [(String, PetIntent)] = [
        ("到我这里来", .come), ("来我这里", .come), ("到我身边", .come),
        ("过来", .come), ("来这里", .come), ("回来", .come), ("come here", .come), ("come to me", .come), ("come", .come),
        ("坐下来", .sit), ("坐下", .sit), ("坐着", .sit), ("sit down", .sit), ("sit", .sit),
        ("趴下来", .perform(.lieDown)), ("趴下", .perform(.lieDown)), ("卧下", .perform(.lieDown)), ("lie down", .perform(.lieDown)), ("lay down", .perform(.lieDown)),
        ("卧倒", .perform(.roll)), ("倒下", .perform(.roll)), ("roll over", .perform(.roll)), ("play dead", .perform(.roll)),
        ("握个手", .perform(.paw)), ("握手", .perform(.paw)), ("伸爪", .perform(.paw)), ("shake hands", .perform(.paw)), ("give paw", .perform(.paw)), ("paw", .perform(.paw)),
        ("跳起来", .perform(.jump)), ("跳跃", .perform(.jump)), ("跳", .perform(.jump)), ("jump", .perform(.jump)),
        ("挠耳朵", .perform(.scratchEar)), ("抓耳朵", .perform(.scratchEar)), ("scratch your ear", .perform(.scratchEar)), ("scratch ear", .perform(.scratchEar)),
        ("抖抖毛", .perform(.shakeOff)), ("抖毛", .perform(.shakeOff)), ("shake off", .perform(.shakeOff)),
        ("邀请玩耍", .perform(.playBow)), ("玩耍", .perform(.playBow)), ("play bow", .perform(.playBow)), ("play", .perform(.playBow)),
        ("叫两声", .perform(.bark)), ("叫一声", .perform(.bark)), ("叫", .perform(.bark)), ("汪汪", .perform(.bark)), ("bark", .perform(.bark)),
        ("看着我", .attention), ("看我", .attention), ("look at me", .attention),
        ("停下来", .stop), ("停止", .stop), ("停下", .stop), ("别动", .stop), ("stop", .stop), ("stay", .stop)
    ]
    private static let fillers = ["请你", "麻烦你", "给我", "现在", "一下子", "一下", "好不好", "好吗", "请", "你", "吧", "呀", "啊", "喂", "please", "now", "can you", "could you", "hey", "okay", "good boy"]
    static var contextualVocabulary: [String] { commands.map { $0.0 } }
    static func normalized(_ input: String) -> String {
        let base = input.precomposedStringWithCanonicalMapping.lowercased()
            .applyingTransform(StringTransform(rawValue: "Traditional-Simplified"), reverse: false) ?? input.lowercased()
        return base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { String($0) }.joined()
    }
    static func validName(_ name: String) -> Bool {
        let n = normalized(name)
        return !n.isEmpty && n.count <= 24 && !commands.contains { normalized($0.0) == n } && !fillers.contains { normalized($0) == n }
    }
    static func parse(_ utterance: String, name: String) -> PetIntent? {
        var remainder = normalized(utterance)
        guard !remainder.isEmpty else { return nil }
        // Explicit prohibitions are not a command to perform the prohibited action.
        if ["不要", "不许", "别去", "别跳", "别叫", "donot", "dont", "not"].contains(where: { remainder.hasPrefix($0) }) { return nil }
        var lexicon = commands.map { (normalized($0.0), Token.intent($0.1)) }
        if validName(name) { lexicon.append((normalized(name), .name)) }
        lexicon += fillers.map { (normalized($0), .filler) }
        lexicon.sort { $0.0.count > $1.0.count }
        var saidName = false
        var concrete: [PetIntent] = []
        while !remainder.isEmpty {
            guard let (word, token) = lexicon.first(where: { !$0.0.isEmpty && remainder.hasPrefix($0.0) }) else { return nil }
            remainder = String(remainder.dropFirst(word.count))
            switch token {
            case .name: saidName = true
            case .filler: break
            case .intent(let intent): concrete.append(intent)
            }
        }
        if concrete.contains(.stop) { return .stop }
        let strong = concrete.filter { $0 != .attention }
        // If the user said two different tricks at once, don't guess the sequence.
        if let item = strong.first { return strong.allSatisfy { $0 == item } ? item : nil }
        return saidName || concrete.contains(.attention) ? .attention : nil
    }
}
