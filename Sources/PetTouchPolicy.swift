import Foundation

struct PetHandSample {
    let finger: SIMD3<Float>
    let palm: SIMD3<Float>
    let open: Bool
}
enum PetTouchZone: Equatable { case head, paw }

enum TouchPolicy {
    static func squaredDistance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a - b
        return d.x*d.x + d.y*d.y + d.z*d.z
    }
    static func zone(sample: PetHandSample, head: SIMD3<Float>, paws: [SIMD3<Float>]) -> PetTouchZone? {
        // All distances are actual world metres, not screen-space overlap.
        if squaredDistance(sample.finger, head) < 0.16*0.16 ||
           squaredDistance(sample.palm, head) < 0.14*0.14 { return .head }
        guard sample.open else { return nil }
        if paws.contains(where: {
            squaredDistance(sample.palm, $0 + SIMD3<Float>(0,0.18,0)) < 0.16*0.16
        }) { return .paw }
        return nil
    }
}

struct TouchLatch {
    private var pending: PetTouchZone?
    private var count = 0
    private var releaseCount = 0
    private var latched = false
    private var lastTrigger = -Double.infinity
    mutating func clearPending() { pending = nil; count = 0 }
    mutating func observe(_ zone: PetTouchZone?, at now: TimeInterval) -> PetTouchZone? {
        guard let zone else {
            clearPending()
            releaseCount += 1
            if releaseCount >= 3 { latched = false }
            return nil
        }
        releaseCount = 0
        guard !latched, now - lastTrigger >= 3 else { return nil }
        if pending == zone { count += 1 } else { pending = zone; count = 1 }
        guard count >= 3 else { return nil }
        latched = true
        lastTrigger = now
        clearPending()
        return zone
    }
}
