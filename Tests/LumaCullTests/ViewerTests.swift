import Testing
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
@testable import LumaCull

private struct ViewerFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LumaViewer-" + UUID().uuidString)

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func asset(_ file: String, video: Bool = false) -> Asset {
        let entry = DiskFile(url: root.appendingPathComponent(file), bytes: 100, modified: Date(), inode: 0, device: 0)
        return Asset(id: UUID().uuidString, kind: video ? .video : .photo, files: [entry], rawURL: nil, date: Date())
    }

    func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 160, height: 80, bitsPerComponent: 8,
                                             bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 80))
        return try #require(context.makeImage())
    }

    func photo() throws -> Asset {
        let input = asset("Portrait.jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(input.url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exif: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: "2024:02:29 22:09:00",
            kCGImagePropertyExifOffsetTimeOriginal: "+08:00",
            kCGImagePropertyExifExposureTime: 1.0 / 250.0,
            kCGImagePropertyExifISOSpeedRatings: [200],
            kCGImagePropertyExifLensModel: "50mm"
        ]
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test body"]
        ]
        CGImageDestinationAddImage(destination, try image(), props as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return input
    }

    func video() async throws -> Asset {
        let input = asset("Movie.mov", video: true)
        let writer = try AVAssetWriter(outputURL: input.url, fileType: .mov)
        let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 128, AVVideoHeightKey: 64
        ])
        track.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0)
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: nil)
        writer.add(track)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var pixelBuffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 128, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer) == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 127, CVPixelBufferGetDataSize(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for frame in 0..<2 {
            for _ in 0..<100 where !track.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(adapter.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 2)))
        }
        track.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return input
    }
}

@Suite("Local media previews")
struct ViewerTests {
    @Test("Orient JPEG and read camera, lens, shutter speed and original time zone")
    func photoMetadata() async throws {
        let f = try ViewerFixture()
        defer { f.cleanup() }
        let asset = try f.photo()
        let info = await Preview.info(asset)
        #expect(info.width == 80 && info.height == 160)
        #expect(info.camera == "Test body")
        #expect(info.lens == "50mm")
        #expect(info.exposure?.contains("1/250 s") == true)
        #expect(info.exposure?.contains("ISO 200") == true)
        #expect(info.captureDate == ISO8601DateFormatter().date(from: "2024-02-29T14:09:00Z"))
        let result = await Preview.image(asset, maxPixel: 1280)
        let image = try #require(result)
        #expect(image.width == 80 && image.height == 160)
        let cached = await Preview.image(asset, maxPixel: 1280)
        #expect(cached === image)
    }

    @Test("Read the oriented video size and decode an upright poster")
    func videoPoster() async throws {
        let f = try ViewerFixture()
        defer { f.cleanup() }
        let asset = try await f.video()
        let info = await Preview.info(asset)
        #expect(info.width == 64 && info.height == 128)
        #expect(abs((info.duration ?? 0) - 1) < 0.05)
        let result = await Preview.image(asset, maxPixel: 1280)
        let image = try #require(result)
        #expect(image.width == 64 && image.height == 128)
    }

    @Test("Return no frame for cancelled requests or damaged input")
    func cancel() async throws {
        let f = try ViewerFixture()
        defer { f.cleanup() }
        let valid = try f.photo()
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await Preview.image(valid, maxPixel: 1280)
        }.value
        #expect(cancelled == nil)
        let broken = f.asset("broken.jpg")
        try Data("corrupt".utf8).write(to: broken.url)
        let invalid = await Preview.image(broken, maxPixel: 1280)
        #expect(invalid == nil)
    }

    @Test("Bound the disk cache and invalidate old results after a clear")
    func cacheLimit() async throws {
        let f = try ViewerFixture()
        defer { f.cleanup() }
        let folder = f.root.appendingPathComponent("thumbnails")
        let cache = PreviewCache(directory: folder, countLimit: 2)
        let image = try f.image()
        let old = cache.generation
        for key in ["one", "two", "three"] { cache.remember(image, key: key, persist: true, generation: old) }
        for _ in 0..<100 {
            if cache.diskImage("three", maxPixel: 80, generation: old) != nil,
               cache.diskImage("one", maxPixel: 80, generation: old) == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(cache.diskImage("two", maxPixel: 80, generation: old)?.width == 80)
        #expect(cache.diskImage("three", maxPixel: 80, generation: old)?.width == 80)
        #expect(cache.diskImage("one", maxPixel: 80, generation: old) == nil)
        cache.clear()
        cache.remember(image, key: "stale", persist: true, generation: old)
        #expect(cache.image("stale") == nil)
        #expect(cache.image("three") == nil)
        #expect(cache.diskImage("three", maxPixel: 80, generation: old) == nil)
    }
}
