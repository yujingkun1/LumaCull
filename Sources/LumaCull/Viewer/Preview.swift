import Foundation
import ImageIO
import CoreImage
import AVFoundation

enum Preview {
    // Reserve the large-image lane for the viewer and its immediate neighbours. Scanning,
    // Vision, and the contact sheet must not queue hundreds of jobs ahead of a keystroke.
    private static let detail = DecodeLane("detail", width: 2, qos: .userInitiated)
    private static let develop = DecodeLane("raw", width: 1, qos: .userInitiated)
    private static let grid = DecodeLane("grid", width: 3, qos: .userInitiated)
    private static let analysis = DecodeLane("analysis", width: 2, qos: .utility)
    private static let properties = DecodeLane("metadata", width: 2, qos: .utility)
    private static let movies = MovieSlots(2)
    private static let movieProperties = MovieSlots(2)
    private static let cache = PreviewCache()
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    static let maximumSide = 12_288

    static func clearCache() { cache.clear() }

    static func cached(_ asset: Asset, side: Int, raw: Bool = false) -> CGImage? {
        cache.image("\(side)|\(raw)|\(asset.id)")
    }

    static func image(_ asset: Asset, maxPixel: Int, raw: Bool = false) async -> CGImage? {
        guard !Task.isCancelled, !asset.files.isEmpty, maxPixel > 0 else { return nil }
        let side = min(maxPixel, maximumSide)
        let fullRaw = raw && asset.rawURL != nil && asset.kind == .photo
        let thumb = side <= 640 && !fullRaw
        let generation = cache.generation
        let key = "\(side)|\(fullRaw)|\(asset.id)"
        if let result = cache.image(key) { return result }

        let lane = fullRaw || side > 4096 ? develop : (thumb ? grid : (side > 1536 ? detail : analysis))
        let result: CGImage? = await lane.run {
            if let found = cache.image(key) { return found }
            if thumb, let stored = cache.diskImage(key, maxPixel: side, generation: generation) {
                cache.remember(stored, key: key, persist: false, generation: generation)
                return stored
            }
            guard asset.kind == .photo else { return nil }
            let rendered: CGImage?
            if fullRaw, let rawURL = asset.rawURL {
                // Don't silently pass off a JPEG preview as developed RAW.
                rendered = renderRaw(rawURL, side: side)
            } else {
                rendered = still(asset, side: side)
            }
            if let rendered { cache.remember(rendered, key: key, persist: thumb, generation: generation) }
            return rendered
        }
        if result != nil || asset.kind != .video || Task.isCancelled { return result }
        return await movies.perform {
            if let found = cache.image(key) { return found }
            guard let frame = await movieFrame(asset.url, side: side), !Task.isCancelled else { return nil }
            cache.remember(frame, key: key, persist: thumb, generation: generation)
            return frame
        }
    }

    static func info(_ asset: Asset) async -> MediaInfo {
        guard !Task.isCancelled, !asset.files.isEmpty else { return MediaInfo() }
        if let cached = cache.info(asset.id) { return cached }
        let generation = cache.generation
        let value: MediaInfo?
        switch asset.kind {
        case .photo:
            value = await properties.run { photoInfo(asset) }
        case .video:
            value = await movieProperties.perform { await movieInfo(asset.url) }
        }
        guard !Task.isCancelled, let value else { return MediaInfo() }
        if value.width > 0 || value.captureDate != nil || value.duration != nil {
            cache.remember(value, id: asset.id, generation: generation)
        }
        return value
    }

