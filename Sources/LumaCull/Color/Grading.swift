import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO

struct Grade: Codable, Sendable, Equatable {
    var ev = 0.0
    var contrast = 0.0
    var saturation = 0.0
    var warmth = 0.0
    var tint = 0.0
    var shadows = 0.0
    var highlights = 0.0
    var fade = 0.0
    var split = 0.0

    var bounded: Grade {
        func bound(_ n: Double, _ lo: Double = -100, _ hi: Double = 100) -> Double {
            n.isFinite ? min(hi, max(lo, n)) : 0
        }
        return Grade(ev: bound(ev, -2, 2), contrast: bound(contrast), saturation: bound(saturation),
                     warmth: bound(warmth), tint: bound(tint), shadows: bound(shadows),
                     highlights: bound(highlights), fade: bound(fade, 0), split: bound(split))
    }
}

struct Look: Codable, Identifiable, Sendable {
    let id, name, category, source, url, lesson: String
    let tags: [String]
    let params: Grade
}

struct Guide: Sendable {
    let ids: [String]
    let tips: [String]
    let histogram: [Double]
    let suggestion: Grade
}

private struct GradeError: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum Grading {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [
        .workingColorSpace: space, .outputColorSpace: space, .cacheIntermediates: false
    ])
    private static let cubes: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 12
        return cache
    }()

    static func looks() throws -> [Look] {
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { parent, _ in
            parent.deletingLastPathComponent()
        }
        let url = Bundle.main.url(forResource: "Looks", withExtension: "json")
            ?? root.appendingPathComponent("Resources/Looks.json")
        let looks = try JSONDecoder().decode([Look].self, from: Data(contentsOf: url))
        guard Set(looks.map(\.id)).count == looks.count, looks.contains(where: { $0.id == "neutral" }) else {
            throw GradeError("调色预设格式有误，请重新安装拾光。")
        }
        return looks
    }

    static func guide(_ image: CGImage, ai: Analysis?, looks: [Look]) -> Guide {
        let face = ai?.faces.max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }?.box
        let data = Reading(image, face: face, space: space)
        return data.recommend(looks: looks, portrait: ai?.portrait == true, landscape: ai?.landscape == true)
    }

    static func render(_ image: CGImage, grade: Grade, strength: Double) throws -> CGImage {
        try Task.checkCancellation()
        guard strength.isFinite, strength > 0, grade.bounded != Grade() else { return image }
        return try autoreleasepool {
            let output = try filtered(CIImage(cgImage: image), grade, strength)
            guard let result = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: space) else {
                throw GradeError("调色预览失败，请换一张照片重试。")
            }
            return result
        }
    }

    static func save(_ asset: Asset, grade: Grade, strength: Double, name: String, into: URL,
                     frame: FrameDesign = .none, fields: FrameFields = FrameFields(),
                     longEdge: Int = 0, quality: Int = 94) async throws -> URL {
        let info = frame == .none ? MediaInfo() : await Preview.info(asset)
        return try await Writer.shared.save(asset, grade, strength, name, into, frame, fields, info, longEdge, quality)
    }

    static func publishJPEG(_ data:Data, base:String, into folder:URL) async throws -> URL {
        try await Writer.shared.sheet(data, base:base, folder:folder)
    }

    // Build a small RGB lookup cube once per recipe. A single Core Image pass then covers
    // any image size. Both preview and export evaluate the exact same cube in encoded sRGB.
    private static let dimension = 33
    private static func filtered(_ source: CIImage, _ input: Grade, _ strength: Double) throws -> CIImage {
        let g = input.bounded
        guard g != Grade(), strength.isFinite, strength > 0 else { return source }
        let amount = min(1, strength)
        let key = [g.ev, g.contrast, g.saturation, g.warmth, g.tint, g.shadows, g.highlights, g.fade, g.split, amount]
            .map { String($0.bitPattern, radix: 16) }.joined(separator: "|") as NSString
        let data: NSData
        if let cached = cubes.object(forKey: key) {
            data = cached
        } else {
            data = try cube(g, amount) as NSData
            cubes.setObject(data, forKey: key)
        }
        try Task.checkCancellation()
        return source.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": dimension, "inputCubeData": data
        ])
    }

    private static func cube(_ g: Grade, _ amount: Double) throws -> Data {
        let n = dimension
        let scale = 1.0 / Double(n - 1)
        let gain = exp2(g.ev / 2.2), contrast = 1 + g.contrast / 100, saturation = 1 + g.saturation / 100
        let warm = g.warmth * 0.0016, tint = g.tint * 0.001, fade = g.fade * 0.003
        let split = g.split * 0.0018
        let weight = SIMD3<Double>(0.2126, 0.7152, 0.0722)
        let balance = SIMD3<Double>(warm + 0.55 * tint, 0.12 * warm - tint, -warm + 0.55 * tint)
        let tone = SIMD3<Double>(1, 0.15, -1) * split
        var table = [SIMD4<Float>]()
        table.reserveCapacity(n * n * n)
        for b in 0..<n {
            try Task.checkCancellation()
            for y in 0..<n {
                for r in 0..<n {
                    let rgb = SIMD3<Double>(Double(r), Double(y), Double(b)) * scale
                    let ev = rgb * gain
                    let luma = min(1, (ev * weight).sum())
                    let shadow = 1 - luma
                    let masks = g.shadows * shadow * shadow * shadow + g.highlights * luma * luma * luma
                    var value = (ev - 0.45) * contrast + (0.45 + masks * 0.0035)
                    let gray = (value * weight).sum()
                    value = (value - gray) * saturation + gray
                    value += balance + tone * (2 * luma - 1)
                    value = value * (1 - fade) + fade
                    value.clamp(lowerBound: .zero, upperBound: .one)
                    let mixed = rgb + (value - rgb) * amount
                    table.append(SIMD4<Float>(Float(mixed.x), Float(mixed.y), Float(mixed.z), 1))
                }
            }
        }
        return table.withUnsafeBytes { Data($0) }
    }

    /// Serialize large renders, keeping only one full-size export in flight.
    private actor Writer {
        static let shared = Writer()

        func save(_ asset: Asset, _ grade: Grade, _ strength: Double, _ name: String, _ folder: URL,
                  _ frame: FrameDesign, _ fields: FrameFields, _ info: MediaInfo,
                  _ longEdge: Int, _ jpegQuality: Int) throws -> URL {
            try Task.checkCancellation()
            return try autoreleasepool {
                guard asset.kind == .photo, let file = asset.files.first else {
                    throw GradeError("仅支持导出照片。")
                }
                guard folder.isFileURL else { throw GradeError("请选择本地文件夹。") }
                let dir = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard dir >= 0 else { throw GradeError("无法打开导出文件夹，请检查权限。") }
                defer { close(dir) }
                var source = try original(file, raw: asset.rawURL == file.url)
                if longEdge > 0 {
                    let extent = source.extent
                    let scale = CGFloat(longEdge) / max(extent.width,extent.height)
                    if scale < 1 {
                        let size = CGRect(x:0, y:0, width:max(1,(extent.width*scale).rounded()),
                                          height:max(1,(extent.height*scale).rounded()))
                        let upright = source.transformed(by:.init(translationX:-extent.minX,y:-extent.minY))
                        source = upright.clampedToExtent().applyingFilter("CILanczosScaleTransform",
                                parameters:[kCIInputScaleKey:scale,kCIInputAspectRatioKey:1]).cropped(to:size)
                    }
                }
                try Task.checkCancellation()
                var image = try filtered(source, grade, strength)
                if frame != .none {
                    guard let graded = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space) else {
                        throw GradeError("原图渲染失败，未导出副本。")
                    }
                    let mounted = try Matting.render(graded, frame: frame, asset: asset, info: info, fields: fields)
                    image = CIImage(cgImage: mounted)
                }
                let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                guard let data = context.jpegRepresentation(of: image, colorSpace: space, options: [quality: Double(min(100, max(60, jpegQuality))) / 100]) else {
                    throw GradeError("无法编码 JPEG，请检查图片格式和可用内存。")
                }
                try Task.checkCancellation()
                let stem = clean(asset.name, limit: 135, fallback: "Photo")
                let suffix = clean(name, limit: 65, fallback: "拾光")
                let filename = try publish(data, base: "\(stem) - \(suffix)", in: dir)
                return folder.appendingPathComponent(filename, isDirectory: false)
            }
        }

        private func original(_ file: DiskFile, raw: Bool) throws -> CIImage {
            var info = stat()
            let url = file.url
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  file.inode == info.st_ino, file.device == UInt64(UInt32(bitPattern: info.st_dev)),
                  file.bytes == info.st_size, file.modified == Date(timeIntervalSince1970:
                    Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9) else {
                throw GradeError("原文件已移动或被修改，请刷新素材。")
            }
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
                throw GradeError("无法读取原文件 \(url.lastPathComponent)。")
            }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            if raw {
                let settings = [kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
                let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
                let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
                if let jpeg = CGImageSourceCreateThumbnailAtIndex(source, index, settings),
                   max(w, h) > 0, max(jpeg.width, jpeg.height) >= max(w, h) * 97 / 100 {
                    return CIImage(cgImage: jpeg)
                }
                if let filter = CIRAWFilter(imageURL: url), let full = filter.outputImage { return full }
                throw GradeError("此 RAW 没有原尺寸预览且系统无法解码，请使用配对 JPEG。")
            }
            guard let image = CGImageSourceCreateImageAtIndex(source, index, options) else {
                throw GradeError("无法解码原图 \(url.lastPathComponent)。")
            }
            let orientation = props?[kCGImagePropertyOrientation] as? Int32 ?? 1
            return CIImage(cgImage: image).oriented(forExifOrientation: orientation)
        }

        private func clean(_ text: String, limit: Int, fallback: String) -> String {
            let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
            let safe = text.components(separatedBy: forbidden).joined(separator: "_")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            var result = ""
            for char in safe {
                if result.utf8.count + String(char).utf8.count > limit { break }
                result.append(char)
            }
            return result.isEmpty ? fallback : result
        }

        func sheet(_ data:Data, base:String, folder:URL) throws -> URL {
            guard folder.isFileURL else { throw GradeError("请选择本地文件夹。") }
            let dir = open(folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dir >= 0 else { throw GradeError("无法写入联系表，请检查文件夹权限。") }
            defer { close(dir) }
            let name = try publish(data,base:clean(base,limit:180,fallback:"LumaCull"),in:dir)
            return folder.appendingPathComponent(name)
        }

        private func publish(_ data: Data, base: String, in folder: Int32) throws -> String {
            let temp = ".lumacull-\(UUID().uuidString).part"
            let fd = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { throw GradeError("无法写入导出文件夹，请检查权限。") }
            var published = false
            defer {
                if !published { unlinkat(folder, temp, 0) }
                close(fd)
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            for index in 1...10_000 {
                try Task.checkCancellation()
                let target = index == 1 ? "\(base).jpg" : "\(base) (\(index)).jpg"
                if renameatx_np(folder, temp, folder, target, UInt32(RENAME_EXCL)) == 0 {
                    published = true
                    return target
                }
                guard errno == EEXIST else { throw GradeError("无法保存 JPEG，请检查磁盘空间和权限。") }
            }
            throw GradeError("导出重名文件过多，请换一个目录。")
        }
    }
}

