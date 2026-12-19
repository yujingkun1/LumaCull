import Foundation
import Combine

extension FrameDesign {
    var code: String {
        switch self {
        case .none: "none"
        case .signature: "signature"
        case .paper: "paper"
        case .noir: "noir"
        case .film: "film"
        case .split: "split"
        case .mist: "mist"
        case .travel: "travel"
        case .minimal: "minimal"
        }
    }
}

struct Preset: Codable, Identifiable, Sendable, Equatable {
    static let sizes = [0, 4096, 2560, 2048, 1080]
    var id = UUID()
    var name: String
    var favorite = false
    var grade: Grade
    var strength: Double
    var frame: String
    var fields: FrameFields
    var longEdge = 0
    var quality = 94
    var design: FrameDesign { FrameDesign.allCases.first { $0.code == frame } ?? .none }
    var sizeLabel: String { longEdge == 0 ? "原尺寸" : "\(longEdge) px" }
    var summary: String { "\(design.rawValue)  ·  \(sizeLabel)  ·  JPEG \(quality)%" }

    func checked() throws -> Preset {
        func text(_ x:String,_ cap:Int) -> Bool {
            x.unicodeScalars.count <= cap && x.rangeOfCharacter(from:.controlCharacters.union(.newlines)) == nil
        }
        var p = self
        p.name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !p.name.isEmpty, text(p.name,48) else { throw PresetError("请填写 1 至 48 个字符的预设名") }
        guard text(fields.author,60), text(fields.location,60), text(fields.caption,90) else {
            throw PresetError("地点与署名各限 60 字，题注限 90 字，请勿换行")
        }
        guard grade == grade.bounded, (0...1).contains(strength), frame == design.code,
              Self.sizes.contains(longEdge), (60...100).contains(quality) else {
            throw PresetError("预设含有不支持的边框、颜色或导出参数")
        }
        return p
    }
    func removingText() -> Preset {
        var copy = self
        copy.fields.location = ""
        copy.fields.author = ""
        copy.fields.caption = ""
        return copy
    }
    func export(_ item:Asset, to folder:URL) async throws -> URL {
        try await Grading.save(item, grade:grade, strength:strength, name:name, into:folder,
                               frame:design, fields:fields, longEdge:longEdge, quality:quality)
    }
}

struct PresetError: LocalizedError {
    let message:String
    init(_ message:String) { self.message = message }
    var errorDescription:String? { message }
}

struct PresetFile: Codable, Sendable {
    var format = "LumaCullPresets"
    var version = 1
    var presets:[Preset]
    static let maxSize = 2 * 1024 * 1024
    static func read(_ url:URL) throws -> Data {
        guard url.isFileURL, try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {
            throw PresetError("请选择本地 JSON 预设文件")
        }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount:maxSize+1) ?? Data()
        guard data.count <= maxSize else { throw PresetError("预设文件不能大于 2 MB") }
        return data
    }
    static func parse(_ bytes:Data, allowEmpty:Bool = false) throws -> [Preset] {
        guard bytes.count <= maxSize,
              let file = try? JSONDecoder().decode(Self.self,from:bytes),
              file.format == "LumaCullPresets", file.version == 1 else {
            throw PresetError("无法识别此预设文件，请选择拾光导出的 JSON")
        }
        guard (allowEmpty || !file.presets.isEmpty), file.presets.count <= 500 else {
            throw PresetError("每份文件可导入 1 到 500 个预设")
        }
        return try file.presets.map { try $0.checked() }
    }
    func data(hideText:Bool = false) throws -> Data {
        var file = self
        if hideText { file.presets = presets.map { $0.removingText() } }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let result = try encoder.encode(file)
        guard result.count <= Self.maxSize else { throw PresetError("文件超过 2 MB，请分批导出") }
        return result
    }
}

@MainActor
final class PresetLibrary: ObservableObject {
    @Published private(set) var items: [Preset] = []
    let file:URL
    private var original:Data?
    private(set) var readError:String?
    init(file:URL = AppPaths.data.appendingPathComponent("Presets.json")) {
        self.file = file
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        do {
            let data = try PresetFile.read(file)
            let batch = try PresetFile.parse(data,allowEmpty:true)
            guard Set(batch.map(\.id)).count == batch.count else { throw PresetError("预设编号重复") }
            items = batch
            original = data
        } catch { readError = "预设库读取失败，已保护原文件。\(error.localizedDescription)" }
    }

    var ordered:[Preset] { items.filter(\.favorite) + items.filter { !$0.favorite } }
    private func commit(_ next:[Preset]) throws {
        if let readError { throw PresetError(readError) }
        guard next.count <= 500 else { throw PresetError("最多保存 500 个预设，请先整理预设库") }
        let fm = FileManager.default
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        let current = fm.fileExists(atPath:file.path) ? try PresetFile.read(file) : nil
        guard current == original else { throw PresetError("其他窗口已更新预设库，请重新打开拾光") }
        let bytes = try PresetFile(presets:next).data()
        try bytes.write(to:file,options:.atomic)
        original = bytes
        items = next
    }
    @discardableResult func save(_ value:Preset, replacing:UUID? = nil) throws -> Preset {
        var p = try value.checked()
        var next = items
        if let replacing {
            guard let i = next.firstIndex(where: { $0.id == replacing }) else { throw PresetError("预设已移除") }
            p.id = replacing
            next.remove(at:i)
        } else { p.id = UUID() }
        guard !next.contains(where: { $0.name.lowercased() == p.name.lowercased() }) else {
            throw PresetError("这个名字已经用过，请另取一个名字或选择更新预设")
        }
        try commit([p] + next)
        return p
    }
    func remove(_ id:UUID) throws { try commit(items.filter { $0.id != id }) }
    @discardableResult func merge(_ bytes:Data) throws -> [Preset] {
        let incoming = try PresetFile.parse(bytes)
        guard incoming.count + items.count <= 500 else { throw PresetError("导入后将超过 500 个预设，请先整理预设库") }
        var names = Set(items.map { $0.name.lowercased() })
        let added = incoming.map { record -> Preset in
            var p = record
            p.id = UUID()
            var i = 2
            while names.contains(p.name.lowercased()) {
                let suffix = " (\(i))"
                p.name = String(record.name.unicodeScalars.prefix(48-suffix.count)) + suffix
                i += 1
            }
            names.insert(p.name.lowercased())
            return p
        }
        try commit(added + items)
        return added
    }
}
