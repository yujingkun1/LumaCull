import Foundation
import Testing
@testable import LumaCull

/// All filesystem tests use unique, isolated temporary trees and synthetic file contents.
private struct Fixture {
    let root: URL
    let source: URL
    let destination: URL
    let name = UUID().uuidString
    let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("LumaCull-IO-\(name)", isDirectory: true)
        source = root.appendingPathComponent("相机 01", isDirectory: true)
        destination = root.appendingPathComponent("导出", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    @discardableResult
    func file(_ path: String, _ contents: String = "test", in dir: URL? = nil) throws -> URL {
        let url = (dir ?? source).appendingPathComponent(path, isDirectory: false)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    func cleanup() { try? fm.removeItem(at: root) }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    func scan(_ recursive: Bool = true) throws -> [Asset] {
        try LibraryIO.scan(source, recursive: recursive, progress: { _ in })
    }
}

@Suite("Local media file operations")
struct IOTests {
    @Test("Natural sorting, stem pairing, video independence and traversal policy")
    func scan() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.file("DSC_10.mov")
        let jpeg = try f.file("DSC_2.JPG")
        let raw = try f.file("dsc_2.NEF")
        try f.file("DSC_2.MP4")
        try f.file("DSC_2.xmp")
        try f.file("DSC_1.nef")
        try f.file("DSC_1.hif")
        try f.file(".hidden/photo.jpg")
        try f.file(".unlisted.jpg")
        try f.file("App.app/Contents/Resources/embedded.jpg")
        try f.file("nested/DSC_3.cr3")
        let nested = try f.scan()
        #expect(nested.map(\.url.lastPathComponent) == [
            "DSC_1.hif", "DSC_2.JPG", "DSC_2.MP4", "DSC_3.cr3", "DSC_10.mov"
        ])
        #expect(nested.filter(\.isPair).count == 2)
        #expect(nested.filter { $0.kind == .video }.count == 2)
        let pair = try #require(nested.first { $0.url == jpeg })
        #expect(pair.rawURL == raw)
        #expect(pair.files.map(\.url) == [jpeg, raw])
        #expect(pair.bytes == 8)
        #expect(try f.scan(false).count == 4)
        #expect(try f.scan().map(\.id) == nested.map(\.id))
    }

    @Test("Ambiguous and split-directory companions stay separate")
    func ambiguous() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for file in ["one.cr3", "one.nef", "one.jpg", "two.jpg", "x/two.nef", "x/Apple.png"] {
            try f.file(file)
        }
        let assets = try f.scan()
        #expect(assets.count == 6)
        #expect(Set(assets.map(\.id)).count == 6)
        #expect(assets.filter(\.isPair).isEmpty)
        #expect(assets.compactMap(\.rawURL).count == 3)
    }

    @Test("Replaced and absent companions block the whole operation")
    func replaced() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let jpeg = try f.file("\(f.name).JPG")
        let raw = try f.file("\(f.name).NEF")
        let old = try f.scan()
        try f.fm.moveItem(at: raw, to: f.root.appendingPathComponent("moved.nef"))
        let missing = LibraryIO.trash(old, root: f.source, progress: { _ in })
        #expect(missing.completed.isEmpty && missing.records.isEmpty && missing.failures.count == 1)
        #expect(f.exists(jpeg))
        try f.file(raw.lastPathComponent)
        #expect(try f.scan().first?.id != old.first?.id)
        let report = LibraryIO.trash(old, root: f.source, progress: { _ in })
        #expect(report.completed.isEmpty && report.records.isEmpty && report.failures.count == 1)
        #expect(f.exists(jpeg) && f.exists(raw))
        let export = LibraryIO.export(old, root: f.source, to: f.destination, progress: { _ in })
        #expect(export.completed.isEmpty && export.failures.count == 1)
        #expect(try f.fm.contentsOfDirectory(atPath: f.destination.path).isEmpty)
    }

    @Test("Ignored symlinks cannot redirect a scan, export or trash")
    func symlinks() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let original = try f.file("sub/\(f.name).jpg")
        let outside = try f.file("outside.jpg", in: f.root)
        try f.fm.createSymbolicLink(at: f.source.appendingPathComponent("link.jpg"), withDestinationURL: outside)
        let linkFolder = f.source.appendingPathComponent("dir-link")
        try f.fm.createSymbolicLink(at: linkFolder, withDestinationURL: f.root)
        let assets = try f.scan()
        #expect(assets.count == 1)
        #expect(throws: (any Error).self) {
            try LibraryIO.scan(linkFolder, recursive: true, progress: { _ in })
        }
        try f.fm.createSymbolicLink(at: f.destination.appendingPathComponent("sub"), withDestinationURL: f.root)
        let export = LibraryIO.export(assets, root: f.source, to: f.destination, progress: { _ in })
        #expect(export.completed.isEmpty && export.failures.count == 1)
        #expect(!f.exists(f.root.appendingPathComponent("\(f.name).jpg")))
        let parent = original.deletingLastPathComponent()
        let moved = f.root.appendingPathComponent("moved")
        try f.fm.moveItem(at: parent, to: moved)
        try f.fm.createSymbolicLink(at: parent, withDestinationURL: moved)
        let report = LibraryIO.trash(assets, root: f.source, progress: { _ in })
        #expect(report.completed.isEmpty && report.failures.count == 1)
        #expect(f.exists(original) && f.exists(outside))
    }

    @Test("Export preserves hierarchy and pairs without replacing an existing path")
    func export() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let jpg = try f.file("DCIM 100/旅途 #1.jpg", "jpg")
        try f.file("DCIM 100/旅途 #1.nef", "raw")
        let existing = try f.file("DCIM 100/旅途 #1.nef", "existing", in: f.destination)
        let preview = existing.deletingPathExtension().appendingPathExtension("jpg")
        let assets = try f.scan()
        let same = LibraryIO.export(assets, root: f.source, to: f.source, progress: { _ in })
        #expect(same.completed.isEmpty && !same.failures.isEmpty)
        let clash = LibraryIO.export(assets, root: f.source, to: f.destination, progress: { _ in })
        #expect(clash.completed.isEmpty && clash.failures.count == 1)
        #expect(!f.exists(preview))
        #expect(try Data(contentsOf: existing) == Data("existing".utf8))
        try f.fm.removeItem(at: existing)
        let copied = LibraryIO.export(assets, root: f.source, to: f.destination, progress: { _ in })
        #expect(copied.completed == assets.map(\.id))
        #expect(copied.failures.isEmpty)
        #expect(try Data(contentsOf: existing) == Data("raw".utf8))
        #expect(try Data(contentsOf: preview) == Data("jpg".utf8))
        try Data("edited".utf8).write(to: preview)
        #expect(try Data(contentsOf: jpg) == Data("jpg".utf8))
    }

    @Test("System Trash round-trip, persisted undo, same-name collision and sidecar safety")
    func trashAndRestore() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let base = "DCIM/\(f.name)"
        let jpeg = try f.file(base + ".JPG", "preview")
        let raw = try f.file(base + ".NEF", "original")
        let movie = try f.file(base + ".MOV")
        let sidecar = try f.file(base + ".XMP")
        let pair = try #require(f.scan().filter(\.isPair).first)
        let deleted = LibraryIO.trash([pair], root: f.source, progress: { _ in })
        #expect(deleted.completed == [pair.id] && deleted.failures.isEmpty)
        #expect(deleted.records.count == 1)
        #expect(f.exists(movie) && f.exists(sidecar))
        #expect(!f.exists(jpeg) && !f.exists(raw))
        let replacement = try f.file(base + ".NEF", "new")
        let data = try PropertyListEncoder().encode(deleted.records)
        let records = try PropertyListDecoder().decode([TrashRecord].self, from: data)
        let blocked = LibraryIO.restore(records)
        #expect(blocked.failures.count == 1 && blocked.records.count == 1)
        #expect(!f.exists(jpeg))
        #expect(try Data(contentsOf: replacement) == Data("new".utf8))
        try f.fm.removeItem(at: replacement)
        let restored = LibraryIO.restore(blocked.records)
        #expect(restored.completed == [pair.id])
        #expect(restored.failures.isEmpty)
        #expect(restored.records.isEmpty)
        #expect(try Data(contentsOf: jpeg) == Data("preview".utf8))
        #expect(try Data(contentsOf: raw) == Data("original".utf8))
        #expect(try f.scan().filter(\.isPair).first?.id == pair.id)
    }
}

