import Foundation

@main
enum PetIntegrationTests {
    static func main() throws {
        var dog = PetProfile(dog: .golden, name: "花花")
        func route(_ intent: PetIntent) -> PetBehavior? {
            PetCommandRouter.resolve(intent, profile: dog)
        }

        precondition(route(.perform(.paw)) == .play(.paw))
        dog = PetProfile(dog: .spaniel, name: dog.name)
        precondition(dog.name == "花花" && dog.supportsFetch)
        precondition(route(.attention) == .vocalize(.bark))
        precondition(route(.sit) == .sit && route(.stand) == .stand)
        precondition(route(.come) == .come && route(.moveTo(.zero)) == .moveTo(.zero))
        precondition(route(.joystick(.zero)) == .joystick(.zero))
        let eat = LocalPetCommandParser.parse("吃饭", name: dog.name)
        precondition(eat == .perform(.eat) && route(eat!) == .play(.eat))
        precondition(route(.perform(.paw)) == nil && route(.perform(.jump)) == nil)
        precondition(route(.perform(.lieDown)) == nil)
        precondition(PetKind.spaniel.clip(for: "lieDown") == nil)
        precondition(PetKind.spaniel.clip(for: "lieIdle") == nil)
        precondition(PetLibraryAction.allCases.allSatisfy { route(.library($0)) == nil })
        let choices = CompanionPolicy.choices(profile: dog, nearOwner: false, canNavigate: true, previous: nil)
        precondition(choices.contains(.sit) && choices.contains(.approach) && choices.contains(.explore))
        precondition(!choices.contains(.rest) && !choices.contains(.groom(.shakeOff)))

        let spaniel = ["idle": "idle", "walk": "walk", "run": "run", "eat": "eat",
                       "sitDown": "sit-down", "sitIdle": "sit-idle", "standUp": "stand-up",
                       "lookUp": "idle", "bark": "idle"]
        for (action, file) in spaniel {
            precondition(PetKind.spaniel.clip(for: action) == "spaniel-" + file)
        }

        dog = PetProfile(dog: .golden, name: dog.name)
        precondition(dog.name == "花花" && dog.supportsFetch)
        precondition(route(.perform(.eat)) == nil)
        precondition(route(.perform(.paw)) == .play(.paw))
        precondition(route(.perform(.lieDown)) == .play(.lieDown))
        precondition(PetKind.golden.clip(for: "lieIdle") == "lieIdle")
        precondition(PetLibraryAction.allCases.allSatisfy { route(.library($0)) == .library($0) })

        struct Catalog: Decodable {
            struct Clip: Decodable { let id: String }
            let clips: [Clip]
            let joints: [String]
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: "MotionData/catalog.json"))
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        precondition(catalog.clips.count == 20 && Set(catalog.joints).count == 46)
        precondition(Set(catalog.clips.map(\.id)) == Set(PetLibraryAction.allCases.map(\.rawValue)))
        print("PASS golden → spaniel → golden, commands, companion, fetch and motion catalog")
    }
}
