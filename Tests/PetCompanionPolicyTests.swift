import Foundation

@main struct CompanionTests {
    static func main() {
        let profile = PetProfile.demoDog
        let options = CompanionPolicy.choices(profile: profile, nearOwner: false, canNavigate: true, previous: nil)
        precondition(options.contains(.explore) && options.contains(.approach))
        let noNav = CompanionPolicy.choices(profile: profile, nearOwner: true, canNavigate: false, previous: .rest)
        precondition(!noNav.contains(.explore) && !noNav.contains(.approach) && !noNav.contains(.rest))
        let cat = PetProfile(name: "Cat", rig: .quadruped, species: .cat, availableActions: [.walk, .lieDown])
        let catOptions = CompanionPolicy.choices(profile: cat, nearOwner: true, canNavigate: true, previous: nil)
        precondition(!catOptions.contains(.groom(.scratchEar)))
        precondition(CompanionPolicy.delay(after: .rest, random: 0) > CompanionPolicy.delay(after: .explore, random: 0))
        var survey = NavSurvey()
        for x in -20...20 { for z in -20...20 { survey.floor.insert(NavCell(x,z)) } }
        let grid = NavGrid(survey)
        for _ in 0..<30 {
            guard let goal = CompanionPolicy.destination(grid: grid, from: .zero, owner: NavPoint(0,1)) else {
                preconditionFailure("open floor must offer a destination")
            }
            precondition(grid.free.contains(NavCell(goal)) && grid.route(from: .zero, to: .point(goal)) != nil)
            precondition(navDistance(goal, NavPoint(0,1)) >= 0.65)
            precondition(grid.clear(.zero,goal))
            precondition((0.65...1.65).contains(navDistance(.zero,goal)))
        }
        precondition(CompanionPolicy.destination(grid: NavGrid(NavSurvey()), from: .zero, owner: .zero) == nil)
        print("Companion policy assertions passed")
    }
}
