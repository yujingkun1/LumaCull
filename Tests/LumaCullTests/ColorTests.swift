import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LumaCull

private func colorBitmap(width: Int = 180, height: Int = 120) throws -> CGContext {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    return try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: space, bitmapInfo: format))
}

private func colorSample(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) throws -> CGImage {
    let canvas = try colorBitmap()
    canvas.setFillColor(red: r, green: g, blue: b, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
    return try #require(canvas.makeImage())
}

private func channels(_ image: CGImage) throws -> [Int] {
    let canvas = try colorBitmap(width: 1, height: 1)
    canvas.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    defer { withExtendedLifetime(canvas) {} }
    let bytes = try #require(canvas.data).assumingMemoryBound(to: UInt8.self)
    return (0..<3).map { Int(bytes[$0]) }
}

@Suite("Light color grading")
struct ColorTests {
    @Test("Native preset catalog, normalized histogram and subject-specific suggestions")
    func guide() throws {
        let looks = try Grading.looks()
        #expect(looks.count >= 14)
        #expect(Set(looks.map(\.id)).count == looks.count)
        #expect(looks.first { $0.id == "neutral" }?.params == Grade())
        let ai = Analysis(score: 85, portrait: true, landscape: false, reasons: [], faces: [], descriptor: Data())
        let dark = Grading.guide(try colorSample(0.08, 0.08, 0.08), ai: ai, looks: looks)
        #expect(dark.histogram.count == 64)
        #expect(dark.histogram.max() == 1)
        #expect(dark.histogram.firstIndex(of: 1) == 5)
        #expect(dark.suggestion.ev > 0 && dark.suggestion.shadows > 0)
        #expect(dark.ids.count == 3)
        #expect(Set(dark.ids).count == 3)
        #expect(!dark.ids.contains("neutral"))
        #expect((2...4).contains(dark.tips.count))
        let portrait = looks.first { $0.id == dark.ids.first }
        #expect(portrait?.tags.contains("portrait") == true)
        let scenic = Analysis(score: 90, portrait: false, landscape: true, reasons: [], faces: [], descriptor: Data())
        let bright = Grading.guide(try colorSample(0.97, 0.97, 0.97), ai: scenic, looks: looks)
        let landscape = looks.first { $0.id == bright.ids.first }
        #expect(landscape?.tags.contains("landscape") == true)
        #expect(bright.suggestion.ev < 0 && bright.suggestion.highlights < 0)
        #expect(bright.histogram.lastIndex(of: 1) == 61)
    }

    @Test("Face measurements prioritize backlit subjects over global brightness")
    func backlitFace() throws {
        let canvas = try colorBitmap()
        canvas.setFillColor(gray: 0.77, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 180, height: 120))
        canvas.setFillColor(gray: 0.16, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 45, height: 120))
        let face = FaceVector(box: CGRect(x: 0, y: 0.25, width: 0.25, height: 0.5), vector: [])
        let ai = Analysis(score: 80, portrait: true, landscape: false, reasons: [], faces: [face], descriptor: Data())
        let image = try #require(canvas.makeImage())
        let guide = Grading.guide(image, ai: ai, looks: try Grading.looks())
        #expect(guide.suggestion.shadows >= 18)
        #expect(guide.tips.joined().contains("面部比背景暗"))
    }

    @Test("sRGB values, 0–100% blend, achromatic conversion and invalid input bounds")
    func colorMath() throws {
        let source = try colorSample(0.6, 0.3, 0.2)
        let original = try channels(source)
        let off = try Grading.render(source, grade: Grade(warmth: 100), strength: 0)
        #expect(off === source)
        let ev = try Grading.render(source, grade: Grade(ev: 1), strength: 1)
        let full = try channels(ev)
        let half = try channels(Grading.render(source, grade: Grade(ev: 1), strength: 0.5))
        for index in 0..<3 {
            let reference = Double(original[index]) * exp2(1.0 / 2.2)
            #expect(abs(Double(full[index]) - reference) < 2)
            #expect(abs(half[index] * 2 - original[index] - full[index]) <= 2)
        }
        let mono = try channels(Grading.render(source, grade: Grade(saturation: -100), strength: 1))
        #expect(abs(mono[0] - mono[2]) <= 1)
        #expect(abs(mono[0] - mono[1]) <= 1)
        let warm = try channels(Grading.render(source, grade: Grade(warmth: 50), strength: 1))
        #expect(warm[0] > original[0] && warm[2] < original[2])
        let invalid = try Grading.render(source, grade: Grade(ev: .infinity, tint: .nan), strength: 3)
        #expect(invalid === source)
    }

    @Test("Camera orientation, sRGB profile, batch collision handling and preservation of both originals")
    func export() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let jpeg = folder.appendingPathComponent("DSC_1.JPG")
        let raw = folder.appendingPathComponent("DSC_1.NEF")
        let writer = try #require(CGImageDestinationCreateWithURL(jpeg as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties = [kCGImagePropertyOrientation: 6] as CFDictionary
        CGImageDestinationAddImage(writer, try colorSample(0.5, 0.4, 0.2), properties)
        #expect(CGImageDestinationFinalize(writer))
        let sourceData = try Data(contentsOf: jpeg)
        try Data("raw".utf8).write(to: raw, options: .withoutOverwriting)
        let shots = try LibraryIO.scan(folder, recursive: false, progress: { _ in })
        let pair = try #require(shots.first)
        #expect(pair.isPair)
        let grade = Grade(ev: 0.2, contrast: 12, shadows: 14)
        async let a = Grading.save(pair, grade: grade, strength: 1, name: "../电影", into: folder)
        async let b = Grading.save(pair, grade: grade, strength: 1, name: "../电影", into: folder)
        let outputs = try await [a, b]
        #expect(Set(outputs).count == 2)
        for file in outputs {
            #expect(file.deletingLastPathComponent().path == folder.path)
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(props[kCGImagePropertyPixelWidth] as? Int == 120)
            #expect(props[kCGImagePropertyPixelHeight] as? Int == 180)
            #expect((props[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true)
        }
        #expect(try Data(contentsOf: jpeg) == sourceData)
        #expect(try Data(contentsOf: raw) == Data("raw".utf8))
        #expect(try fm.contentsOfDirectory(atPath: folder.path).count == 4)
        let framed = try await Grading.save(pair, grade: grade, strength: 1, name: "相机签名", into: folder,
                                             frame: .signature, fields: FrameFields(caption: "日常"))
        let framedSource = try #require(CGImageSourceCreateWithURL(framed as CFURL, nil))
        let framedImage = try #require(CGImageSourceCreateImageAtIndex(framedSource, 0, nil))
        #expect(framedImage.width == 120)
        #expect(framedImage.height == 180 + 13 + 7)
        try Data("changed".utf8).write(to: jpeg)
        await #expect(throws: (any Error).self) {
            try await Grading.save(pair, grade: grade, strength: 1, name: "stale", into: folder)
        }
    }
}

