import CoreGraphics
import CoreImage
import CoreText
import Foundation

enum FrameDesign: String, CaseIterable, Sendable {
    case none = "无边框", signature = "相机签名", paper = "留白画廊", noir = "黑金夜幕"
    case film = "胶片印样", split = "分栏杂志", mist = "雾面衬底", travel = "旅行明信片", minimal = "极简细线"
}

struct FrameFields: Codable, Equatable, Sendable {
    var brand = true
    var camera = true
    var lens = true
    var focal = true
    var aperture = true
    var shutter = true
    var iso = true
    var date = true
    var location = ""
    var author = ""
    var caption = ""
}

enum Matting {
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Coordinates are relative to a 1000-unit original. Round only the added margins
    /// to whole pixels, so framing never crops, stretches or downsamples the source.
    static func render(_ image: CGImage, frame: FrameDesign, asset: Asset, info: MediaInfo,
                       fields: FrameFields = FrameFields()) throws -> CGImage {
        guard frame != .none else { return image }
        try Task.checkCancellation()
        let text = FrameText(asset: asset, info: info, fields: fields)
        let margins: (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)
        switch frame {
        case .signature: margins = (0, 0, 0, 110)
        case .paper: margins = (63, 63, 63, 156)
        case .noir: margins = (26, 26, 26, 126)
        case .film: margins = (18, 39, 18, 128)
        case .split: margins = (0, 0, 316, 0)
        case .mist: margins = (65, 65, 65, 153)
        case .travel: margins = (43, 43, 43, 164)
        case .minimal: margins = (22, 22, 22, 82)
        case .none: return image
        }
        let scale = CGFloat(image.width) / 1000
        func px(_ x: CGFloat) -> Int { Int((x * scale).rounded()) }
        let extra = text.custom.isEmpty ? 0 : px(58)
        let width = image.width + px(margins.left) + px(margins.right)
        let height = image.height + px(margins.top) + px(margins.bottom) + extra
        guard width > 0, height > 0, height <= 220_000_000 / width,
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let area = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let photo = CGRect(x: CGFloat(px(margins.left)) / scale, y: CGFloat(px(margins.bottom)) / scale,
                           width: 1000, height: CGFloat(image.height) / scale)
        c.scaleBy(x: scale, y: scale)
        let painter = Painter(c: c, width: area.width, text: text, frame: frame)
        painter.fill(area, painter.paper)
        if frame == .mist {
            let input = CIImage(cgImage: image)
            let factor = min(1, 512 / max(input.extent.width, input.extent.height))
            let small = input.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
            let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 22)
            if let background = context.createCGImage(blurred, from: small.extent) {
                c.interpolationQuality = .high
                c.draw(background, in: area)
            }
            c.setFillColor(CGColor(gray: 0.02, alpha: 0.50))
            c.fill(area)
        }
        try Task.checkCancellation()
        if extra > 0 {
            painter.custom(height: CGFloat(extra) / scale)
            c.translateBy(x: 0, y: CGFloat(extra) / scale)
        }
        c.saveGState()
        if frame == .mist {
            c.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 20 * scale,
                        color: CGColor(gray: 0, alpha: 0.36))
        }
        c.interpolationQuality = .none
        c.draw(image, in: photo)
        c.restoreGState()
        painter.draw(photo: photo, image: image)
        try Task.checkCancellation()
        guard let result = c.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
}

/// Take only measured/selected fields. No file timestamp substitution or GPS access.
private struct FrameText {
    var word = "", model = "", lens = "", date = ""
    var markFont = "HelveticaNeue-Bold"
    var accent = 0xC77940
    var values: [(String, String)] = []
    var custom: [(String, String)] = []
    var settings: String { values.map(\.1).joined(separator: "   ·   ") }
    var title: String { [word, model].filter { !$0.isEmpty }.joined(separator: "  ") }
    var detail: String { [lens, date].filter { !$0.isEmpty }.joined(separator: "    /    ") }

