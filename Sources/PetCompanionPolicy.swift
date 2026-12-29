import Foundation

enum CompanionChoice: Equatable {
    case explore, approach, observe, sit, rest, groom(PetAction)
    var title: String {
        switch self {
        case .explore: return "自主探索"
        case .approach: return "主动来陪你"
        case .observe: return "正在看你"
        case .sit: return "自己坐下"
        case .rest: return "自主休息"
        case .groom(let action): return "自主活动 · \(action.title)"
        }
    }
}

enum CompanionPolicy {
    static func delay(after choice: CompanionChoice?, random: Double) -> Double {
        let value = min(1, max(0, random))
        return choice == .rest ? 22 + 18 * value : 12 + 16 * value
    }
    static func choices(profile: PetProfile, nearOwner: Bool, canNavigate: Bool,
                        previous: CompanionChoice?) -> [CompanionChoice] {
        var values: [(CompanionChoice, PetIntent)] = [
            (.rest, .perform(.lieDown)), (.sit, .sit), (.observe, .lookAtOwner)
        ]
        if canNavigate {
            values.append((.explore, .moveTo(.zero)))
            values.append((.explore, .moveTo(.zero)))
            if !nearOwner { values += [(.approach, .come), (.approach, .come)] }
        }
        if profile.species == .dog {
            for action in [PetAction.scratchEar, .shakeOff, .playBow] {
                values.append((.groom(action), .perform(action)))
            }
        }
        let supported = values.filter { PetCommandRouter.resolve($0.1, profile: profile) != nil }.map { $0.0 }
        let varied = supported.filter { $0 != previous }
        return varied.isEmpty ? supported : varied
    }

    static func destination(grid: NavGrid, from dog: NavPoint, owner: NavPoint) -> NavPoint? {
        guard grid.free.contains(NavCell(dog)) else { return nil }
        let candidates = grid.free.filter {
            let distance = navDistance($0.center, dog)
            return distance >= 0.65 && distance <= 1.65 && navDistance($0.center, owner) >= 0.65
        }.shuffled().prefix(8)
        for candidate in candidates {
            if Task.isCancelled { return nil }
            guard let route = grid.route(from: dog, to: .point(candidate.center)),
                  grid.valid(from: dog, via: Array(route.dropFirst())) else { continue }
            let length = zip(route, route.dropFirst()).reduce(Float(0)) { $0 + navDistance($1.0, $1.1) }
            if length <= 3 { return candidate.center }
        }
        return nil
    }
}