@Suite("Photo frames")
struct FrameTests {
    private var item: Asset {
        let file = DiskFile(url: URL(fileURLWithPath: "/synthetic/test.jpg"), bytes: 16,
                            modified: .distantPast, inode: 1, device: 1)
        return Asset(id: "frame-test", kind: .photo, files: [file], rawURL: nil, date: .distantPast)
    }

    private var info: MediaInfo {
        MediaInfo(captureDate: Date(timeIntervalSince1970: 1_700_000_000), width: 1000, height: 650,
                  make: "NIKON CORPORATION", camera: "NIKON Z 8", lens: "NIKKOR Z 14-24mm f/2.8 S",
                  exposure: "24 mm  ·  ƒ/8.0  ·  1/80 s  ·  ISO 64")
    }

    private func source() throws -> CGImage {
        let bitmap = try colorBitmap(width: 1000, height: 650)
        bitmap.setFillColor(red: 0.19, green: 0.5, blue: 0.83, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        return try #require(bitmap.makeImage())
    }

    @Test("All eight designs retain the picture and add a dedicated custom text band")
    func designs() throws {
        let image = try source()
        let custom = FrameFields(location: "杭州 · 西湖", author: "摄影署名", caption: String(repeating: "人与自然", count: 100))
        let off = try Matting.render(image, frame: .none, asset: item, info: info, fields: custom)
        #expect(off === image)
        var dimensions: Set<String> = []
        for frame in FrameDesign.allCases where frame != .none {
            let plain = try Matting.render(image, frame: frame, asset: item, info: info)
            let mounted = try Matting.render(image, frame: frame, asset: item, info: info, fields: custom)
            #expect(plain.width >= image.width && plain.height >= image.height)
            #expect(plain.width == mounted.width)
            #expect(mounted.height == plain.height + 58)
            let patch = try #require(mounted.cropping(to: CGRect(x: 450, y: 300, width: 50, height: 50)))
            let rgb = try channels(patch)
            #expect(abs(rgb[0] - 48) <= 2)
            #expect(abs(rgb[1] - 128) <= 2)
            #expect(abs(rgb[2] - 212) <= 2)
            dimensions.insert("\(plain.width)×\(plain.height)")
        }
        #expect(dimensions.count == 8)
    }

    @Test("Each metadata switch and custom string affects the rendered text")
    func fields() throws {
        let image = try source()
        let custom = FrameFields(location: "杭州", author: "署名", caption: "日落")
        func raster(_ fields: FrameFields, _ metadata: MediaInfo) throws -> Data {
            let result = try Matting.render(image, frame: .signature, asset: item, info: metadata, fields: fields)
            let data = try #require(result.dataProvider?.data)
            return data as Data
        }
        let reference = try raster(custom, info)
        let switches: [WritableKeyPath<FrameFields, Bool>] = [
            \.brand, \.camera, \.lens, \.focal, \.aperture, \.shutter, \.iso, \.date
        ]
        for path in switches {
            var disabled = custom
            disabled[keyPath: path] = false
            let changed = try raster(disabled, info) != reference
            #expect(changed)
        }
        for path in [\FrameFields.location, \.author, \.caption] {
            var edited = custom
            edited[keyPath: path] = "other"
            let changed = try raster(edited, info) != reference
            #expect(changed)
        }
        let blank = FrameFields(brand: false, camera: false, lens: false, focal: false,
                                aperture: false, shutter: false, iso: false, date: false)
        let hidden = try raster(blank, info)
        let absent = try raster(FrameFields(), MediaInfo())
        let identical = hidden == absent
        #expect(identical)
        let unknown = try raster(FrameFields(), MediaInfo(lens: "Sony 0mm F0.0"))
        let suppressed = unknown == absent
        #expect(suppressed)
    }
}
