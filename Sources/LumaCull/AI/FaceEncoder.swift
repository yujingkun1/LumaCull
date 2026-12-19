import Accelerate
import CoreGraphics
import CoreML
import Foundation
import Vision

/// Vision locates faces. SFace describes an aligned crop without inferring a person's name.
enum FaceEncoder {
    static let embeddingSize = 128
    private static let side = 112
    private static let predictionLock = NSLock()
    private static let model: MLModel? = {
        var url = Bundle.main.url(forResource: "SFace", withExtension: "mlmodel", subdirectory: "AI")
        #if DEBUG
        // swift test / swift run don't have an application resource bundle.
        if url == nil {
            let source = URL(fileURLWithPath: #filePath)
            let root = (0..<4).reduce(source) { path, _ in path.deletingLastPathComponent() }
            url = root.appendingPathComponent("Resources/AI/SFace.mlmodel")
        }
        #endif
        guard let url, let compiled = try? MLModel.compileModel(at: url) else { return nil }
        defer { try? FileManager.default.removeItem(at: compiled) }
        return try? MLModel(contentsOf: compiled)
    }()

    static var modelAvailable: Bool { model != nil }

    static func encode(_ face: VNFaceObservation, in image: CGImage) -> FaceVector? {
        let size = CGSize(width: image.width, height: image.height)
        let box = face.boundingBox
        guard face.confidence >= 0.5, min(box.width * size.width, box.height * size.height) >= 30,
              let landmarks = face.landmarks, let mapping = alignment(landmarks, in: size),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.concatenate(mapping)
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        guard let crop = ctx.makeImage(), let vector = predict(crop) ?? fallback(crop) else { return nil }
        let bounds = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !bounds.isEmpty else { return nil }
        return FaceVector(box: bounds, vector: vector)
    }

    private static func predict(_ crop: CGImage) -> [Float]? {
        guard let model, let input = try? MLFeatureValue(cgImage: crop, pixelsWide: side, pixelsHigh: side,
                                                         pixelFormatType: kCVPixelFormatType_32BGRA, options: nil),
              let features = try? MLDictionaryFeatureProvider(dictionary: ["face": input]) else { return nil }
        // MLModel's synchronous prediction API may not be called concurrently on one instance.
        predictionLock.lock()
        defer { predictionLock.unlock() }
        guard let output = try? model.prediction(from: features).featureValue(for: "fc1")?.multiArrayValue,
              output.count == embeddingSize else { return nil }
        return normalized((0..<embeddingSize).map { output[$0].floatValue })
    }

    private static func fallback(_ crop: CGImage) -> [Float]? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        let handler = VNImageRequestHandler(cgImage: crop)
        guard (try? handler.perform([request])) != nil, let print = request.results?.first,
              print.elementType == .float, print.elementCount == 768 else { return nil }
        return normalized(print.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
    }

    static func normalized(_ vector: [Float]) -> [Float]? {
        guard !vector.isEmpty else { return nil }
        let length = sqrt(vDSP.dot(vector, vector))
        guard length.isFinite, length > 0.00001 else { return nil }
        return vDSP.divide(vector, length)
    }

    /// Five-point least-squares similarity transform. Both Vision landmarks and this
    /// Quartz context use bottom-left origins. Reflect only the canonical target.
    private static func alignment(_ landmarks: VNFaceLandmarks2D, in size: CGSize) -> CGAffineTransform? {
        guard let left = landmarks.leftEye?.pointsInImage(imageSize: size), !left.isEmpty,
              let right = landmarks.rightEye?.pointsInImage(imageSize: size), !right.isEmpty,
              let nose = landmarks.noseCrest?.pointsInImage(imageSize: size), nose.count >= 4,
              let mouth = landmarks.outerLips?.pointsInImage(imageSize: size), mouth.count > 1 else { return nil }

        func center(_ points: [CGPoint]) -> CGPoint {
            let n = CGFloat(points.count)
            return CGPoint(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
        }

        let eye1 = center(left), eye2 = center(right)
        func alongEyes(_ point: CGPoint) -> CGFloat {
            point.x * (eye2.x - eye1.x) + point.y * (eye2.y - eye1.y)
        }
        let corners = mouth.sorted { alongEyes($0) < alongEyes($1) }
        let src = [eye1, eye2, nose[3], corners[0], corners[corners.count - 1]]
        let dst = [
            CGPoint(x: 38.295, y: 112 - 51.696), CGPoint(x: 73.532, y: 112 - 51.501),
            CGPoint(x: 56.025, y: 112 - 71.737), CGPoint(x: 41.549, y: 112 - 92.366),
            CGPoint(x: 70.730, y: 112 - 92.204)
        ]
        let p = center(src), q = center(dst)
        var denom: CGFloat = 0, a: CGFloat = 0, b: CGFloat = 0
        for (source, target) in zip(src, dst) {
            let x = source.x - p.x, y = source.y - p.y
            let u = target.x - q.x, v = target.y - q.y
            a += x * u + y * v
            b += x * v - y * u
            denom += x * x + y * y
        }
        guard denom > 1 else { return nil }
        a /= denom
        b /= denom
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: q.x - a * p.x + b * p.y,
                                 ty: q.y - b * p.x - a * p.y)
    }
}