extension IOTests {
    @Test("Sidecar export is opt-in, never overwrites existing XMP and does not modify the source")
    func sidecar() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.file("Shot.JPG")
        try f.file("shot.NEF")
        let sourceSidecar = try f.file("shot.xmp","original")
        let shots = try f.scan()
        let id = try #require(shots.first?.id)
        let target = try f.file("shot.xmp","existing",in:f.destination)
        let conflict = LibraryIO.export(shots, root:f.source, to:f.destination, ratings:[id:4],progress:{_ in})
        #expect(conflict.completed.isEmpty)
        #expect(try String(contentsOf:target,encoding:.utf8) == "existing")
        #expect(!f.exists(f.destination.appendingPathComponent("shot.NEF")))
        try FileManager.default.removeItem(at:target)
        let report = LibraryIO.export(shots,root:f.source,to:f.destination,ratings:[id:4],progress:{_ in})
        #expect(report.completed == [id])
        #expect(try String(contentsOf:target,encoding:.utf8).contains("xmp:Rating=\"4\""))
        #expect(try String(contentsOf:sourceSidecar,encoding:.utf8) == "original")
    }
}

@Suite("Copy kept originals")
@MainActor
struct PickCopyTests {
    private func setup(_ f:Fixture) throws -> Studio {
        for file in ["trip/DSC_2.NEF","trip/DSC_2.JPG","trip/DSC_2.xmp","DSC_3.MOV","DSC_4.JPG","DSC_5.JPG"] {
            try f.file(file,file)
        }
        let s = Studio(catalog:Catalog(directory:f.root))
        s.root = f.source
        s.assets = try f.scan()
        s.byID = Dictionary(uniqueKeysWithValues:s.assets.map { ($0.id,$0) })
        s.recount()
        s.applyFilters()
        s.changeMarks(Set(s.assets.prefix(2).map(\.id))) { $0.flag = .pick; $0.stars = 4 }
        s.changeMarks([s.assets[2].id]) { $0.flag = .reject }
        s.shelf(.picks)
        s.filters.pane = .photos
        s.applyFilters()
        s.show(.copyPicks)
        return s
    }

