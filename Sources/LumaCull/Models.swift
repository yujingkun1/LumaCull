import Foundation
import CoreGraphics

enum MediaKind: String, Codable, Sendable { case photo, video }

struct DiskFile: Codable, Sendable, Hashable {
    let url: URL
    let bytes: Int64
    let modified: Date
    let inode: UInt64
    let device: UInt64
}

struct Asset: Identifiable, Sendable, Hashable {
    let id: String
    let kind: MediaKind
    let files: [DiskFile] // First file is the preferred preview
    let rawURL: URL?
    let date: Date // fallback until EXIF loads
    var url: URL { files[0].url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var isPair: Bool { files.count > 1 }
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    static func ==(lhs: Asset, rhs: Asset) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct MediaInfo: Codable, Sendable {
    var captureDate: Date?
    var width: Int = 0
    var height: Int = 0
    var make: String?
    var camera: String?
    var lens: String?
    var exposure: String?
    var duration: Double?
}

struct FaceVector: Codable, Sendable {
    let box: CGRect // Normalized, origin top left
    let vector: [Float]
}

struct Analysis: Codable, Sendable {
    var score: Int // 0 ... 100
    var portrait: Bool
    var landscape: Bool
    var reasons: [String]
    var faces: [FaceVector]
    var descriptor: Data // similarity data
}
struct SimilarGroup: Sendable {
    var ids: [String] // Recommended keeper first
}
struct PersonCluster: Sendable {
    var id: String
    var members: [String] // unique asset ids
    var cover: String // asset id
    var box: CGRect
}
