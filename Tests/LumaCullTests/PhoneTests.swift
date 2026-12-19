import Testing
import Foundation
@testable import LumaCull

@Suite("Phone browser entry")
struct PhoneTests {
    @Test("Only choose local IPv4 adapters")
    func interfaces() {
        for value in ["10.10.1.86","192.168.8.7","172.16.0.3","172.31.255.254"] {
            #expect(PhoneAddress.isLocal(value))
        }
        for value in ["0.0.0.0","localhost","127.0.0.1","172.32.8.1","192.168.778.1","172.15.0.1","10.1"] {
            #expect(!PhoneAddress.isLocal(value))
        }
    }
    @Test("Serve the complete iPhone page through a temporary loopback listener")
    func loopback() async throws {
        let server = try PhoneHost(ip:"127.0.0.1",port:0)
        defer { server.stop() }
        let address:String = try await withCheckedThrowingContinuation { c in
            server.start { result in c.resume(with:result) }
        }
        let base = try #require(URL(string:address))
        #expect(base.host == "127.0.0.1")
        #expect(PhoneSheet.code(address) != nil)
        let session = URLSession(configuration:.ephemeral)
        defer { session.finishTasksAndInvalidate() }
        for filename in [""] + Array(PhoneAssets.names.keys) {
            let target = filename.isEmpty ? base : base.appendingPathComponent(filename)
            let (data,response) = try await session.data(from:target)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            #expect(!data.isEmpty)
            if filename.isEmpty { #expect(String(decoding:data,as:UTF8.self).contains("platform.js")) }
        }
        let (_,response) = try await session.data(from:base.deletingLastPathComponent().appendingPathComponent("index.html"))
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
    }
    @Test("Never serve or accept photos, folders or account data")
    func scope() throws {
        let assets = try PhoneAssets()
        for path in ["/","/session/../","/session/DSC_1.jpg","/session/manifest.txt","/other/index.html","/session/../../README.md","/session/vendor/"] {
            let request = Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:8080\r\n\r\n".utf8)
            let reply = assets.response(request,base:"/session/",host:"127.0.0.1:8080")
            #expect(String(decoding:reply,as:UTF8.self).hasPrefix("HTTP/1.1 404"))
        }
    }
}

@Suite("Phone-to-desktop decisions")
struct ManifestTests {
    let heading = "\u{feff}文件名\t标记\t星级\t类型\t字节数\r\n"
    @Test("Read a UTF-8 phone list without adopting rejects, overwriting prior stars or guessing duplicates")
    func selections() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:folder.appendingPathComponent("sub"),withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:folder) }
        let filenames = ["ABC.jpg","ABC.NEF","雪.JPG","X.png","F.mp4","Y.jpg","Z.jpg","sub/Z.jpg","N.jpg"]
        for name in filenames { try Data("123".utf8).write(to:folder.appendingPathComponent(name)) }
        let assets = try LibraryIO.scan(folder,recursive:true,progress:{_ in})
        func key(_ stem:String) throws -> String { try #require(assets.first { $0.name == stem }).id }
        var entries = [String:Entry]()
        entries[try key("Y")] = Entry(mark:Decision(flag:.reject,stars:1))
        entries[try key("雪")] = Entry(mark:Decision(flag:.neutral,stars:5))
        let rows = ["dcim/abc.JPG\t保留\t4\t照片\t3","ABC.NEF\t保留\t4\t照片\t3",
                    "雪.jpg\t保留\t3\t照片\t3","X.png\t待复核\t5\t照片\t3",
                    "F.mp4\t未标记\t3\t视频\t3","Y.jpg\t保留\t3\t照片\t3",
                    "Z.jpg\t保留\t5\t照片\t3","N.jpg\t保留\t2\t照片\t4"]
        let encoded = Data((heading + rows.joined(separator:"\r\n")).utf8)
        let result = try PhoneSelection(encoded,assets:assets,entries:entries)
        #expect(result.changes.count == 3)
        #expect(result.picks == 2 && result.ranked == 2)
        let pair = try key("ABC"), snow = try key("雪"), movie = try key("F")
        #expect(result.changes[pair] == Decision(flag:.pick, stars:4))
        #expect(result.changes[snow] == Decision(flag:.pick, stars:5))
        #expect(result.changes[movie] == Decision(flag:.neutral,stars:3))
        try Data("456".utf8).write(to:folder.appendingPathComponent("ABC.NEF"),options:.atomic)
        let rechecked = try PhoneSelection(encoded,assets:assets,entries:entries)
        #expect(rechecked.changes[pair] == nil)
    }
    @Test("Reject malformed rows atomically and bound imported data")
    func broken() {
        for payload in [Data(),Data("invalid".utf8),Data((heading+"量.jpg\t保留\t6\t照片\t23").utf8),
                        Data(count:PhoneSelection.limit+1)] {
            #expect(throws:PresetError.self) { try PhoneSelection(payload,assets:[],entries:[:]) }
        }
    }
}