    init(asset: Asset, info: MediaInfo, fields: FrameFields) {
        func clean(_ original: String?) -> String {
            let value = (original ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "-_—")).isEmpty ? "" : String(value.prefix(400))
        }
        let make = clean(info.make), camera = clean(info.camera)
        let known = (make + " " + camera).uppercased()
        let ext = asset.rawURL?.pathExtension.uppercased() ?? ""
        var prefix = make
        if known.contains("NIKON") || ["NEF", "NRW"].contains(ext) {
            word = "Nikon"; prefix = "Nikon"; markFont = "HelveticaNeue-BoldItalic"; accent = 0xFBCD16
        } else if known.contains("CANON") || ["CR2", "CR3", "CRW"].contains(ext) {
            word = "Canon"; prefix = "Canon"; markFont = "Georgia-Bold"; accent = 0xCE172B
        } else if known.contains("SONY") || ["ARW", "SR2"].contains(ext) {
            word = "SONY"; prefix = "Sony"; markFont = "TimesNewRomanPS-BoldMT"; accent = 0xE76021
        } else if known.contains("FUJIFILM") || ext == "RAF" {
            word = "FUJIFILM"; prefix = "Fujifilm"; markFont = "HelveticaNeue-CondensedBold"; accent = 0x008555
        } else if known.contains("LEICA") {
            word = "Leica"; prefix = "Leica"; markFont = "Baskerville-BoldItalic"; accent = 0xB71D2B
        } else if known.contains("PANASONIC") || ext == "RW2" {
            word = "LUMIX"; prefix = "Panasonic"; markFont = "AvenirNext-Bold"; accent = 0x1A5880
        } else if known.contains("OLYMPUS") || ext == "ORF" {
            word = "OLYMPUS"; prefix = "Olympus"; accent = 0x214886
        } else if known.contains("APPLE") {
            word = "Apple"; prefix = "Apple"; accent = 0x83888D
        } else if known.contains("RICOH") {
            word = "RICOH"; prefix = "Ricoh"; accent = 0xBF243C
        } else {
            word = make
        }
        if fields.camera {
            model = camera
            if !prefix.isEmpty, let range = model.range(of: prefix, options: [.anchored, .caseInsensitive]) {
                model = clean(String(model[range.upperBound...]))
            }
        }
        if !fields.brand { word = ""; accent = 0x887F71 }
        if fields.lens {
            let candidate = clean(info.lens)
            let missing = #"(?i)(?:^|\s)0(?:\.0+)?\s*mm\b|manual lens no cpu|unknown lens|^n/?a$"#
            if candidate.range(of: missing, options: .regularExpression) == nil { lens = candidate }
        }
        for token in (info.exposure ?? "").components(separatedBy: "·") {
            let value = clean(token)
            let key = value.lowercased()
            if fields.focal && key.hasSuffix("mm") { values.append(("FOCAL", value)) }
            if fields.aperture && (key.hasPrefix("ƒ/") || key.hasPrefix("f/")) { values.append(("APERTURE", value)) }
            if fields.shutter && (key.hasSuffix("s") || key.hasPrefix("1/")) { values.append(("SHUTTER", value)) }
            if fields.iso && key.hasPrefix("iso") { values.append(("ISO", value)) }
        }
        if let capture = info.captureDate, fields.date {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy.MM.dd"
            date = format.string(from: capture)
        }
        custom = [("location", clean(fields.location)), ("caption", clean(fields.caption)),
                  ("author", clean(fields.author))].filter { !$0.1.isEmpty }
    }
}

private struct Painter {
    let c: CGContext
    let width: CGFloat
    let text: FrameText
    let frame: FrameDesign
    private var dark: Bool { [.noir, .film, .mist].contains(frame) }
    var paper: Int {
        switch frame {
        case .paper: 0xF7F4EB
        case .travel: 0xFBF8ED
        case .split: 0xF1F0EA
        case .noir: 0x161617
        case .film: 0x181817
        case .mist: 0x303336
        default: 0xFFFFFF
        }
    }
    private var ink: Int { dark ? 0xF8F7F0 : 0x202223 }
    private var secondary: Int { dark ? 0xD4D0CA : 0x636361 }
    private let regular = "AvenirNext-Medium", strong = "AvenirNext-DemiBold"
    private let serif = "Baskerville", mono = "Menlo-Regular"

