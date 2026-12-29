import Foundation
import ARKit
import Vision
import CoreVideo
import ImageIO
import simd

// Only immutable camera/depth buffers are retained for one off-main request.
// Image and depth use ARKit's original sensor coordinate system.
struct PetHandInput: @unchecked Sendable {
    let image: CVPixelBuffer
    let depth: CVPixelBuffer
    let confidence: CVPixelBuffer
    let intrinsics: simd_float3x3
    let worldFromCamera: simd_float4x4
    let timestamp: TimeInterval
    init?(_ frame: ARFrame) {
        guard case .normal = frame.camera.trackingState, let data = frame.sceneDepth,
              let confidence = data.confidenceMap else { return nil }
        image = frame.capturedImage
        depth = data.depthMap
        self.confidence = confidence
        intrinsics = frame.camera.intrinsics
        worldFromCamera = frame.camera.transform
        timestamp = frame.timestamp
    }
}

actor PetHandWorker {
    func sample(_ input: PetHandInput) -> PetHandSample? {
        guard !Task.isCancelled else { return nil }
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        do {
            // Both capturedImage and ARKit's intrinsics/depth use the unrotated
            // sensor buffer. Vision y is bottom-up; the depth map is top-down.
            try VNImageRequestHandler(cvPixelBuffer: input.image, orientation: .up, options: [:]).perform([request])
            guard !Task.isCancelled, let observation = request.results?.first,
                  let index = try? observation.recognizedPoint(.indexTip),
                  let palm = try? observation.recognizedPoint(.middleMCP),
                  let wrist = try? observation.recognizedPoint(.wrist),
                  let middle = try? observation.recognizedPoint(.middleTip),
                  index.confidence > 0.65, palm.confidence > 0.65, wrist.confidence > 0.60,
                  let finger3 = world(index.location, input),
                  let palm3 = world(palm.location, input) else { return nil }
            let separation = simd_distance(palm3, finger3)
            guard separation > 0.015, separation < 0.28 else { return nil }
            func d(_ a: CGPoint,_ b: CGPoint) -> CGFloat { hypot(a.x-b.x,a.y-b.y) }
            let open = middle.confidence > 0.6 && d(index.location,wrist.location) > d(palm.location,wrist.location)*1.25 &&
              d(middle.location,wrist.location) > d(palm.location,wrist.location)*1.25
            return PetHandSample(finger: finger3,palm: palm3,open: open)
        } catch { return nil }
    }
    
    private func world(_ point: CGPoint, _ input: PetHandInput) -> SIMD3<Float>? {
        let width = CVPixelBufferGetWidth(input.depth), height = CVPixelBufferGetHeight(input.depth)
        guard CVPixelBufferGetWidth(input.confidence) == width, CVPixelBufferGetHeight(input.confidence) == height,
              CVPixelBufferGetPixelFormatType(input.depth) == kCVPixelFormatType_DepthFloat32,
              point.x.isFinite, point.y.isFinite else { return nil }
        let x = Int(point.x * CGFloat(width)), y = Int((1-point.y)*CGFloat(height))
        guard x > 0, y > 0, x+1 < width, y+1 < height else { return nil }
        CVPixelBufferLockBaseAddress(input.depth, .readOnly)
        CVPixelBufferLockBaseAddress(input.confidence, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(input.confidence, .readOnly)
            CVPixelBufferUnlockBaseAddress(input.depth, .readOnly)
        }
        guard let raw = CVPixelBufferGetBaseAddress(input.depth), let conf = CVPixelBufferGetBaseAddress(input.confidence) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(input.depth), confStride = CVPixelBufferGetBytesPerRow(input.confidence)
        func depthAt(_ x: Int,_ y: Int) -> Float? {
            let confidence = conf.advanced(by: y*confStride+x).assumingMemoryBound(to: UInt8.self).pointee
            let d = raw.advanced(by: y*stride+x*4).assumingMemoryBound(to: Float.self).pointee
            return confidence >= 1 && d.isFinite && d >= 0.20 && d <= 4 ? d : nil
        }
        guard let center = depthAt(x,y) else { return nil }
        var samples = [Float]()
        for j in -1...1 { for i in -1...1 {
            if let v = depthAt(x+i,y+j), abs(v-center) < 0.075 { samples.append(v) }
        } }
        guard samples.count >= 6 else { return nil }
        samples.sort()
        let d = samples[samples.count/2]
        let u = Float(point.x)*Float(CVPixelBufferGetWidth(input.image))
        let v = Float(1-point.y)*Float(CVPixelBufferGetHeight(input.image))
        let k = input.intrinsics
        guard k.columns.0.x > 0, k.columns.1.y > 0 else { return nil }
        let camera = SIMD4<Float>((u-k.columns.2.x)*d/k.columns.0.x, -(v-k.columns.2.y)*d/k.columns.1.y, -d, 1)
        let p = input.worldFromCamera * camera
        return SIMD3<Float>(p.x,p.y,p.z)
    }
}
