import CoreGraphics
import Foundation
import Testing
@testable import LumaCull

@Suite("On-device image analysis")
struct AITests {
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func face(_ dimension: Int, size: CGFloat = 0.15, shift: Float = 0) -> FaceVector {
        var vector = [Float](repeating: 0, count: 128)
        vector[dimension] = 1
        vector[127] = shift
        return FaceVector(box: CGRect(x: 0.05 + CGFloat(dimension) * 0.25, y: 0.4,
                                      width: size, height: size), vector: vector)
    }

    private func item(_ score: Int, faces: [FaceVector] = [], descriptor: Data = Data()) -> Analysis {
        Analysis(score: score, portrait: !faces.isEmpty, landscape: false, reasons: [],
                 faces: faces, descriptor: descriptor)
    }

    private func raster(_ lightness: CGFloat, details: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: lightness, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        if details {
            context.setFillColor(gray: 0.8, alpha: 1)
            for i in stride(from: 0, to: 320, by: 13) {
                context.fill(CGRect(x: i, y: 32, width: 4, height: 160))
            }
        }
        return try #require(context.makeImage())
    }

    @Test("The bundled model compiles on this Mac and Vision produces a cacheable result")
    func localModels() throws {
        #if DEBUG
        #expect(FaceEncoder.modelAvailable)
        #endif
        let result = try LocalVision.analyze(raster(0.34, details: true))
        #expect((0...100).contains(result.score))
        #expect(!result.reasons.isEmpty)
        let encoded = try PropertyListEncoder().encode(result)
        let restored = try PropertyListDecoder().decode(Analysis.self, from: encoded)
        #expect(restored.descriptor == result.descriptor)
        #expect(ScenePrint(restored.descriptor)?.features?.count == 768)
    }

    @Test("Near-duplicates share the highest-quality keeper across unsorted input and dates")
    func scenes() throws {
        let p = try PixelSample(raster(0.35, details: true))
        let q = try PixelSample(raster(0.36, details: true))
        let blank = try PixelSample(raster(1))
        #expect(p.sharpness > blank.sharpness)
        #expect(p.exposure > blank.exposure)
        let a = ScenePrint.make(p, feature: nil)
        let b = ScenePrint.make(q, feature: nil)
        #expect(a != b)
        let groups = LocalVision.groups([
            ("weak", item(50, descriptor: a), epoch),
            ("copy", item(55, descriptor: a), epoch.addingTimeInterval(86400)),
            ("other", item(80, descriptor: ScenePrint.make(blank, feature: nil)), epoch),
            ("best", item(90, descriptor: b), epoch.addingTimeInterval(1)),
            ("broken", item(100, descriptor: Data([1, 2])), epoch),
            ("broken2", item(100, descriptor: Data([1, 2])), epoch),
            ("weak", item(50, descriptor: a), epoch)
        ])
        #expect(groups.map(\.ids) == [["best", "copy", "weak"]])
    }

    @Test("Each person can find group photos. Better covers do not change names")
    func groupPhoto() throws {
        let group = ("group", item(60, faces: [face(0), face(1)]), epoch)
        let individual = ("single", item(95, faces: [face(0, size: 0.35, shift: 0.22)]),
                          epoch.addingTimeInterval(1))
        let third = ("other", item(72, faces: [face(2)]), epoch)
        let original = LocalVision.people([group])
        let people = LocalVision.people([individual, group, third, group])
        #expect(people.count == 3)
        let match = try #require(people.first)
        #expect(match.members == ["group", "single"])
        #expect(match.cover == "single")
        #expect(match.box.width == 0.35)
        #expect(original.map(\.id).contains(match.id))
        #expect(people.map(\.id) == LocalVision.people([third, group, individual]).map(\.id))
        #expect(people.filter { $0.members.contains("group") }.count == 2)
    }

    @Test("Two similar faces in a single frame cannot erase one another")
    func distinctSubjects() {
        let invalid = FaceVector(box: CGRect(x: 0, y: 0, width: 0.1, height: 0.1),
                                 vector: [Float](repeating: 0, count: 128))
        let people = LocalVision.people([("group", item(75, faces: [face(0), face(0, shift: 0.03), invalid]), epoch)])
        #expect(people.count == 2)
        #expect(Set(people.map(\.id)).count == 2)
    }
}
