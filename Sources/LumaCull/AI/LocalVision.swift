import CoreGraphics
import Foundation
import Vision

/// Synchronous by design. The indexing scheduler supplies upright downsampled images
/// on a bounded number of workers. No Vision objects live past the autorelease pool.
enum LocalVision {
    private static let scenery: Set<String> = [
        "aurora", "beach", "canyon", "cityscape", "cliff", "coral_reef", "creek", "desert",
        "forest", "geyser", "glacier", "harbour", "hill", "iceberg", "island", "jungle",
        "lake", "mountain", "night_sky", "ocean", "rainbow", "rice_field", "river",
        "sand_dune", "shore", "sunset_sunrise", "volcano", "water_body", "waterfall", "wetland"
    ]

    static func analyze(_ image: CGImage) throws -> Analysis {
        try autoreleasepool {
            let sample = try PixelSample(image)
            let handler = VNImageRequestHandler(cgImage: image)
            let aesthetics = VNCalculateImageAestheticsScoresRequest()
            let categories = VNClassifyImageRequest()
            categories.revision = VNClassifyImageRequestRevision2
            let landmarks = VNDetectFaceLandmarksRequest()
            let feature = VNGenerateImageFeaturePrintRequest()
            feature.revision = VNGenerateImageFeaturePrintRequestRevision2
            feature.imageCropAndScaleOption = .scaleFill
            // Vision can share work between the classifier and image-feature requests.
            let requests = [aesthetics, categories, landmarks, feature] as [VNRequest]
            do {
                try handler.perform(requests)
            } catch {
                // Isolate failures (e.g. a system model unavailable on this Mac).
                // Never cache an all-technical result as a successful Vision analysis.
                var succeeded = false
                for request in requests {
                    if (try? handler.perform([request])) != nil { succeeded = true }
                }
                if !succeeded { throw error }
            }
            let observations = (landmarks.results ?? []).filter { $0.confidence >= 0.5 }
            let vectors = observations.compactMap { FaceEncoder.encode($0, in: image) }
            let labels = categories.results ?? []
            let people = labels.contains { $0.identifier == "people" && $0.confidence >= 0.32 }
            let portrait = !observations.isEmpty || people
            // A travel portrait can also be a landscape. Avoid treating every non-face as scenery.
            let scenic = labels.contains { scenery.contains($0.identifier) && $0.confidence >= 0.20 }
            let outdoor = labels.contains { $0.identifier == "outdoor" && $0.confidence >= 0.55 }
            let context = labels.contains {
                ["sky", "snow", "vegetation", "rocks", "foliage", "tree", "trail"].contains($0.identifier)
                    && $0.confidence >= 0.25
            }
            let faces = captureQuality(observations, with: handler)
            let (score, reasons) = rating(sample, aesthetic: aesthetics.results?.first, faceQuality: faces)
            let descriptor = ScenePrint.make(sample, feature: feature.results?.first)
            return Analysis(score: score, portrait: portrait, landscape: scenic || (outdoor && context && !portrait),
                            reasons: reasons, faces: vectors, descriptor: descriptor)
        }
    }

    private static func captureQuality(_ faces: [VNFaceObservation], with handler: VNImageRequestHandler) -> Float? {
        guard !faces.isEmpty else { return nil }
        let request = VNDetectFaceCaptureQualityRequest()
        request.inputFaceObservations = faces
        guard (try? handler.perform([request])) != nil else { return nil }
        let scores = (request.results ?? []).compactMap { $0.faceCaptureQuality }
        guard !scores.isEmpty else { return nil }
        return scores.reduce(0, +) / Float(scores.count)
    }

    private static func rating(_ sample: PixelSample, aesthetic: VNImageAestheticsScoresObservation?,
                               faceQuality: Float?) -> (Int, [String]) {
        let beauty = ((aesthetic?.overallScore ?? 0) + 1) * 0.5
        var score = 0.62 * beauty + 0.23 * sample.sharpness + 0.15 * sample.exposure
        var comments = [String]()
        if let faceQuality {
            score += (faceQuality - 0.55) * 0.16
            if faceQuality > 0.68 { comments.append("人脸清晰") }
            if faceQuality < 0.27 { comments.append("人脸细节偏弱") }
        }
        if aesthetic?.isUtility == true {
            score -= 0.08
            comments.append("偏记录用途")
        }
        if sample.shadowRatio > 0.33 { comments.append("暗部偏多") }
        if sample.highlightRatio > 0.33 { comments.append("高光偏多") }
        if sample.sharpness < 0.3 { comments.append("细节偏软") }
        if beauty > 0.81 { comments.append("美感评分高") }
        if sample.sharpness > 0.80 { comments.append("细节清晰") }
        if sample.exposure > 0.89 { comments.append("曝光均衡") }
        if comments.isEmpty { comments.append("综合评分中等") }
        return (Int((min(1, max(0, score)) * 100).rounded()), Array(comments.prefix(3)))
    }
}

/// One small raster for both technical scoring and spatial colour comparison.
struct PixelSample {
    let shadowRatio: Float
    let highlightRatio: Float
    let sharpness: Float
    let exposure: Float
    let colors: [UInt8]
    let edgeHash: UInt64

    init(_ image: CGImage) throws {
        let side = 32, width = 9 * side, height = 8 * side
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let memory = context.data else { throw CocoaError(.fileReadCorruptFile) }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        defer { withExtendedLifetime(context) {} }
        let pixels = memory.assumingMemoryBound(to: UInt8.self)
        var luma = [Int](repeating: 0, count: width * height)
        var rgb = [Int](repeating: 0, count: 9 * 8 * 3)
        var shadow = 0, highlight = 0, sum = 0
        for y in 0..<height {
            for x in 0..<width {
                let position = y * width + x
                let p = position * 4
                let tile = (y / side * 9 + x / side) * 3
                let r = Int(pixels[p]), g = Int(pixels[p+1]), b = Int(pixels[p+2])
                rgb[tile] += r
                rgb[tile+1] += g
                rgb[tile+2] += b
                let value = (54 * r + 183 * g + 19 * b) >> 8
                luma[position] = value
                sum += value
                if value < 9 { shadow += 1 }
                if value > 246 { highlight += 1 }
            }
        }
        let count = Float(width * height)
        shadowRatio = Float(shadow) / count
        highlightRatio = Float(highlight) / count
        let bias = max(0, abs(Float(sum) / count - 127.5) - 53) / 75
        exposure = max(0, 1 - 0.8 * (shadowRatio + highlightRatio) - 0.5 * bias)
        // Limit the impact of noise and avoid rewarding every extra edge in textured scenes.
        var energy = 0
        for y in 1..<(height - 1) {
            for i in (y * width + 1)..<((y + 1) * width - 1) {
                let laplacian = 4 * luma[i] - luma[i-1] - luma[i+1] - luma[i-width] - luma[i+width]
                energy += min(laplacian * laplacian, 90 * 90)
            }
        }
        sharpness = 1 - exp(-sqrt(Float(energy) / count) / 14)
        colors = rgb.map { UInt8($0 / (side * side)) }
        var hash: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                let i = (y * 9 + x) * 3
                let diff = rgb[i] + 2 * rgb[i+1] + rgb[i+2] - rgb[i+3] - 2 * rgb[i+4] - rgb[i+5]
                hash = (hash << 1) | (diff > 0 ? 1 : 0)
            }
        }
        edgeHash = hash
    }
}
