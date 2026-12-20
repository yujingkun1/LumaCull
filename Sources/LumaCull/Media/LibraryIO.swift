import CryptoKit
import Darwin
import Foundation

struct IOReport: Sendable {
    var completed: [String] = []
    var failures: [String] = []
    /// Moved items after trashing, or items still pending after a restore attempt.
    var records: [TrashRecord] = []
}

struct TrashRecord: Codable, Sendable {
    let assetID: String
    fileprivate let folder: URL
    fileprivate let parentID: FileIdentity
    fileprivate var entries: [Entry]

    fileprivate struct Entry: Codable, Sendable {
        let file: DiskFile
        let trashed: URL
    }
}

enum LibraryIO {
    static func readHandle(_ file:DiskFile) -> FileHandle? {
        let fd = Darwin.open(file.url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd,&info) == 0, info.matches(file) else {
            Darwin.close(fd)
            return nil
        }
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }

    static func unchanged(_ asset:Asset) -> Bool {
        for file in asset.files {
            var info = stat()
            if lstat(file.url.path,&info) != 0 || !info.matches(file) { return false }
        }
        return true
    }

    private enum Format {
        case raw, jpeg, heif, other, video

        private static let types: [String: Format] = {
            var result: [String: Format] = [:]
            func add(_ type: Format, _ extensions: String) {
                for ext in extensions.split(separator: " ") { result[String(ext)] = type }
            }
            add(.raw, "nef nrw nefx dng crw cr2 cr3 arw sr2 srf raf rw2 rwl raw orf ori pef srw erf mrw mos 3fr fff iiq kdc dcr mef x3f gpr")
            add(.jpeg, "jpg jpeg jpe")
            add(.heif, "hif heif heic")
            add(.other, "png tiff tif avif gif bmp webp jxl")
            add(.video, "mp4 m4v mov mpg mpeg avi mkv ts mts m2ts m2v webm wmv flv 3gp 3g2 mxf nev")
            return result
        }()

        static func identify(_ name: String) -> (stem: String, format: Format)? {
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex,
                  let format = types[name[name.index(after: dot)...].lowercased()] else { return nil }
            return (String(name[..<dot]), format)
        }
    }

    private static let hex = Array("0123456789abcdef".utf8)