    private func color(_ n: Int) -> CGColor {
        CGColor(srgbRed: CGFloat((n >> 16) & 255) / 255, green: CGFloat((n >> 8) & 255) / 255,
                blue: CGFloat(n & 255) / 255, alpha: 1)
    }

    func fill(_ rect: CGRect, _ rgb: Int) {
        c.setFillColor(color(rgb))
        c.fill(rect)
    }

    private func rule(_ x: CGFloat, _ y: CGFloat, _ length: CGFloat, _ rgb: Int, _ height: CGFloat = 1) {
        fill(CGRect(x: x, y: y, width: length, height: height), rgb)
    }

    private enum Align { case left, center, right }

    private func line(_ string: String, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat,
                      font: String, rgb: Int, align: Align = .left, tracking: CGFloat = 0) {
        guard !string.isEmpty, w > 0 else { return }
        let face = string.unicodeScalars.contains { $0.value > 0x2E7F } ? "PingFangSC-Medium" : font
        func typeset(_ value: String, _ points: CGFloat) -> CTLine {
            let attrs: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): CTFontCreateWithName(face as CFString, points, nil),
                .init(kCTForegroundColorAttributeName as String): color(rgb),
                .init(kCTKernAttributeName as String): tracking
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attrs))
        }
        var content = typeset(string, size)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        var length = CTLineGetTypographicBounds(content, &ascent, &descent, nil)
        if length > w {
            let smaller = max(size * 0.72, size * w / length)
            content = typeset(string, smaller)
            if CTLineGetTypographicBounds(content, nil, nil, nil) > w,
               let truncated = CTLineCreateTruncatedLine(content, w, .end, typeset("…", smaller)) {
                content = truncated
            }
            length = CTLineGetTypographicBounds(content, &ascent, &descent, nil)
        }
        let offset = align == .left ? 0 : (w - length) / (align == .right ? 1 : 2)
        c.saveGState()
        c.clip(to: CGRect(x: x - 1, y: y - size, width: w + 2, height: 2 * size))
        c.textMatrix = .identity
        c.textPosition = CGPoint(x: x + offset, y: y - (ascent - descent) * 0.5)
        CTLineDraw(content, c)
        c.restoreGState()
    }

    private func mark(x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat, rgb: Int? = nil, align: Align = .left) {
        line(text.word, x: x, y: y, w: w, size: size, font: text.markFont, rgb: rgb ?? ink,
             align: align, tracking: text.word == "Nikon" ? -size * 0.045 : 0)
    }

    func custom(height: CGFloat) {
        let count = text.custom.count
        let outer: CGFloat = 36
        let gap: CGFloat = 20
        let span = width - outer * 2 - gap * CGFloat(count - 1)
        let main = text.custom.contains { $0.0 == "caption" }
        let captionFraction = count == 3 ? 0.44 : count == 2 ? 0.60 : 1
        var x = outer
        let border = dark ? 0x8D8981 : 0xCBC8C1
        rule(x, height - 0.8, width - outer * 2, border, 0.8)
        for (i, field) in text.custom.enumerated() {
            let caption = field.0 == "caption"
            let fraction = !main || count == 1 ? 1 / CGFloat(count)
                : caption ? captionFraction : (1 - captionFraction) / CGFloat(count - 1)
            let column = span * fraction
            let alignment: Align = count == 1 || (count == 3 && i == 1) ? .center : i == 0 ? .left : .right
            line(field.1, x: x, y: height / 2, w: column, size: caption ? 21 : 16,
                 font: caption ? "Baskerville-Italic" : strong, rgb: ink, align: alignment)
            x += column + gap
        }
    }

    func draw(photo: CGRect, image: CGImage) {
        let t = text
        switch frame {
        case .none: break
        case .signature:
            let logo = !t.word.isEmpty
            let block: CGFloat = logo ? 385 : 440
            line(t.model, x: 35, y: t.lens.isEmpty ? 55 : 70, w: block, size: 26, font: strong, rgb: ink)
            line(t.lens, x: 35, y: t.model.isEmpty ? 55 : 37, w: block, size: 16, font: regular, rgb: secondary)
            mark(x: 429, y: 57, w: 142, size: 34, align: .center)
            if logo { rule(484, 27, 32, t.accent, 3.5) }
            if !t.settings.isEmpty || !t.date.isEmpty {
                rule(logo ? 596 : 500, 32, 1.1, 0xD1D2D2, 46)
            }
            let right: CGFloat = logo ? 624 : 526
            line(t.settings, x: right, y: t.date.isEmpty ? 55 : 68, w: width - right - 35, size: 18,
                 font: strong, rgb: ink, align: .right)
            line(t.date, x: right, y: t.settings.isEmpty ? 55 : 37, w: width - right - 35, size: 14,
                 font: mono, rgb: secondary, align: .right, tracking: 1.1)
        case .paper:
            line(t.title, x: 70, y: 110, w: width - 140, size: 34, font: serif, rgb: ink, align: .center, tracking: 1)
            line(t.detail, x: 70, y: 73, w: width - 140, size: 15, font: regular, rgb: secondary, align: .center)
            rule(width / 2 - 15, 54, 30, 0xAF9C7B, 1.6)
            line(t.settings, x: 70, y: 32, w: width - 140, size: 14, font: regular,
                 rgb: secondary, align: .center, tracking: 1.6)
        case .noir:
            let gold = 0xD5B47D
            rule(26, 105, width - 52, 0x755C3B, 0.9)
            mark(x: 36, y: t.model.isEmpty ? 56 : 69, w: 255, size: 33, rgb: gold)
            line(t.model, x: 36, y: t.word.isEmpty ? 56 : 33, w: 255, size: 18, font: regular, rgb: ink)
            line(t.detail, x: 302, y: t.settings.isEmpty ? 55 : 72, w: width - 338, size: 20,
                 font: "Baskerville-Italic", rgb: ink, align: .right)
            line(t.settings, x: 302, y: t.detail.isEmpty ? 55 : 36, w: width - 338, size: 16,
                 font: mono, rgb: gold, align: .right, tracking: 0.8)
        case .film:
            let orange = 0xF5AA52
            for y in [CGFloat(11), photo.maxY + 10] {
                for i in 0..<28 {
                    let x = CGFloat(26 + i * 36)
                    let hole = CGRect(x: x, y: y, width: 18, height: 17)
                    c.setFillColor(color(0xEEEAD9))
                    c.addPath(CGPath(roundedRect: hole, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
                    c.fillPath()
                }
            }
            c.setFillColor(color(orange))
            c.move(to: CGPoint(x: 32, y: 86)); c.addLine(to: CGPoint(x: 32, y: 104))
            c.addLine(to: CGPoint(x: 46, y: 95)); c.fillPath()
            line(t.title.uppercased(), x: 58, y: 94, w: 415, size: 20, font: "Menlo-Bold", rgb: orange)
            line(t.lens, x: 32, y: 61, w: 450, size: 14, font: mono, rgb: secondary)
            line(t.settings, x: 499, y: 94, w: width - 531, size: 17, font: mono, rgb: ink, align: .right)
            line(t.date, x: 499, y: 61, w: width - 531, size: 15, font: mono,
                 rgb: orange, align: .right, tracking: 1.5)
        case .split:
            magazine(photo, image: image)
        case .mist:
            mark(x: 65, y: t.model.isEmpty ? 77 : 95, w: 240, size: 40)
            line(t.model, x: 65, y: t.word.isEmpty ? 77 : 52, w: 240, size: 19, font: strong, rgb: ink)
            line(t.settings, x: 320, y: t.detail.isEmpty ? 77 : 94, w: width - 385, size: 22,
                 font: strong, rgb: ink, align: .right)
            line(t.detail, x: 320, y: t.settings.isEmpty ? 77 : 54, w: width - 385, size: 17,
                 font: regular, rgb: ink, align: .right)
        case .travel:
            postcard()
        case .minimal:
            rule(22, 64, width - 44, 0xC0C1C2, 0.8)
            line(t.title, x: 23, y: 43, w: 443, size: 16, font: strong, rgb: ink)
            line(t.lens, x: 23, y: 20, w: 443, size: 13, font: regular, rgb: secondary)
            line(t.settings, x: 482, y: 43, w: width - 505, size: 15, font: mono, rgb: ink, align: .right)
            line(t.date, x: 482, y: 20, w: width - 505, size: 12, font: regular, rgb: secondary, align: .right)
        }
    }

    private func magazine(_ photo: CGRect, image: CGImage) {
        let x = photo.maxX + 30, inner: CGFloat = 256
        let v = min(1.25, photo.height / 578)
        let top = photo.maxY
        rule(x, top - 32 * v, 51, text.accent, 7 * v)
        mark(x: x, y: top - 84 * v, w: inner, size: 42 * v)
        line(text.model, x: x, y: top - 131 * v, w: inner, size: 25 * v, font: strong, rgb: ink)
        line(text.lens, x: x, y: top - 168 * v, w: inner, size: 15 * v, font: regular, rgb: secondary)
        let baseline = min(168 * v, photo.height * 0.30)
        for (i, field) in text.values.reversed().enumerated() {
            let y = baseline + CGFloat(i) * 48 * v
            rule(x, y + 24 * v, inner, 0xBCBDBB, 0.8 * v)
            line(field.0, x: x, y: y, w: 106, size: 11 * v, font: strong, rgb: secondary, tracking: 1.3)
            let value = field.0 == "ISO" ? String(field.1.dropFirst(3)).trimmingCharacters(in: .whitespaces) : field.1
            line(value, x: x + 110, y: y, w: 146, size: 18 * v, font: mono, rgb: ink, align: .right)
        }
        line(text.date, x: x, y: 96 * v, w: inner, size: 17 * v, font: mono, rgb: secondary, tracking: 1)
        // A row of swatches sampled from the actual photograph, never a fixed decorative palette.
        if let sample = CGContext(data: nil, width: 5, height: 1, bitsPerComponent: 8, bytesPerRow: 20,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let memory = sample.data {
            sample.interpolationQuality = .high
            sample.draw(image, in: CGRect(x: 0, y: 0, width: 5, height: 1))
            defer { withExtendedLifetime(sample) {} }
            let p = memory.assumingMemoryBound(to: UInt8.self)
            for i in 0..<5 {
                let code = Int(p[4*i]) * 65536 + Int(p[4*i+1]) * 256 + Int(p[4*i+2])
                rule(x + CGFloat(i * 52), 31 * v, 48, code, 25 * v)
            }
        }
    }

    private func postcard() {
        let rust = 0xB24335, blue = 0x335069
        c.saveGState()
        c.clip(to: CGRect(x: 43, y: 20, width: width - 86, height: 5))
        for i in 0..<33 {
            c.setStrokeColor(color(i.isMultiple(of: 2) ? rust : blue))
            c.setLineWidth(15)
            c.move(to: CGPoint(x: CGFloat(i * 32 + 42), y: 13))
            c.addLine(to: CGPoint(x: CGFloat(i * 32 + 53), y: 31))
            c.strokePath()
        }
        c.restoreGState()
        line(text.title, x: 45, y: 118, w: 718, size: 33, font: "Baskerville-Italic", rgb: blue)
        line(text.lens, x: 45, y: 84, w: 718, size: 15, font: regular, rgb: secondary)
        line(text.settings, x: 45, y: 53, w: 718, size: 15, font: mono, rgb: ink, tracking: 0.6)
        c.saveGState()
        c.translateBy(x: width - 135, y: 93)
        c.rotate(by: 0.13)
        c.setStrokeColor(color(rust))
        for radius: CGFloat in [55, 50] {
            c.setLineWidth(radius == 55 ? 2.3 : 0.8)
            c.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
        }
        rule(-81, -13, 162, paper, 26)
        for y: CGFloat in [-14, 13] { rule(-84, y, 168, rust, 1.2) }
        if !text.date.isEmpty {
            line(text.date, x: -80, y: 0, w: 160, size: 18, font: "Menlo-Bold", rgb: rust, align: .center)
        } else {
            for i in 0..<3 { rule(CGFloat(i * 17 - 19), -2, 4, rust, 4) }
        }
        c.restoreGState()
    }
}
