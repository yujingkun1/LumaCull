import Foundation

/// The manifest transfers decisions only. Source files are located through the existing catalog.
/// Duplicate filenames on different cards need a unique size match before a decision is accepted.
struct PhoneSelection:Sendable {
    private struct Key:Hashable,Sendable {
        let name:String
        let bytes:Int64
        init(_ name:String,_ bytes:Int64) {
            self.name = name.precomposedStringWithCanonicalMapping.lowercased()
            self.bytes = bytes
        }
    }
    private struct Row:Equatable {
        let mark:Decision
        let kind:MediaKind
    }
    let changes:[String:Decision]
    let skipped:Int
    let picks:Int
    let ranked:Int
    let matches:Int
    static let limit = 16*1024*1024
    static func read(_ url:URL) throws -> Data {
        guard url.isFileURL,try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {
            throw PresetError("请选择手机端导出的 TXT 清单")
        }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        return try handle.read(upToCount:limit+1) ?? Data()
    }
    init(_ bytes:Data,assets:[Asset],entries:[String:Entry]) throws {
        guard bytes.count <= Self.limit else { throw PresetError("清单不能超过 16 MB，请分批导出。") }
        guard var raw = String(data:bytes,encoding:.utf8) else { throw PresetError("清单需要使用 UTF-8 编码。") }
        if raw.first == "\u{feff}" { raw.removeFirst() }
        let lines = raw.split(whereSeparator:{ $0.isNewline })
        guard lines.first == "文件名\t标记\t星级\t类型\t字节数",lines.count > 1 else {
            throw PresetError("清单格式不正确，请在手机的更多菜单重新导出标记清单。")
        }
        var lookup = [Key:String](), duplicates = Set<Key>()
        for a in assets {
            for file in a.files {
                let key = Key(file.url.lastPathComponent,file.bytes)
                if lookup.updateValue(a.id,forKey:key) != nil { duplicates.insert(key) }
            }
        }
        let flags:[String:Flag] = ["保留":.pick,"未标记":.neutral,"待复核":.reject]
        var incoming = [String:Row](),conflict = Set<String>(),unmatched = 0
        var used = Set<Key>()
        for line in lines.dropFirst() {
            let pieces = line.split(separator:"\t",omittingEmptySubsequences:false)
            guard pieces.count == 5,!pieces[0].isEmpty,let flag = flags[String(pieces[1])],
                  let score = Int(pieces[2]), (0...5).contains(score),
                  pieces[3] == "照片" || pieces[3] == "视频",
                  let size = Int64(pieces[4]),size >= 0 else {
                throw PresetError("清单有不完整或错误的记录，未更改选片结果。")
            }
            let name = String(pieces[0].replacingOccurrences(of:"\\",with:"/").split(separator:"/",omittingEmptySubsequences:false).last ?? "")
            let key = Key(name,size)
            guard !duplicates.contains(key),let id = lookup[key] else { unmatched += 1;continue }
            if !used.insert(key).inserted { conflict.insert(id) }
            let row = Row(mark:Decision(flag:flag,stars:score),kind:pieces[3] == "照片" ? .photo : .video)
            if let old = incoming.updateValue(row,forKey:id),old != row { conflict.insert(id) }
        }
        var output = [String:Decision](), keep = 0, stars = 0, found = 0
        for a in assets {
            guard let row = incoming[a.id] else { continue }
            let old = entries[a.id]?.mark ?? Decision()
            guard !conflict.contains(a.id),row.kind == a.kind,LibraryIO.unchanged(a),old.flag != .reject,row.mark.flag != .reject else {
                unmatched += 1; continue
            }
            found += 1
            var next = old
            if row.mark.flag == .pick && old.flag != .pick { next.flag = .pick; keep += 1 }
            if row.mark.stars > old.stars { next.stars = row.mark.stars; stars += 1 }
            if old != next { output[a.id] = next }
        }
        skipped = unmatched; picks = keep; ranked = stars; matches = found
        changes = output
    }
}