    @Test("Whole folder ignores focus and pane, filtered scope honors both kind and rating")
    func whole() async throws {
        let f = try Fixture()
        let s = try setup(f)
        defer { s.catalog.flush(); f.cleanup() }
        let plan = s.pickCopyPlan(filtered:false)
        #expect(plan.total == 2 && plan.visible == 1 && plan.pairs == 1 && plan.files == 3)
        #expect(s.pickCopyPlan(filtered:true).items.count == 1)
        s.filters.minStars = 5
        s.applyFilters()
        #expect(s.pickCopyPlan(filtered:true).items.isEmpty)
        #expect(s.confirmPickCopy(plan,to:f.source) != nil)
        s.includeXMP = true
        #expect(s.confirmPickCopy(plan,to:f.destination) == nil)
        while s.blocked { try await Task.sleep(for:.milliseconds(10)) }
        for path in ["trip/DSC_2.JPG","trip/DSC_2.NEF","DSC_3.MOV"] {
            #expect(try Data(contentsOf:f.destination.appendingPathComponent(path)) == Data(path.utf8))
        }
        #expect(try String(contentsOf:f.destination.appendingPathComponent("trip/DSC_2.xmp"),encoding:.utf8).contains("Rating"))
        #expect(!f.exists(f.destination.appendingPathComponent("DSC_4.JPG")))
        #expect(!f.exists(f.destination.appendingPathComponent("DSC_5.JPG")))
        #expect(s.tally.picks == 2 && s.tally.rejected == 1)
        #expect(try f.scan().map(\.id) == s.assets.map(\.id))
    }

    @Test("Cancel, stale phone edits, changed XMP and different sessions never start copying")
    func stale() throws {
        let f = try Fixture()
        let s = try setup(f)
        defer { s.catalog.flush(); f.cleanup() }
        s.includeXMP = true
        let plan = s.pickCopyPlan(filtered:false)
        s.dismiss()
        #expect(s.confirmPickCopy(plan,to:f.destination) != nil)
        s.show(.copyPicks)
        s.changeMarks([s.assets[0].id]) { $0.stars = 2 }
        #expect(s.confirmPickCopy(plan,to:f.destination) != nil)
        s.includeXMP = false
        s.changeMarks([s.assets[0].id]) { $0.flag = .reject }
        s.changeMarks([s.assets[3].id]) { $0.flag = .pick }
        #expect(s.tally.picks == plan.total)
        #expect(s.confirmPickCopy(plan,to:f.destination) != nil)
        let fresh = s.pickCopyPlan(filtered:false)
        s.stopWork()
        #expect(s.confirmPickCopy(fresh,to:f.destination) != nil)
        #expect(!s.blocked)
        #expect(try f.fm.contentsOfDirectory(atPath:f.destination.path).isEmpty)
    }

    @Test("Filtered copy preserves both parts of a pair on a destination collision")
    func filtered() async throws {
        let f = try Fixture()
        let s = try setup(f)
        defer { s.catalog.flush(); f.cleanup() }
        let existing = try f.file("trip/DSC_2.NEF","keep",in:f.destination)
        let plan = s.pickCopyPlan(filtered:true)
        #expect(plan.items.count == 1 && plan.videos == 0)
        #expect(s.confirmPickCopy(plan,to:f.destination) == nil)
        while s.blocked { try await Task.sleep(for:.milliseconds(10)) }
        #expect(try Data(contentsOf:existing) == Data("keep".utf8))
        #expect(!f.exists(f.destination.appendingPathComponent("trip/DSC_2.JPG")))
        #expect(!f.exists(f.destination.appendingPathComponent("DSC_3.MOV")))
        #expect(!s.errors.isEmpty && s.tally.picks == 2)
    }
}
