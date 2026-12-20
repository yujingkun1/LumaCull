import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A bounded response, followed only for movies by a file stream. The handle is
/// opened and verified before we promise bytes to the video player.
struct LiveReply: Sendable {
    let data:Data
    let stream:FileHandle?
    let remaining:Int64
    static let missing = LiveReply("404 Not Found")
    static let gone = LiveReply("410 Gone")
    static let conflict = LiveReply("409 Conflict")

    init(_ status:String, _ type:String = "text/plain", _ body:Data = Data(),
         extra:String = "", file:FileHandle? = nil, length:Int64? = nil) {
        stream = file
        remaining = file == nil ? 0 : (length ?? 0)
        let size = length ?? Int64(body.count)
        let policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
            "img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; " +
            "frame-ancestors 'none'; form-action 'none'; base-uri 'none'"
        var packet = Data(("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(size)\r\n" +
            "Connection: close\r\nCache-Control: no-store, private\r\nReferrer-Policy: same-origin\r\n" +
            "X-Content-Type-Options: nosniff\r\nCross-Origin-Resource-Policy: same-origin\r\n" +
            "Content-Security-Policy: \(policy)\r\n\(extra)\r\n").utf8)
        packet.append(body)
        data = packet
    }

    static func json<T:Encodable>(_ value:T) -> Self {
        guard let data = try? JSONEncoder().encode(value) else { return .init("500 Internal Server Error") }
        return .init("200 OK","application/json; charset=utf-8",data)
    }

    /// Support Safari's tiny probe, seeking and suffix requests without loading a movie into RAM.
    static func interval(_ header:String, size:Int64) -> Range<Int64>? {
        guard size > 0, header.lowercased().hasPrefix("bytes=") else { return nil }
        let values = header.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
        guard values.count == 2, values.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        if values[0].isEmpty {
            guard let suffix = Int64(values[1]), suffix > 0 else { return nil }
            return max(0,size-suffix)..<size
        }
        guard let start = Int64(values[0]), start < size else { return nil }
        if values[1].isEmpty { return start..<size }
        guard let end = Int64(values[1]), end >= start else { return nil }
        return start..<(min(size-1,end)+1)
    }

    static func video(_ file:DiskFile, range:String?, head:Bool) -> Self {
        guard let handle = LibraryIO.readHandle(file) else { return .gone }
        let size = file.bytes
        var span = Int64(0)..<size
        var headers = "Accept-Ranges: bytes\r\n"
        if let range {
            guard let portion = interval(range,size:size) else {
                return .init("416 Range Not Satisfiable",extra:headers+"Content-Range: bytes */\(size)\r\n")
            }
            span = portion
            headers += "Content-Range: bytes \(span.lowerBound)-\(span.upperBound-1)/\(size)\r\n"
        }
        let mime = UTType(filenameExtension:file.url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        do { try handle.seek(toOffset:UInt64(span.lowerBound)) } catch { return .gone }
        return .init(range == nil ? "200 OK" : "206 Partial Content",mime,extra:headers,
                     file:head ? nil : handle,length:span.upperBound - span.lowerBound)
    }
}

struct LiveHTTP: Sendable {
    private static let types = ["live.html":"text/html; charset=utf-8","live.css":"text/css; charset=utf-8",
                                "live.js":"text/javascript; charset=utf-8","icon-192.png":"image/png"]
    private let files:[String:LiveReply]
    let gallery:LiveGallery
    private static let encoder = DecodeLane("phone",width:2,qos:.userInitiated)
    private let cache = EncodedCache()
    // NSCache is thread-safe. Keep rendered JPEGs only for this share and
    // re-check the source identity even on cache hits.
    private final class EncodedCache: @unchecked Sendable {
        let images = NSCache<NSString,NSData>()
        init() {
            images.totalCostLimit = 32*1024*1024
            images.countLimit = 500
        }
    }

    init(_ gallery:LiveGallery) throws {
        self.gallery = gallery
        files = try Self.types.reduce(into:[:]) { result, pair in
            let data = try PhoneAssets.read(pair.key)
            result[pair.key] = LiveReply("200 OK",pair.value,data)
        }
    }

    private func preview(_ asset:Asset, side:Int) async -> LiveReply {
        guard LibraryIO.unchanged(asset) else { return .missing }
        let key = "\(asset.id):\(side)" as NSString
        if let encoded = cache.images.object(forKey:key) { return .init("200 OK","image/jpeg",encoded as Data) }
        guard let image = await Preview.image(asset,maxPixel:side),
              !Task.isCancelled, LibraryIO.unchanged(asset) else { return .missing }
        // Re-encode rendered pixels only, never send the source JPEG or its EXIF/GPS.
        let data:Data? = await Self.encoder.run {
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil) else { return nil }
            let opts = [kCGImageDestinationLossyCompressionQuality:side > 640 ? 0.88 : 0.77] as CFDictionary
            CGImageDestinationAddImage(dest,image,opts)
            guard CGImageDestinationFinalize(dest) else { return nil }
            return bytes as Data
        }
        guard let data else { return .missing }
        cache.images.setObject(data as NSData,forKey:key,cost:data.count)
        return .init("200 OK","image/jpeg",data)
    }

    func respond(_ data:Data, base:String, host:String) async -> LiveReply {
        guard data.count <= 16384, data.suffix(4) == Data("\r\n\r\n".utf8),
              let text = String(data:data.dropLast(4),encoding:.utf8), !Task.isCancelled,
              Date() < gallery.deadline else { return .missing }
        let lines = text.components(separatedBy:"\r\n")
        let request = (lines.first ?? "").split(separator:" ")
        guard request.count == 3, request[2] == "HTTP/1.1" || request[2] == "HTTP/1.0",
              request[1].hasPrefix(base), request[1].utf8.allSatisfy({ $0 < 128 }) else { return .missing }
        var headers = [String:String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of:":") else { return .missing }
            let key = line[..<colon].lowercased()
            guard headers[key] == nil else { return .missing }
            headers[key] = line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
        }
        guard headers["host"] == host, headers["transfer-encoding"] == nil,
              (headers["content-length"] ?? "0") == "0",
              headers["origin"] == nil || headers["origin"] == "http://\(host)" else { return .missing }
        let method = request[0]
        let key = String(request[1].dropFirst(base.count))
        if method == "GET" {
            if let resource = files[key.isEmpty ? "live.html" : key] { return resource }
            if key == "catalog" { return await gallery.catalog() }
        }
        let parts = key.components(separatedBy:"/")
        guard parts.count >= 2, let id = Int(parts[1]), id >= 0, parts[1] == String(id) else { return .missing }
        if method == "GET", parts.count == 2, parts[0] == "changes" {
            guard let page = await gallery.changes(since:id) else { return .conflict }
            return .json(page)
        }
        guard let asset = gallery.assets[safe:id] else { return .missing }
        if method == "POST", parts.count == 5, parts[0] == "mark" {
            guard headers["origin"] == "http://\(host)", headers["x-lumacull"] == "1" else { return .init("403 Forbidden") }
            guard LibraryIO.unchanged(asset) else { return .conflict }
            return await gallery.edit(id,field:parts[2],expected:parts[3],value:parts[4])
        }
        guard parts.count == 2 else { return .missing }
        switch (method,parts[0]) {
        case ("GET","thumb"): return await preview(asset,side:384)
        case ("GET","preview") where asset.kind == .photo: return await preview(asset,side:2048)
        case ("GET","video"), ("HEAD","video"):
            guard asset.kind == .video else { return .missing }
            return .video(asset.files[0],range:headers["range"],head:method == "HEAD")
        default: return .missing
        }
    }
}
