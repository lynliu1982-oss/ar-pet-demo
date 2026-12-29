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
        print("25 command-routing assertions passed")
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        precondition(condition(), "Failed: " + label)
    }
}
