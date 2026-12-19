import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import LumaCull

@Suite("Portable presets")
struct PresetTests {
    let sample = Preset(name:"日光 Ⅰ",favorite:true, grade:Grade(ev:-0.18,contrast:5,fade:11),
                        strength:0.61,frame:"signature",
                        fields:FrameFields(brand:false,iso:false,date:false,location:"湖畔",author:"A",caption:"初夏"),
                        longEdge:1080,quality:84)
    func temporary() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        return directory
    }

    @Test("Persist, edit, rename, favorite, duplicate on import and delete")
    @MainActor func store() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at:root) }
        let path = root.appendingPathComponent("presets.json")
        let db = PresetLibrary(file:path)
        let saved = try db.save(sample)
        #expect(PresetLibrary(file:path).items == [saved])
        #expect(throws:PresetError.self) { try db.save(sample) }
        let copy = try #require(db.merge(PresetFile(presets:[sample]).data()).first)
        #expect(copy.id != saved.id && copy.name == sample.name + " (2)")
        var changed = copy
        changed.name = "日光 Ⅱ"; changed.favorite = false
        changed.fields.caption = "风很轻"; changed.quality = 90
        try db.save(changed,replacing:copy.id)
        #expect(db.ordered == [saved,changed])
        try db.remove(saved.id)
        #expect(PresetLibrary(file:path).items == [changed])
        try db.remove(copy.id)
        #expect(PresetLibrary(file:path).readError == nil)
    }

    @Test("Redacted exchange removes free text without editing the user's settings")
    func privacy() throws {
        let original = PresetFile(presets:[sample])
        let share = try PresetFile.parse(original.data(hideText:true))
        #expect(share == [sample.removingText()])
        #expect(!sample.fields.location.isEmpty)
        #expect(share[0].fields.location.isEmpty && share[0].fields.author.isEmpty && share[0].fields.caption.isEmpty)
        #expect(!share[0].fields.iso && !share[0].fields.date && share[0].fields.camera)
        #expect(try PresetFile.parse(original.data()) == [sample])
    }

    @Test("Invalid and conflicting imports preserve the whole original file")
    @MainActor func invalid() throws {
        let root = try temporary()
        defer { try? FileManager.default.removeItem(at:root) }
        let path = root.appendingPathComponent("presets.json")
        let db = PresetLibrary(file:path)
        try db.save(sample)
        let original = try Data(contentsOf:path)
        for bad in ["../sample","portrait",""] {
            var malformed = sample
            malformed.frame = bad
            let bundle = try PresetFile(presets:[sample,malformed]).data()
            #expect(throws:PresetError.self) { try db.merge(bundle) }
        }
        #expect(throws:PresetError.self) { try db.merge(Data(count:PresetFile.maxSize + 1)) }
        #expect(try Data(contentsOf:path) == original)
        try Data("corrupt".utf8).write(to:path)
        #expect(throws:PresetError.self) { try db.remove(db.items[0].id) }
        let damaged = PresetLibrary(file:path)
        #expect(damaged.readError != nil)
        #expect(throws:PresetError.self) { try damaged.save(sample) }
        #expect(try Data(contentsOf:path) == Data("corrupt".utf8))
    }

    @Test("The shared three-platform fixture uses valid frame and color controls")
    func reference() throws {
        let repo = (0..<3).reduce(URL(fileURLWithPath:#filePath)) { a,_ in a.deletingLastPathComponent() }
        let input = try PresetFile.parse(PresetFile.read(repo.appendingPathComponent("qa/presets.json")))
        #expect(input.first?.design == .signature)
        #expect(input.first?.quality == 92)
        #expect(input.first?.fields.lens == false)
        #expect(input.first?.strength == 0.72)
        #expect(Set(FrameDesign.allCases.map(\.code)).count == 9)
    }

    @Test("A preset resizes before matting, never upscales, never overwrites")
    func export() async throws {
        let folder = try temporary()
        defer { try? FileManager.default.removeItem(at:folder) }
        for width in [2160,480] {
            let ctx = try #require(CGContext(data:nil,width:width,height:width/2,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
            ctx.setFillColor(gray:0.6,alpha:1)
            ctx.fill(CGRect(x:0,y:0,width:width,height:width/2))
            let url = folder.appendingPathComponent("DSC_\(width).jpg")
            let out = try #require(CGImageDestinationCreateWithURL(url as CFURL,UTType.jpeg.identifier as CFString,1,nil))
            CGImageDestinationAddImage(out,try #require(ctx.makeImage()),nil)
            try #require(CGImageDestinationFinalize(out))
        }
        let photos = try LibraryIO.scan(folder,recursive:false,progress:{_ in})
        #expect(photos.count == 2)
        for asset in photos {
            let old = try Data(contentsOf:asset.url)
            var setting = sample
            setting.name = "../风光/场景"
            let first = try await setting.export(asset,to:folder)
            let second = try await setting.export(asset,to:folder)
            #expect(first != second && first.deletingLastPathComponent().path == folder.path)
            let src = try #require(CGImageSourceCreateWithURL(first as CFURL,nil))
            let pic = try #require(CGImageSourceCreateImageAtIndex(src,0,nil))
            #expect(pic.width == (asset.name == "DSC_480" ? 480 : 1080))
            #expect(pic.height > pic.width/2)
            #expect(try Data(contentsOf:asset.url) == old)
        }
    }
}
