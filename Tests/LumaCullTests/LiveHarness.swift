import Testing
import Foundation
import ImageIO
import CoreGraphics
@testable import LumaCull

/// Optional browser integration harness. Test module only, loopback only.
/// The temporary directory is owned by the QA runner. No delete command exists.
@Test("Loopback live gallery for browser acceptance")
@MainActor func liveHarness() async throws {
    guard let location = ProcessInfo.processInfo.environment["LUMACULL_LIVE_QA"],
          ProcessInfo.processInfo.environment["LUMACULL_TEST_HOME"] != nil else { return }
    let root = URL(fileURLWithPath:location,isDirectory:true)
    let s = Studio(catalog:Catalog(directory:root.appendingPathComponent("catalog")))
    defer { s.stopWork(); s.catalog.flush() }
    s.autoAI = false
    s.open(root.appendingPathComponent("media"))
    while s.scanning { try await Task.sleep(for:.milliseconds(30)) }
    try s.beginSharing(ip:"127.0.0.1",port:0)
    let start = Date()
    while s.live?.url == "", Date().timeIntervalSince(start) < 10 { try await Task.sleep(for:.milliseconds(25)) }
    let url = try #require(s.live?.url)
    let code = try #require(PhoneSheet.code(url))
    let w = code.width + 80
    let ctx = try #require(CGContext(data:nil,width:w,height:w,bitsPerComponent:8,bytesPerRow:0,
        space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue))
    ctx.interpolationQuality = .none
    ctx.setFillColor(gray:1,alpha:1)
    ctx.fill(CGRect(x:0,y:0,width:w,height:w))
    ctx.draw(code,in:CGRect(x:40,y:40,width:w-80,height:w-80))
    let dest = try #require(CGImageDestinationCreateWithURL(root.appendingPathComponent("qr.png") as CFURL,"public.png" as CFString,1,nil))
    CGImageDestinationAddImage(dest,try #require(ctx.makeImage()),nil)
    try #require(CGImageDestinationFinalize(dest))
    try url.write(to:root.appendingPathComponent("url.txt"),atomically:true,encoding:.utf8)
    let command = root.appendingPathComponent("command.txt")
    while Date().timeIntervalSince(start) < 300 {
        try await Task.sleep(for:.milliseconds(35))
        guard let input = try? String(contentsOf:command,encoding:.utf8),!input.isEmpty else { continue }
        let parts = input.split(whereSeparator:\.isWhitespace).map(String.init)
        switch parts.first {
        case "undo": s.undo()
        case "review": s.shelf(.rejected); s.requestTrash()
        case "cancel": s.dismiss(); s.shelf(.all)
        case "flag","stars":
            if parts.count == 3, let i = Int(parts[1]), let asset = s.assets[safe:i] {
                s.changeMarks([asset.id]) { mark in
                    if parts[0] == "flag" {
                        mark.flag = parts[2] == "pick" ? .pick : (parts[2] == "reject" ? .reject : .neutral)
                    } else if let stars = Int(parts[2]), (0...5).contains(stars) { mark.stars = stars }
                }
            }
        case "stop": s.endSharing()
        default: Issue.record("Unknown QA command")
        }
        try FileManager.default.removeItem(at:command)
        if s.live == nil { return }
    }
    Issue.record("Browser acceptance timed out")
}