/// Measure content separately from preferences. Neutral-region estimates avoid turning
/// a sunset or a predominantly blue sky into a false white-balance warning.
private struct Reading {
    private var bins = [Int](repeating: 0, count: 256)
    private var total = 0
    private var brightness = 0.0
    private var saturation = 0.0
    private var cast = 0.0
    private var neutralCast = 0.0
    private var neutralTint = 0.0
    private var neutral = 0
    private var faceBrightness: Double?

    init(_ image: CGImage, face: CGRect?, space: CGColorSpace) {
        let factor = min(1, 384 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * factor))
        let h = max(1, Int(Double(image.height) * factor))
        let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: space, bitmapInfo: format), let memory = bitmap.data else { return }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        defer { withExtendedLifetime(bitmap) {} }
        let bytes = memory.assumingMemoryBound(to: UInt8.self)
        total = w * h
        let box = face?.applying(CGAffineTransform(scaleX: CGFloat(w), y: CGFloat(h))) ?? .null
        var faceSum = 0, faceCount = 0
        for i in 0..<total {
            let r = Int(bytes[i * 4]), g = Int(bytes[i * 4 + 1]), b = Int(bytes[i * 4 + 2])
            let y = (54 * r + 183 * g + 19 * b + 128) >> 8
            let chroma = max(r, g, b) - min(r, g, b)
            bins[y] += 1
            brightness += Double(y)
            saturation += Double(chroma)
            cast += Double(r - b)
            if chroma < 38 && (48...218).contains(y) {
                neutral += 1
                neutralCast += Double(r - b)
                neutralTint += Double(2 * g - r - b) * 0.5
            }
            if face != nil && box.contains(CGPoint(x: i % w, y: i / w)) {
                faceCount += 1
                faceSum += y
            }
        }
        if faceCount > 15 { faceBrightness = Double(faceSum) / (255 * Double(faceCount)) }
        let scale = 255 * Double(total)
        brightness /= scale
        cast /= scale
        saturation /= scale
        neutralCast /= Double(max(1, neutral))
        neutralTint /= Double(max(1, neutral))
    }

    private func percentile(_ fraction: Double) -> Double {
        let target = Int(ceil(fraction * Double(total)))
        var sum = 0
        for index in bins.indices {
            sum += bins[index]
            if sum >= target { return Double(index) / 255 }
        }
        return 1
    }

    func recommend(looks: [Look], portrait: Bool, landscape: Bool) -> Guide {
        let heights = stride(from: 0, to: 256, by: 4).map { sqrt(Double(bins[$0..<($0 + 4)].reduce(0, +))) }
        let peak = max(1, heights.max() ?? 0)
        let shadows = Double(bins[0...30].reduce(0, +)) / Double(max(1, total))
        let highlights = Double(bins[230...255].reduce(0, +)) / Double(max(1, total))
        let span = percentile(0.95) - percentile(0.05)
        var matching = [String: Double]()
        var tips = [String]()
        var g = Grade()
        if portrait { matching["portrait"] = 5 }
        if landscape { matching["landscape"] = 4 }
        if !portrait && !landscape { matching["street"] = 1.4 }
        if let faceBrightness, faceBrightness + 0.16 < brightness && faceBrightness < 0.42 {
            g.shadows = 18
            tips.append("面部比背景暗，试把阴影提到 +18，观察眼睛周围的细节。")
        }
        if brightness < 0.36 || shadows > 0.30 {
            matching["dark"] = 1.8
            g.ev = min(0.50, max(0, (0.39 - brightness) * 1.6)).rounded(to: 2)
            g.shadows = max(g.shadows, min(28, 10 + shadows * 25).rounded())
            if tips.isEmpty {
                if shadows >= 0.1 {
                    tips.append("深阴影约占 \(Int((100 * shadows).rounded()))%。试把阴影提到 +\(Int(g.shadows))，再检查暗部噪点。")
                } else {
                    tips.append("中间调偏暗。曝光试加 \(String(format: "%+.2f", g.ev)) EV，检查浅色区域是否还保留纹理。")
                }
            }
        }
        if brightness > 0.68 || highlights > 0.13 {
            matching["bright"] = 1.8
            g.highlights = -min(35, 10 + highlights * 45).rounded()
            g.ev = max(-0.32, min(0, (0.65 - brightness) * 1.2)).rounded(to: 2)
            if highlights >= 0.1 {
                tips.append("亮部约占 \(Int((100 * highlights).rounded()))%。高光先降至 \(Int(g.highlights))，纯白处已丢失的纹理无法恢复。")
            } else {
                tips.append("中间调偏亮。曝光试调到 \(String(format: "%+.2f", g.ev)) EV，比较调整前后的层次。")
            }
        }
        if span < 0.55 {
            matching["flat"] = 1.8
            g.contrast = portrait ? 9 : 16
            tips.append("明暗分布较集中。对比度试加到 +\(Int(g.contrast))，观察前景和背景能否分开。")
        } else if span > 0.85 {
            matching["contrast"] = 1.8
            g.contrast = -9
            tips.append("明暗反差较大。对比度先降到 −9，同时检查最暗和最亮处。")
        }
        if abs(cast) > 0.075 { matching[cast > 0 ? "warm" : "cool"] = 0.75 }
        if neutral * 10 >= total && abs(neutralCast) > 6 {
            g.warmth = max(-12, min(12, -neutralCast * 0.65)).rounded()
            let label = g.warmth > 0 ? "偏冷" : "偏暖"
            let change = String(format: "%+.0f", g.warmth)
            tips.append("接近灰色的区域\(label)。色温试调到 \(change)，日落或蓝调时刻也可保留原色。")
        }
        if neutral * 10 >= total && abs(neutralTint) > 6 {
            g.tint = max(-9, min(9, neutralTint * 0.65)).rounded()
            tips.append("找一处白墙作参照，尝试将色调调到 \(String(format: "%+.0f", g.tint))，减少偏色。")
        }
        if saturation > 0.31 || portrait { g.saturation = -5 }
        else if saturation < 0.13 && landscape { g.saturation = 7 }
        if tips.isEmpty { tips.append("平均亮度为 \(Int((brightness * 100).rounded()))%。先保持曝光，用强度滑杆比较明暗过渡。") }

        func score(_ look: Look) -> Double {
            let recipe = look.params
            var value = look.tags.reduce(0.0) { $0 + (matching[$1] ?? 0) }
            value -= abs(recipe.ev - g.ev) * 0.65
            value -= abs(recipe.contrast - g.contrast) / 55
            value -= abs(recipe.shadows - g.shadows) / 70
            value -= abs(recipe.highlights - g.highlights) / 70
            return value
        }
        let ranked = looks.filter { $0.id != "neutral" }.sorted { score($0) > score($1) }
        if let first = ranked.first {
            let reason = portrait ? "画面中有人物，留意肤色和面部明暗" :
                landscape ? "画面以风景为主，留意天空和远景层次" :
                span > 0.85 ? "反差较强，留意深色区域的纹理" : "先比较主体与背景的色彩层次"
            tips.insert("试试「\(first.name)」。\(reason)。", at: 0)
        }
        if tips.count < 2 { tips.append("切换原图和效果，留意肤色、亮部与阴影细节。") }
        return Guide(ids: Array(ranked.prefix(3)).map(\.id), tips: Array(tips.prefix(4)),
                     histogram: heights.map { $0 / peak }, suggestion: g)
    }
}

private extension Double {
    func rounded(to digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (self * scale).rounded() / scale
    }
}
