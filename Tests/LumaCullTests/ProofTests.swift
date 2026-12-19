import Foundation
import Testing
import ImageIO
@testable import LumaCull

@Suite("A4 contact sheet")
struct ProofTests {
    @Test("Count rows consistently for both densities")
    func layout() {
        let dense = ProofPageLayout()
        let large = ProofPageLayout(columns:3)
        #expect(dense.count(0) == 0)
        #expect(dense.count(20) == 1)
        #expect(dense.count(21) == 2)
        #expect(large.count(12) == 1)
        #expect(large.count(13) == 2)
        #expect(large.count(240) == 20)
    }
    @Test("Report missing previews by page, keep A4 300 dpi, protect existing pages")
    func paper() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:folder) }
        let source = folder.appendingPathComponent("无法预览.jpg")
        try Data("placeholder".utf8).write(to:source)
        let proof = ProofPageLayout(columns:3,heading:"九月 · 旅途",showStars:false)
        let item = try #require(LibraryIO.scan(folder,recursive:false,progress:{_ in}).first)
        let entries = Array(repeating:ProofPageLayout.Cell(asset:item,stars:5),count:13)
        let first = try await proof.save(entries,page:1,folder:folder)
        #expect(first.missing == [source.lastPathComponent])
        let second = try await proof.save(entries,page:1,folder:folder)
        #expect(first.url != second.url)
        let encoded = try #require(CGImageSourceCreateWithURL(first.url as CFURL,nil))
        let attributes = try #require(CGImageSourceCopyPropertiesAtIndex(encoded,0,nil) as? [CFString:Any])
        #expect(attributes[kCGImagePropertyPixelWidth] as? Int == 2480)
        #expect(attributes[kCGImagePropertyPixelHeight] as? Int == 3508)
        #expect(attributes[kCGImagePropertyDPIWidth] as? Int == 300)
        #expect(try Data(contentsOf:source) == Data("placeholder".utf8))
    }
}
