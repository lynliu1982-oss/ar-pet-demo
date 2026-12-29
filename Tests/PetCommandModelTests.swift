import Foundation
import simd

@main
struct CommandModelTests {
    static func main() {
        let p = LocalPetCommandParser.self
        expect(p.parse("豆豆", name: "豆豆") == .attention, "name only")
        expect(p.parse("豆豆，卧倒", name: "豆豆") == .perform(.roll), "name + action only")
        expect(p.parse("卧倒", name: "豆豆") == .perform(.roll), "action without name")
        expect(p.parse("豆豆，请过来一下", name: "豆豆") == .come, "come phrase")
        expect(p.parse("请你坐下", name: "豆豆") == .sit, "sit")
        expect(p.parse("豆豆握手", name: "豆豆") == .perform(.paw), "shake")
        expect(p.parse("豆豆不要卧倒", name: "豆豆") == nil, "negated instruction")
        expect(p.parse("我给朋友讲卧倒的故事", name: "豆豆") == nil, "ordinary speech")
        expect(p.parse("豆豆坐下卧倒", name: "豆豆") == nil, "conflicting tricks")
        expect(p.parse("Buddy, come here please", name: "Buddy") == .come, "English")
        expect(p.parse("Buddy", name: "Buddy") == .attention, "English name")
        expect(p.parse("豆豆，臥倒", name: "豆豆") == .perform(.roll), "traditional")
        expect(p.parse("不要跳", name: "豆豆") == nil, "explicit negation")
        expect(p.parse("停止", name: "豆豆") == .stop, "stop")
        expect(!p.validName("卧倒") && p.validName("豆豆"), "name validation")

        let dog = PetProfile.demoDog
        let cat = PetProfile(name: "豆豆", rig: .quadruped, species: .cat, availableActions: [.jump, .walk])
        let bird = PetProfile(name: "豆豆", rig: .winged, species: .bird, availableActions: [])
        expect(PetCommandRouter.resolve(.attention, profile: dog) == .vocalize(.bark), "dog sound")
        expect(PetCommandRouter.resolve(.attention, profile: cat) == .vocalize(.meow), "cat sound")
        expect(PetCommandRouter.resolve(.attention, profile: bird) == .vocalize(.chirp), "bird sound")
        expect(PetCommandRouter.resolve(.perform(.jump), profile: cat) == .play(.jump), "shared quadruped capability")
        expect(PetCommandRouter.resolve(.perform(.paw), profile: cat) == nil, "missing compatible motion")
        expect(PetCommandRouter.resolve(.perform(.paw), profile: bird) == nil, "rig restriction")
        let fromVoice = p.parse("豆豆握手", name: dog.name)!
        expect(PetCommandRouter.resolve(fromVoice, profile: dog) == PetCommandRouter.resolve(.perform(.paw), profile: dog), "voice and buttons share resolver")
        expect(PetCommandRouter.resolve(.joystick(SIMD2<Float>(0.3, 0.8)), profile: dog) == .joystick(SIMD2<Float>(0.3, 0.8)), "joystick route")
        expect(PetCommandRouter.resolve(.moveTo(SIMD3<Float>(1, 0, 2)), profile: dog) == .moveTo(SIMD3<Float>(1, 0, 2)), "point-to-move route")
        expect(PetCommandRouter.resolve(.stop, profile: dog) == .stop, "stop route")
        expect(p.parse("豆豆站起来", name: "豆豆") == .stand, "name plus stand")
        expect(p.parse("站起来", name: "豆豆") == .stand, "stand without name")
        expect(p.parse("请你起身", name: "豆豆") == .stand, "stand synonym")
        expect(p.parse("Buddy, stand up", name: "Buddy") == .stand, "English stand")
        expect(p.parse("到我脚下", name: "豆豆") == .come, "come to feet")
        expect(p.parse("豆豆，看着我", name: "豆豆") == .lookAtOwner, "silent gaze")
        expect(p.parse("豆豆抬头看我", name: "豆豆") == .lookAtOwner, "gaze with name")
        expect(p.parse("汪汪", name: "豆豆") == nil, "ignore bark transcription")
        expect(p.parse("豆豆不要站起来", name: "豆豆") == nil, "negated stand")
        expect(PetCommandRouter.resolve(.stand, profile: dog) == .stand, "dog stand")
        expect(PetCommandRouter.resolve(.lookAtOwner, profile: dog) == .lookAtOwner, "dog gaze")
        expect(PetCommandRouter.resolve(.stand, profile: bird) == nil, "stand rig restriction")
        expect(PetIntent.stand.commandTitle == "站起来", "recognized command label")
        expect(PetBehavior.vocalize(.bark).commandTitle.contains("张嘴"), "mapped behavior label")
        expect(PetLibraryAction.allCases.count == 20, "all twenty canine clips")
        expect(p.parse("豆豆睡一觉", name: "豆豆") == .library(.sleep), "sleep alias")
        expect(p.parse("豆豆原版吠叫", name: "豆豆") == .library(.bark), "stock bark preview")
        expect(p.parse("伏在地上", name: "豆豆") == .perform(.lieDown), "prone alias")
        expect(p.parse("躺下休息", name: "豆豆") == .perform(.lieDown), "prone rest alias")
        expect(p.parse("侧着躺", name: "豆豆") == .perform(.roll), "side-lying distinct")
        expect(PetCommandRouter.resolve(.library(.sleep), profile: dog) == .library(.sleep), "canine source route")
        expect(PetCommandRouter.resolve(.library(.sleep), profile: cat) == nil, "unvalidated cat excluded")
        expect(p.parse("豆豆站好一点", name: "豆豆") == .stand, "stand natural wording")
        expect(p.parse("别走了", name: "豆豆") == .stop, "stop synonym")
        print("49 command-routing assertions passed")
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        precondition(condition(), "Failed: " + label)
    }
}
