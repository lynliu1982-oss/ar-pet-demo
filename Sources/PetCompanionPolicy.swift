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
        // Autonomous strolling is optional. Pick a nearby visible cell without
        // sorting the entire scan or running multiple exploratory searches.
        let center = NavCell(dog)
        let n = Int(ceil(1.65 / NavPolicy.pitch)) + 1
        let width = n * 2 + 1
        let count = width * width
        let first = Int.random(in: 0..<count)
        // width is odd so a power-of-two stride visits every cell exactly once.
        for i in 0..<count {
            if Task.isCancelled { return nil }
            let index = (first + i * 128) % count
            let cell = center.offset(index % width - n, index / width - n)
            let p = cell.center
            guard grid.free.contains(cell), (0.65...1.65).contains(navDistance(p,dog)),
                  navDistance(p,owner) >= 0.65, grid.clear(dog,p) else { continue }
            return p
        }
        return nil
    }
}
