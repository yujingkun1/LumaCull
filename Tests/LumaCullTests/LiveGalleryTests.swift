import Foundation
import Testing
@testable import LumaCull

@Suite("Shared desktop catalog")
struct LiveGalleryTests {
    @Test("Seek movies using byte ranges including large files")
    func ranges() {
        let size = Int64(10_000_000_000)
        #expect(LiveReply.interval("bytes=0-1",size:size) == 0..<2)
        #expect(LiveReply.interval("bytes=9999999997-",size:size) == (size-3)..<size)
        #expect(LiveReply.interval("bytes=-4",size:size) == (size-4)..<size)
        #expect(LiveReply.interval("bytes=2-9223372036854775807",size:size) == 2..<size)
        for spec in ["", "bytes=1-0","bytes=-0","bytes=1-2,5-6","bytes=10000000000-",
                     "bytes=1-9223372036854775808","bytes=--10","bytes=+1-","bytes=-","bits=1-2"] {
            #expect(LiveReply.interval(spec,size:size) == nil)
        }
        #expect(LiveReply.interval("bytes=-4",size:0) == nil)
    }

    @MainActor private func fixture(_ work:@MainActor (Studio,URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let source = root.appendingPathComponent("Test album")
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
        let s = Studio(catalog:Catalog(directory:root))
        defer {
            s.stopWork()
            s.catalog.flush()
            try? FileManager.default.removeItem(at:root)
        }
        for name in ["A.JPG","A.NEF","A.xmp","B.MP4"] {
            try Data("fixture".utf8).write(to:source.appendingPathComponent(name))
        }
        s.root = source
        s.assets = try LibraryIO.scan(source,recursive:false,progress:{_ in})
        s.byID = Dictionary(uniqueKeysWithValues:s.assets.map { ($0.id,$0) })
        s.recount()
        s.applyFilters()
        try await work(s,source)
    }

    @Test("Only opted-in media and single-field edits are available")
    @MainActor func edit() async throws {
        try await fixture { s,source in
            try s.beginSharing(ip:"127.0.0.1",port:0)
            let gallery = try #require(s.live)
            let http = try LiveHTTP(gallery)
            let host = "127.0.0.1:49383"
            let base = "/test-session/"
            let headers = "Origin: http://\(host)\r\nX-LumaCull: 1\r\n"
            func request(_ key:String, _ method:String = "GET", _ custom:String = "") async -> String {
                let request = "\(method) \(key) HTTP/1.1\r\nHost: \(host)\r\n\(custom)\r\n"
                let reply = await http.respond(Data(request.utf8),base:base,host:host)
                return String(decoding:reply.data,as:UTF8.self)
            }
            let catalog = await request(base+"catalog")
            #expect(catalog.contains("A.JPG") && catalog.contains("B.MP4"))
            #expect(!catalog.contains("A.NEF") && !catalog.contains("A.xmp") && !catalog.contains(source.path))
            for key in ["catalog","A.JPG","../A.JPG","app.js","index.html","thumb/2","preview/1","video/0","mark/0/flag/none/reject"] {
                let response = await request(key == "catalog" ? "/other/catalog" : base+key)
                #expect(response.hasPrefix("HTTP/1.1 404"))
            }
            let mark = base+"mark/0/flag/none/reject"
            for authorization in ["","Origin: http://\(host)\r\n","X-LumaCull: 1\r\n",
                                  headers+"Content-Length: 5\r\n",headers+"Origin: http://\(host)\r\n"] {
                let response = await request(mark,"POST",authorization)
                #expect(response.hasPrefix("HTTP/1.1 4"))
            }
            for key in ["mark/0/flag/none/delete","delete/0","mark/0/stars/0/6","mark/1/flag/none/pick/"] {
                let response = await request(base+key,"POST",headers)
                #expect(response.hasPrefix("HTTP/1.1 4"))
            }
            #expect(s.tally.rejected == 0 && s.undoMarks.isEmpty)
            let first = await request(mark,"POST",headers)
            let second = await request(mark,"POST",headers)
            for packet in [first,second] {
                #expect(packet.hasPrefix("HTTP/1.1 200"))
                let body = try #require(packet.components(separatedBy:"\r\n\r\n").last)
                let decoded = try JSONSerialization.jsonObject(with:Data(body.utf8)) as? NSDictionary
                #expect(decoded == ["id":0,"stars":0,"flag":"reject"] as NSDictionary)
            }
            #expect(s.tally.rejected == 1 && s.undoMarks.count == 1)
            s.shelf(.rejected)
            s.requestTrash()
            #expect(s.panel == .trash && s.pending.first?.files.count == 2)
            let locked = await request(base+"mark/0/flag/reject/none","POST",headers)
            #expect(locked.hasPrefix("HTTP/1.1 423"))
            s.dismiss()
            s.undo()
            #expect(s.tally.rejected == 0 && gallery.changes(since:1)?.items.first?.flag == "none")
            try Data("fixture".utf8).write(to:source.appendingPathComponent("A.NEF"),options:.atomic)
            let replaced = await request(mark,"POST",headers)
            #expect(replaced.hasPrefix("HTTP/1.1 409"))
            let video = source.appendingPathComponent("B.MP4")
            try FileManager.default.removeItem(at:video)
            try FileManager.default.createSymbolicLink(at:video,withDestinationURL:source.appendingPathComponent("A.JPG"))
            let bad = await request(base+"video/1")
            #expect(bad.hasPrefix("HTTP/1.1 410"))
            #expect(s.tally.rejected == 0)
            s.stopWork()
            #expect(s.live == nil && gallery.changes(since:0) == nil)
        }
    }

    @Test("Expiry revokes a gallery even when its QR sheet is folded")
    @MainActor func expiry() async throws {
        try await fixture { s,_ in
            try s.beginSharing(ip:"127.0.0.1",port:0,lifetime:0.3)
            let first = try #require(s.live)
            s.dismiss()
            #expect(s.live === first)
            for _ in 0..<80 where s.live != nil { try await Task.sleep(for:.milliseconds(30)) }
            #expect(s.live == nil)
            try s.beginSharing(ip:"127.0.0.1",port:0)
            let response = first.edit(0,field:"stars",expected:"0",value:"4")
            #expect(String(decoding:response.data,as:UTF8.self).hasPrefix("HTTP/1.1 410"))
            #expect(s.undoMarks.isEmpty)
        }
    }
}