    private static func still(_ asset: Asset, side: Int) -> CGImage? {
        for file in asset.files {
            let isRaw = file.url == asset.rawURL
            guard let source = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions) else {
                if isRaw, let developed = renderRaw(file.url, side: side) { return developed }
                continue
            }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let options: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side
            ]
            // Camera RAWs commonly contain a full-resolution, in-camera JPEG. For ordinary
            // JPEGs, however, the EXIF thumbnail is often 160 px and unusable for judging focus.
            if isRaw {
                let embedded = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
                if let embedded, max(embedded.width, embedded.height) >= side - 2 {
                    return embedded
                }
                if let embedded, let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] {
                    let full = max(props[kCGImagePropertyPixelWidth] as? Int ?? 0,
                                   props[kCGImagePropertyPixelHeight] as? Int ?? 0)
                    if full > 0 && max(embedded.width, embedded.height) >= full * 98 / 100 { return embedded }
                }
                if let developed = renderRaw(file.url, side: side) { return developed }
                if let embedded { return embedded }
            }
            var resize = options
            resize[kCGImageSourceCreateThumbnailFromImageAlways] = true
            if let image = CGImageSourceCreateThumbnailAtIndex(source, index, resize as CFDictionary) {
                return image
            }
        }
        return nil
    }

    private static func renderRaw(_ url: URL, side: Int) -> CGImage? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        let size = filter.nativeSize
        guard size.width > 0, size.height > 0 else { return nil }
        filter.scaleFactor = Float(min(1, CGFloat(side) / max(size.width, size.height)))
        guard let output = filter.outputImage, !output.extent.isEmpty, !output.extent.isInfinite else { return nil }
        // Core Image can round the crop out by one pixel, or the decoder may ignore the scale.
        let ratio = min(1, CGFloat(side) / max(output.extent.width, output.extent.height))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        let bounds = CGRect(x: scaled.extent.minX, y: scaled.extent.minY,
                            width: min(CGFloat(side), scaled.extent.width.rounded()),
                            height: min(CGFloat(side), scaled.extent.height.rounded()))
        return context.createCGImage(scaled, from: bounds, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.displayP3), deferred: false)
    }

    static func movie(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
    }

    private static func movieFrame(_ url: URL, side: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: movie(url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        return await withTaskCancellationHandler {
            for time in [CMTime(seconds: 0.25, preferredTimescale: 600), .zero] {
                guard !Task.isCancelled else { return nil }
                if let image = try? await generator.image(at: time).image { return image }
            }
            return nil
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
    }

    private static func movieInfo(_ url: URL) async -> MediaInfo {
        let movie = movie(url)
        var info = MediaInfo()
        if let seconds = try? await movie.load(.duration).seconds, seconds.isFinite, seconds >= 0 {
            info.duration = seconds
        }
        guard !Task.isCancelled else { return info }
        if let track = try? await movie.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let oriented = CGRect(origin: .zero, size: size).applying(transform)
            if oriented.width.isFinite, oriented.height.isFinite, oriented.width < 1_000_000, oriented.height < 1_000_000 {
                info.width = Int(oriented.width.rounded())
                info.height = Int(oriented.height.rounded())
            }
        }
        if let creation = try? await movie.load(.creationDate) {
            info.captureDate = try? await creation.load(.dateValue)
            if info.captureDate == nil, let string = try? await creation.load(.stringValue) {
                info.captureDate = ISO8601DateFormatter().date(from: string)
            }
        }
        if let model = try? await movie.load(.commonMetadata).first(where: { $0.identifier == .commonIdentifierModel }) {
            info.camera = try? await model.load(.stringValue)
        }
        return info
    }

    private static func photoInfo(_ asset: Asset) -> MediaInfo {
        var info = MediaInfo()
        for file in asset.files {
            guard let source = CGImageSourceCreateWithURL(file.url as CFURL, sourceOptions),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any] else { continue }
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
            if info.width == 0 || info.height == 0 {
                let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
                let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
                let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
                info.width = rotated ? h : w
                info.height = rotated ? w : h
            }
            info.make = info.make ?? clean(tiff[kCGImagePropertyTIFFMake])
            info.camera = info.camera ?? clean(tiff[kCGImagePropertyTIFFModel])
            info.lens = info.lens ?? clean(exif[kCGImagePropertyExifLensModel]) ?? clean(aux?[kCGImagePropertyExifAuxLensModel])
            if info.lens?.range(of:#"(?i)(?:^|\s)0(?:\.0+)?\s*mm\b|manual lens no cpu|unknown lens|^n/?a$"#,options:.regularExpression) != nil {
                info.lens = nil
            }
            info.exposure = info.exposure ?? exposure(exif)
            let original = date(exif[kCGImagePropertyExifDateTimeOriginal],
                                offset: exif[kCGImagePropertyExifOffsetTimeOriginal],
                                subsecond: exif[kCGImagePropertyExifSubsecTimeOriginal])
            if let original {
                if info.captureDate == nil || file.url == asset.url { info.captureDate = original }
                if info.make != nil, info.camera != nil, info.exposure != nil, info.lens != nil { break }
            }
            // Some edited JPEGs have been stripped of their EXIF. Try the paired RAW for
            // the original capture timestamp before settling for TIFF modification time.
            info.captureDate = info.captureDate
                ?? date(exif[kCGImagePropertyExifDateTimeDigitized], offset: exif[kCGImagePropertyExifOffsetTimeDigitized])
                ?? date(tiff[kCGImagePropertyTIFFDateTime], offset: exif[kCGImagePropertyExifOffsetTime])
        }
        return info
    }

    private static func clean(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let result = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty || result.allSatisfy({ $0 == "-" }) ? nil : result
    }

    private static func date(_ value: Any?, offset: Any?, subsecond: Any? = nil) -> Date? {
        guard let text = clean(value), text.count >= 19 else { return nil }
        let fields = text.prefix(19).split { $0 == ":" || $0 == " " || $0 == "-" }.compactMap { Int($0) }
        guard fields.count == 6, (1...9999).contains(fields[0]), (1...12).contains(fields[1]),
              (1...31).contains(fields[2]), (0...23).contains(fields[3]),
              (0...59).contains(fields[4]), (0...59).contains(fields[5]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        if let zone = clean(offset), zone.count == 6, let h = Int(zone.dropFirst().prefix(2)),
           let m = Int(zone.suffix(2)), let timeZone = TimeZone(secondsFromGMT: (zone.first == "-" ? -1 : 1) * (h * 3600 + m * 60)) {
            calendar.timeZone = timeZone
        }
        let nanos = clean(subsecond).flatMap { Int(($0.prefix(9) + "000000000").prefix(9)) }
        let components = DateComponents(year: fields[0], month: fields[1], day: fields[2],
                                        hour: fields[3], minute: fields[4], second: fields[5], nanosecond: nanos)
        return calendar.date(from: components)
    }

    private static func exposure(_ exif: [CFString: Any]) -> String? {
        var values: [String] = []
        func number(_ key: CFString) -> Double? {
            guard let n = exif[key] as? Double, n.isFinite, n > 0 else { return nil }
            return n
        }
        if let focal = number(kCGImagePropertyExifFocalLength) {
            values.append(String(format: "%.0f mm", focal))
        }
        if let aperture = number(kCGImagePropertyExifFNumber) { values.append(String(format: "ƒ/%.1f", aperture)) }
        if let time = number(kCGImagePropertyExifExposureTime) {
            values.append(time < 0.5 ? String(format: "1/%.0f s", 1 / time) : String(format: "%g s", time))
        }
        let ratings = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first
        let isoValue = (exif[kCGImagePropertyExifISOSpeed] as? NSNumber) ?? ratings
            ?? (exif[kCGImagePropertyExifRecommendedExposureIndex] as? NSNumber)
        if let iso = isoValue, iso.intValue > 0 {
            values.append("ISO \(iso.intValue)")
        }
        return values.isEmpty ? nil : values.joined(separator: "  ·  ")
    }
}