    /// Include every member. A different companion, modification or replacement invalidates old marks.
    private static func identifier(_ files: [DiskFile]) -> String {
        var input = Data()
        for file in files {
            input.append(contentsOf: file.url.path.utf8)
            input.append(0)
            for number in [file.device, file.inode, UInt64(bitPattern: file.bytes),
                           file.modified.timeIntervalSinceReferenceDate.bitPattern] {
                withUnsafeBytes(of: number.littleEndian) { input.append(contentsOf: $0) }
            }
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in SHA256.hash(data: input) {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct Candidate {
        let name: String
        let format: Format
        let file: DiskFile
    }

    /// Enumerate names and stat data only. No thumbnails, EXIF reads, or per-file resource-value queries.
    static func scan(_ root: URL, recursive: Bool, progress: @escaping @Sendable (Int) -> Void) throws -> [Asset] {
        let base = try Directory.root(root)
        var pending = [(base.url, root.standardizedFileURL)]
        var picks: [(name: String, asset: Asset)] = []
        var count = 0
        func emit(_ main: Candidate, raw: DiskFile? = nil) {
            let files = raw.map { [main.file, $0] } ?? [main.file]
            let asset = Asset(
                id: identifier(files), kind: main.format == .video ? .video : .photo,
                files: files, rawURL: main.format == .raw ? main.file.url : raw?.url,
                date: main.file.modified
            )
            picks.append((main.name, asset))
        }

        while let (url, visible) = pending.popLast() {
            try Task.checkCancellation()
            try autoreleasepool {
                let directory = try Directory(canonical: url)
                var byStem: [String: [Candidate]] = [:]
                try directory.enumerate { name, info in
                    if info.st_mode & S_IFMT == S_IFDIR {
                        guard recursive else { return }
                        let subfolder = url.appendingPathComponent(name, isDirectory: true)
                        let values = try subfolder.resourceValues(forKeys: [.isPackageKey, .isHiddenKey])
                        if values.isPackage != true && values.isHidden != true {
                            pending.append((subfolder, visible.appendingPathComponent(name, isDirectory: true)))
                        }
                        return
                    }
                    guard let (stem, format) = Format.identify(name) else { return }
                    let file = DiskFile(url: visible.appendingPathComponent(name, isDirectory: false),
                                        bytes: info.st_size, modified: info.modificationDate,
                                        inode: info.st_ino, device: info.volumeID)
                    let candidate = Candidate(name: name, format: format, file: file)
                    if format == .video || format == .other {
                        emit(candidate)
                    } else {
                        byStem[stem.lowercased(), default: []].append(candidate)
                    }
                    count += 1
                    if count.isMultiple(of: 256) { progress(count) }
                }

                // Keep ambiguous groups separate. Never sweep up videos, sidecars, or other folders.
                for group in byStem.values {
                    if group.count == 2, let raw = group.first(where: { $0.format == .raw }),
                       let preview = group.first(where: { $0.format == .jpeg || $0.format == .heif }) {
                        emit(preview, raw: raw.file)
                    } else {
                        for candidate in group { emit(candidate) }
                    }
                }
            }
        }
        progress(count)
        try Task.checkCancellation()
        var comparisons = 0
        try picks.sort { lhs, rhs in
            comparisons += 1
            if comparisons.isMultiple(of: 4096) { try Task.checkCancellation() }
            switch lhs.name.localizedStandardCompare(rhs.name) {
            case .orderedSame: return lhs.asset.url.path < rhs.asset.url.path
            case .orderedAscending: return true
            case .orderedDescending: return false
            }
        }
        return picks.map(\.asset)
    }

    static func trash(_ assets: [Asset], root: URL, progress: @escaping @Sendable (Int) -> Void) -> IOReport {
        process(assets, root: root, progress: progress) { asset, directory, _, report in
            var record = TrashRecord(assetID: asset.id, folder: directory.url, parentID: directory.id, entries: [])
            do {
                for file in asset.files {
                    // Finder's API is path-based. Revalidate the directory and file immediately before each move.
                    try directory.requireCurrent()
                    try directory.verify(file)
                    var destination: NSURL?
                    try FileManager.default.trashItem(
                        at: directory.url.appendingPathComponent(file.url.lastPathComponent, isDirectory: false),
                        resultingItemURL: &destination
                    )
                    guard let trashed = destination as URL? else {
                        throw IOIssue("系统未返回移入位置，请在废纸篓中查看 \(file.url.lastPathComponent)")
                    }
                    record.entries.append(.init(file: file, trashed: trashed))
                }
                report.records.append(record)
            } catch {
                if !record.entries.isEmpty {
                    let rollback = restore([record])
                    report.records += rollback.records
                    if !rollback.failures.isEmpty {
                        throw IOIssue("\(error.localizedDescription)，部分文件已移入废纸篓，请检查或尝试恢复")
                    }
                }
                throw error
            }
        }
    }

    static func restore(_ records: [TrashRecord]) -> IOReport {
        var report = IOReport()
        for var record in records {
            autoreleasepool {
                do {
                    let folder = try Directory(canonical: record.folder)
                    guard folder.id == record.parentID else {
                        throw IOIssue("原文件夹已被替换，请从废纸篓手动恢复")
                    }
                    // Preflight the entire pair before touching either destination.
                    for entry in record.entries {
                        try folder.verifyTrashItem(entry)
                        try folder.requireVacant(entry.file.url.lastPathComponent)
                    }
                    var restored = 0
                    do {
                        for entry in record.entries {
                            try folder.restore(entry)
                            restored += 1
                        }
                    } catch {
                        // If an external process claimed a destination mid-restore, roll the first move back.
                        for index in (0..<restored).reversed() {
                            let entry = record.entries[index]
                            do {
                                try folder.rollbackRestore(entry)
                            } catch {
                                record.entries.remove(at: index)
                            }
                        }
                        throw error
                    }
                    report.completed.append(record.assetID)
                } catch {
                    report.records.append(record)
                    let name = record.entries.first?.file.url.lastPathComponent ?? "原文件"
                    report.failures.append("\(name) 恢复失败，\(error.localizedDescription)")
                }
            }
        }
        return report
    }

    static func export(_ assets: [Asset], root: URL, to folder: URL, ratings: [String:Int] = [:],
                       progress: @escaping @Sendable (Int) -> Void) -> IOReport {
        do {
            let output = try Directory.root(folder)
            guard output.id != (try Directory.root(root)).id else {
                throw IOIssue("导出位置与素材文件夹相同，请选择其他文件夹")
            }
            return process(assets, root: root, progress: progress) { asset, source, components, _ in
                let destination = try output.descend(components, create: true)
                var names = asset.files.map(\.url.lastPathComponent)
                let rating = min(5,max(0,ratings[asset.id] ?? 0))
                if rating > 0, let raw = asset.rawURL {
                    names.append(raw.deletingPathExtension().lastPathComponent + ".xmp")
                }
                for name in names { try destination.requireVacant(name) }
                var copies: [(name: String, id: FileIdentity)] = []
                do {
                    // Publish only once both copies are ready. Never replace an existing path.
                    for file in asset.files {
                        copies.append(try source.stage(file, in: destination))
                    }
                    if names.count > copies.count { copies.append(try destination.stageRating(rating)) }
                    for index in names.indices {
                        let target = names[index]
                        let staged = copies[index]
                        try destination.requireIdentity(staged.id, name: staged.name)
                        try destination.rename(staged.name, into: destination, as: target)
                        copies[index].name = target
                    }
                } catch {
                    for copy in copies { destination.discardCopy(copy.name, id: copy.id) }
                    throw error
                }
            }
        } catch {
            return IOReport(failures: [error.localizedDescription])
        }
    }

    private static func process(
        _ assets: [Asset], root: URL, progress: @escaping @Sendable (Int) -> Void,
        action: (Asset, Directory, [String], inout IOReport) throws -> Void
    ) -> IOReport {
        var report = IOReport()
        let base: Directory
        do { base = try Directory.root(root) }
        catch { return IOReport(failures: [error.localizedDescription]) }
        let prefix = root.standardizedFileURL.pathComponents
        for (index, asset) in assets.enumerated() {
            if Task.isCancelled {
                report.failures.append("操作已取消，剩余 \(assets.count - index) 项未处理")
                break
            }
            autoreleasepool {
                do {
                    guard !asset.files.isEmpty, identifier(asset.files) == asset.id else {
                        throw IOIssue("素材记录无效，请刷新")
                    }
                    let parent = asset.url.deletingLastPathComponent().pathComponents
                    guard parent.starts(with: prefix),
                          asset.files.allSatisfy({ $0.url.deletingLastPathComponent().pathComponents == parent }) else {
                        throw IOIssue("素材位置不在当前文件夹内")
                    }
                    let components = Array(parent.dropFirst(prefix.count))
                    let directory = try base.descend(components)
                    for file in asset.files { try directory.verify(file) }
                    try action(asset, directory, components, &report)
                    report.completed.append(asset.id)
                } catch {
                    let name = asset.files.first?.url.lastPathComponent ?? "素材"
                    report.failures.append("\(name)  \(error.localizedDescription)")
                }
            }
            progress(index + 1)
        }
        return report
    }
}

// MARK: - Filesystem primitives

private struct IOIssue: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }

    static func system(_ name: String, _ code: Int32 = errno) -> IOIssue {
        let reason: String
        switch code {
        case ENOENT: reason = "找不到文件，请刷新或检查磁盘连接"
        case EACCES, EPERM, EROFS: reason = "没有访问权限，请检查文件夹与磁盘权限"
        case ENOSPC, EDQUOT: reason = "目标磁盘空间不足"
        case EEXIST: reason = "目标已存在，请先移开同名文件"
        case ELOOP, ENOTDIR: reason = "路径包含链接或已变更，请刷新"
        default: reason = String(cString: strerror(code))
        }
        return IOIssue("\(name)  \(reason)")
    }
}

private struct FileIdentity: Equatable, Codable, Sendable {
    let device: UInt64
    let inode: UInt64
    init(_ info: stat) { device = info.volumeID; inode = info.st_ino }
}

private extension stat {
    var volumeID: UInt64 { UInt64(UInt32(bitPattern: st_dev)) }
    var modificationDate: Date {
        Date(timeIntervalSince1970: Double(st_mtimespec.tv_sec) + Double(st_mtimespec.tv_nsec) / 1_000_000_000)
    }
    func matches(_ file: DiskFile) -> Bool {
        st_mode & S_IFMT == S_IFREG && file.device == volumeID && file.inode == st_ino
            && file.bytes == st_size && file.modified == modificationDate
    }
}

/// Hold directory descriptors while working. All reads, copies and restores use descriptor-relative
/// operations so a symlink swapped into the directory tree cannot redirect a file operation.
private final class Directory {
    let url: URL
    let id: FileIdentity
    private let fd: Int32
    private static let flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC

    var isTrash: Bool {
        url.pathComponents.contains { [".trash", ".trashes"].contains($0.lowercased()) }
    }

    static func root(_ url: URL) throws -> Directory {
        guard url.isFileURL else { throw IOIssue("请选择本地文件夹") }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw IOIssue.system(url.lastPathComponent) }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw IOIssue("请选择文件夹本身，请勿选择链接") }
        // System aliases such as /var → /private/var are valid above the user-selected root.
        guard let path = realpath(url.path, nil) else { throw IOIssue.system(url.lastPathComponent) }
        defer { free(path) }
        let dir = try Directory(canonical: URL(fileURLWithPath: String(cString: path), isDirectory: true))
        guard dir.id == FileIdentity(info) else { throw IOIssue("文件夹已变更，请重新打开") }
        guard !dir.isTrash else { throw IOIssue("无法在废纸篓中整理素材") }
        return dir
    }

    init(canonical url: URL) throws {
        let fd = open(url.path, Self.flags)
        guard fd >= 0 else { throw IOIssue.system(url.lastPathComponent) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let issue = IOIssue.system(url.lastPathComponent)
            close(fd)
            throw issue
        }
        self.url = url
        self.fd = fd
        id = FileIdentity(info)
    }

    deinit { close(fd) }

    func requireCurrent() throws {
        guard try Directory(canonical: url).id == id else { throw IOIssue("文件夹已变更，请刷新") }
    }

    func descend(_ components: [String], create: Bool = false) throws -> Directory {
        var folder = self
        for component in components {
            guard !component.isEmpty, !component.hasPrefix("."), !component.contains("/") else {
                throw IOIssue("文件夹路径无效")
            }
            if create, mkdirat(folder.fd, component, 0o755) != 0, errno != EEXIST {
                throw IOIssue.system(component)
            }
            let child = folder.url.appendingPathComponent(component, isDirectory: true)
            folder = try Directory(canonical: child)
        }
        return folder
    }

    func enumerate(_ visit: (String, stat) throws -> Void) throws {
        let duplicate = dup(fd)
        guard duplicate >= 0 else { throw IOIssue.system(url.lastPathComponent) }
        guard let stream = fdopendir(duplicate) else {
            let issue = IOIssue.system(url.lastPathComponent)
            close(duplicate)
            throw issue
        }
        defer { closedir(stream) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw IOIssue.system(url.lastPathComponent) }
                return
            }
            let type = entry.pointee.d_type
            guard type == DT_REG || type == DT_DIR || type == DT_UNKNOWN else { continue }
            try withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                let name = UnsafeRawPointer(pointer).assumingMemoryBound(to: CChar.self)
                guard name.pointee != 46, let text = String(validatingUTF8: name) else { return }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT { return } // removed by another process while scanning
                    throw IOIssue.system(text)
                }
                let kind = info.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFDIR, info.st_flags & UInt32(UF_HIDDEN) == 0 else { return }
                try visit(text, info)
            }
        }
    }

    func verify(_ file: DiskFile) throws {
        let path = file.url.lastPathComponent
        var info = stat()
        guard fstatat(fd, path, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw IOIssue.system(path) }
        guard info.matches(file) else { throw IOIssue("\(path) 已修改或被替换，请刷新后重试") }
    }

    func requireIdentity(_ id: FileIdentity, name: String) throws {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, FileIdentity(info) == id else {
            throw IOIssue("导出副本已变更")
        }
    }

    func requireVacant(_ name: String) throws {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 else { throw IOIssue.system(name, EEXIST) }
        guard errno == ENOENT else { throw IOIssue.system(name) }
    }

    /// macOS allows access to the exact URL returned by trashItem even if opening or
    /// listing the Trash directory is restricted. Never enumerate the user's Trash.
    func verifyTrashItem(_ entry: TrashRecord.Entry) throws {
        let parent = entry.trashed.deletingLastPathComponent()
        let local = parent.lastPathComponent == ".Trash"
        let volume = parent.deletingLastPathComponent().lastPathComponent == ".Trashes"
            && parent.lastPathComponent == String(getuid())
        guard entry.trashed.isFileURL, local || volume else { throw IOIssue("废纸篓位置异常") }
        let handle = open(entry.trashed.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard handle >= 0 else { throw IOIssue.system(entry.trashed.lastPathComponent) }
        defer { close(handle) }
        var info = stat()
        guard fstat(handle, &info) == 0, info.matches(entry.file) else {
            throw IOIssue("废纸篓中的文件已变更，请手动检查")
        }
    }

    func restore(_ entry: TrashRecord.Entry) throws {
        try verifyTrashItem(entry)
        let name = entry.file.url.lastPathComponent
        guard renameatx_np(AT_FDCWD, entry.trashed.path, fd, name, UInt32(RENAME_EXCL)) == 0 else {
            throw IOIssue.system(name)
        }
    }

    func rollbackRestore(_ entry: TrashRecord.Entry) throws {
        try verify(entry.file)
        let name = entry.file.url.lastPathComponent
        guard renameatx_np(fd, name, AT_FDCWD, entry.trashed.path, UInt32(RENAME_EXCL)) == 0 else {
            throw IOIssue.system(name)
        }
    }

    func rename(_ name: String, into target: Directory, as output: String) throws {
        guard renameatx_np(fd, name, target.fd, output, UInt32(RENAME_EXCL)) == 0 else {
            throw IOIssue.system(output)
        }
    }

    func stageRating(_ rating:Int) throws -> (name:String, id:FileIdentity) {
        let name = ".lumacull-\(UUID().uuidString)"
        let out = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw IOIssue.system("XMP") }
        defer { close(out) }
        var staged = stat()
        guard fstat(out, &staged) == 0 else { throw IOIssue.system("XMP") }
        let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="\(rating)"/>
          </rdf:RDF>
        </x:xmpmeta>
        """
        let id = FileIdentity(staged)
        do {
            let handle = FileHandle(fileDescriptor:out,closeOnDealloc:false)
            try handle.write(contentsOf:Data(xml.utf8))
            try handle.synchronize()
            return (name,id)
        } catch {
            discardCopy(name,id:id)
            throw error
        }
    }

    func stage(_ file: DiskFile, in target: Directory) throws -> (name: String, id: FileIdentity) {
        let source = file.url.lastPathComponent
        let input = openat(fd, source, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard input >= 0 else { throw IOIssue.system(source) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.matches(file) else { throw IOIssue("\(source) 已变更") }
        let name = ".lumacull-\(UUID().uuidString)"
        var staged = stat()
        // Fast, independent copy-on-write clone on APFS. Stream across volumes without loading the file.
        if fclonefileat(input, target.fd, name, UInt32(CLONE_NOOWNERCOPY)) == 0 {
            guard fstatat(target.fd, name, &staged, AT_SYMLINK_NOFOLLOW) == 0 else { throw IOIssue.system(name) }
        } else {
            let copy = openat(target.fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard copy >= 0 else { throw IOIssue.system(source) }
            defer { close(copy) }
            guard fstat(copy, &staged) == 0 else { throw IOIssue.system(source) }
            let options = UInt32(COPYFILE_DATA | COPYFILE_STAT | COPYFILE_XATTR)
            guard fcopyfile(input, copy, nil, options) == 0, fstat(copy, &staged) == 0 else {
                let issue = IOIssue.system(source)
                target.discardCopy(name, id: FileIdentity(staged))
                throw issue
            }
        }
        let identity = FileIdentity(staged)
        guard staged.st_size == file.bytes, fstat(input, &info) == 0, info.matches(file) else {
            target.discardCopy(name, id: identity)
            throw IOIssue("\(source) 导出期间文件发生变化，请刷新")
        }
        return (name, identity)
    }

    /// Only remove a newly-created export copy if the destination still matches our own inode.
    func discardCopy(_ name: String, id: FileIdentity) {
        guard (try? requireIdentity(id, name: name)) != nil else { return }
        unlinkat(fd, name, 0)
    }
}
