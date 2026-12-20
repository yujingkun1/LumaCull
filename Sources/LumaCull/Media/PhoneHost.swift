import Foundation
import Network
import Darwin

/// Only these application resources are served. No path received from the socket touches disk.
struct PhoneAssets:Sendable {
    static let names:[String:String] = [
        "index.html":"text/html; charset=utf-8", "app.css":"text/css; charset=utf-8",
        "app.js":"text/javascript", "looks.js":"text/javascript", "media.js":"text/javascript",
        "render.js":"text/javascript", "platform.js":"text/javascript", "sw.js":"text/javascript",
        "app.webmanifest":"application/manifest+json", "vendor/exifr.js":"text/javascript",
        "vendor/fflate.js":"text/javascript", "icon-192.png":"image/png", "icon-512.png":"image/png",
        "apple-touch-icon.png":"image/png"
    ]
    let files:[String:Data]
    static func read(_ name:String) throws -> Data {
        let source = (0..<4).reduce(URL(fileURLWithPath:#filePath)) { url,_ in url.deletingLastPathComponent() }
        let directory = Bundle.main.url(forResource:"web",withExtension:nil)
            ?? source.appendingPathComponent("mobile/web",isDirectory:true)
        let url = directory.appendingPathComponent(name)
        let props = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard props.isRegularFile == true, props.isSymbolicLink != true,
              let size = props.fileSize, size > 0, size <= 4*1024*1024 else { throw PresetError("手机组件不可用，请重新安装拾光") }
        return try Data(contentsOf:url)
    }
    init() throws {
        files = try Self.names.reduce(into:[:]) { values,entry in
            values[entry.key] = try Self.read(entry.key)
        }
    }
    func response(_ request:Data,base:String,host:String) -> Data {
        func packet(_ status:String, type:String = "text/plain", body:Data = Data()) -> Data {
            var data = Data(("HTTP/1.1 " + status + "\r\nContent-Type: " + type +
                "\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n" +
                "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n\r\n").utf8)
            data.append(body)
            return data
        }
        guard request.count <= 16384, let raw = String(data:request,encoding:.utf8),
              let header = raw.components(separatedBy:"\r\n\r\n").first else { return packet("400 Bad Request") }
        let lines = header.components(separatedBy:"\r\n")
        let parts = (lines.first ?? "").split(separator:" ")
        guard parts.count == 3,parts[0] == "GET",parts[2].hasPrefix("HTTP/1."),
              lines.dropFirst().contains(where:{ $0.lowercased() == "host: " + host }),
              parts[1].hasPrefix(base) else { return packet("404 Not Found") }
        let key = parts[1] == base ? "index.html" : String(parts[1].dropFirst(base.count))
        guard let body = files[key], let type = Self.names[key] else { return packet("404 Not Found") }
        return packet("200 OK",type:type,body:body)
    }
}

struct PhoneAddress:Identifiable,Hashable {
    let device:String
    let ip:String
    var id:String { ip }
    static func isLocal(_ ip:String) -> Bool {
        let numbers = ip.split(separator:".",omittingEmptySubsequences:false).compactMap { UInt8($0) }
        guard numbers.count == 4, ip.split(separator:".",omittingEmptySubsequences:false).count == 4 else { return false }
        return numbers[0] == 10 || (numbers[0] == 192 && numbers[1] == 168) ||
               (numbers[0] == 172 && (16...31).contains(numbers[1]))
    }
    static func choices() -> [PhoneAddress] {
        var head:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var result = [PhoneAddress]()
        var current = head
        while let item = current?.pointee {
            current = item.ifa_next
            let name = String(cString:item.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge"), item.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var buffer = [CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(address,socklen_t(address.pointee.sa_len),&buffer,socklen_t(buffer.count),nil,0,NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString:buffer)
            if isLocal(ip), !result.contains(where:{ $0.ip == ip }) { result.append(.init(device:name,ip:ip)) }
        }
        return result.sorted { $0.device.hasPrefix("en") && !$1.device.hasPrefix("en") }
    }
}

final class PhoneHost: @unchecked Sendable {
    private let queue = DispatchQueue(label:"app.lumacull.phone",qos:.utility)
    private let listener:NWListener
    private let assets:PhoneAssets?
    private let live:LiveHTTP?
    private var jobs:[ObjectIdentifier:Task<Void,Never>] = [:]
    private let ip:String
    private var clients:[ObjectIdentifier:NWConnection] = [:]
    private let path = "/" + UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased() + "/"
    private var stopped = false
    init(ip:String,port:UInt16 = 49382,gallery:LiveGallery? = nil) throws {
        guard PhoneAddress.isLocal(ip) || ip == "127.0.0.1",let address = IPv4Address(ip),
              let port = NWEndpoint.Port(rawValue:port) else { throw PresetError("请选择局域网地址") }
        self.ip = ip
        self.assets = gallery == nil ? try PhoneAssets() : nil
        self.live = try gallery.map(LiveHTTP.init)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionDropTime = 30
        let params = NWParameters(tls:nil,tcp:tcp)
        params.requiredLocalEndpoint = .hostPort(host:.ipv4(address),port:port)
        params.allowLocalEndpointReuse = true
        self.listener = try NWListener(using:params)
    }
    func start(_ callback:@escaping @Sendable (Result<String,Error>)->Void) {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self,!stopped else { return }
            switch state {
            case .ready:
                if let port = listener.port { callback(.success("http://\(ip):\(port.rawValue)\(path)")) }
            case .failed(let error), .waiting(let error): callback(.failure(error)); stop()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self,!stopped,clients.count < 40 else { connection.cancel();return }
            if live != nil {
                guard case .hostPort(.ipv4(let address),_) = connection.endpoint,
                      PhoneAddress.isLocal(address.rawValue.map { String($0) }.joined(separator:".")) || (ip == "127.0.0.1" && address == .loopback) else {
                    connection.cancel(); return
                }
            }
            let key = ObjectIdentifier(connection)
            clients[key] = connection
            connection.stateUpdateHandler = { [weak self] status in
                switch status {
                case .failed, .cancelled:
                    self?.jobs.removeValue(forKey:key)?.cancel()
                    self?.clients.removeValue(forKey:key)
                default: break
                }
            }
            connection.start(queue:queue)
            queue.asyncAfter(deadline:.now()+8) { [weak self,weak connection] in
                if self?.jobs[key] == nil { connection?.cancel() }
            }
            read(connection,Data())
        }
        listener.start(queue:queue)
    }
    private func read(_ connection:NWConnection,_ buffer:Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:16384-buffer.count) { [weak self] data,_,eof,error in
            guard let self,!stopped,error == nil,let data,!data.isEmpty,let port = listener.port else {
                connection.cancel(); return
            }
            var request = buffer
            request.append(data)
            if request.range(of:Data("\r\n\r\n".utf8)) != nil {
                let host = "\(ip):\(port.rawValue)"
                if let assets {
                    let bytes = assets.response(request,base:path,host:host)
                    connection.send(content:bytes,completion:.contentProcessed { _ in connection.cancel() })
                } else if let live {
                    let key = ObjectIdentifier(connection)
                    jobs[key] = Task.detached(priority:.userInitiated) { [path,request] in
                        defer { connection.cancel() }
                        let response = await live.respond(request,base:path,host:host)
                        guard !Task.isCancelled, Date() < live.gallery.deadline,
                              await Self.send(response.data,to:connection), let file = response.stream else { return }
                        // Wait for the transport to accept each block before reading another.
                        var remaining = response.remaining
                        while !Task.isCancelled, remaining > 0, Date() < live.gallery.deadline {
                            guard let chunk = try? file.read(upToCount:Int(min(remaining,256*1024))),
                                  !chunk.isEmpty, await Self.send(chunk,to:connection) else { break }
                            remaining -= Int64(chunk.count)
                        }
                    }
                }
            } else if eof || request.count >= 16384 { connection.cancel() }
            else { read(connection,request) }
        }
    }
    private static func send(_ data:Data,to connection:NWConnection) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            connection.send(content:data,completion:.contentProcessed { error in
                continuation.resume(returning:error == nil)
            })
        }
    }
    func stop() {
        queue.async { [self] in
            stopped = true
            listener.cancel()
            jobs.values.forEach { $0.cancel() }
            jobs.removeAll()
            clients.values.forEach { $0.cancel() }
            clients.removeAll()
        }
    }
}
