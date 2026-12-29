import Foundation
@main struct TouchTests {
    static func main() {
        let head = SIMD3<Float>(0,0.65,0)
        let paw = SIMD3<Float>(0,0,0.4)
        let headTouch = PetHandSample(finger: head, palm: head+SIMD3<Float>(0.05,0,0), open: true)
        precondition(TouchPolicy.zone(sample: headTouch,head: head,paws:[paw]) == .head)
        let differentDepth = PetHandSample(finger: head+SIMD3<Float>(0,0,0.8),palm: head+SIMD3<Float>(0,0,0.8),open: true)
        precondition(TouchPolicy.zone(sample: differentDepth,head: head,paws:[paw]) == nil)
        let nearPaw = paw+SIMD3<Float>(0,0.18,0)
        precondition(TouchPolicy.zone(sample: PetHandSample(finger: nearPaw,palm: nearPaw,open:true),head:head,paws:[paw]) == .paw)
        precondition(TouchPolicy.zone(sample: PetHandSample(finger: nearPaw,palm: nearPaw,open:false),head:head,paws:[paw]) == nil)
        var latch = TouchLatch()
        precondition(latch.observe(.head,at:0) == nil)
        precondition(latch.observe(.head,at:0.2) == nil)
        precondition(latch.observe(.head,at:0.4) == .head)
        precondition(latch.observe(.head,at:4) == nil)
        for i in 0..<3 { precondition(latch.observe(nil,at:5+Double(i)) == nil) }
        precondition(latch.observe(.paw,at:8) == nil)
        precondition(latch.observe(.paw,at:8.2) == nil)
        precondition(latch.observe(.paw,at:8.4) == .paw)
        print("Touch policy assertions passed")
    }
}
