import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Bounded ImageIO work off both the main thread and Swift's cooperative executor.
/// An in-flight codec call can't be interrupted. Queued jobs are skipped on cancellation.
final class DecodeLane: @unchecked Sendable {
    private let queue = OperationQueue()

    init(_ name: String, width: Int, qos: QualityOfService) {
        queue.name = "LumaCull.decode." + name
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = qos
    }

    private final class Token: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var cancelled: Bool { lock.withLock { stopped } }
        func cancel() { lock.withLock { stopped = true } }
    }

    func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let token = Token()
        let priority = Task.currentPriority
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let operation = BlockOperation {
                    if token.cancelled {
                        continuation.resume(returning: nil)
                    } else {
                        let value = autoreleasepool(invoking: work)
                        continuation.resume(returning: token.cancelled ? nil : value)
                    }
                }
                operation.queuePriority = priority >= .userInitiated ? .veryHigh :
                    (priority <= .utility ? .low : .normal)
                queue.addOperation(operation)
            }
        } onCancel: {
            token.cancel()
        }
    }
}

/// Limit concurrent AVFoundation decoders without blocking a thread while awaiting an asset.
actor MovieSlots {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ count: Int) { available = count }

    func perform<T: Sendable>(_ work: @Sendable () async -> T?) async -> T? {
        guard !Task.isCancelled else { return nil }
        if available == 0 {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            available -= 1
        }
        defer {
            if waiters.isEmpty { available += 1 }
            else { waiters.removeFirst().resume() }
        }
        guard !Task.isCancelled else { return nil }
        return await work()
    }
}

/// Only small, upright JPEG previews are persisted. Names do not disclose source paths.
/// Disk writes are best effort. Back-pressure drops writes instead of retaining a folder
/// of decoded images in the queue during fast scrolling.
final class PreviewCache: @unchecked Sendable {
    private let images = NSCache<NSString, CGImage>()
    private final class Entry: NSObject {
        let info: MediaInfo
        init(_ info: MediaInfo) { self.info = info }
    }
    private let metadata = NSCache<NSString, Entry>()
    private let disk: URL
    private let writer = DispatchQueue(label: "LumaCull.thumbnails", qos: .utility)
    private let writeLimit = DispatchSemaphore(value: 8)
    private let lock = NSLock()
    private var version = 0
    private var clearing = false
    var generation: Int { lock.withLock { version } }

    // Touched only on the serial writer. Index is populated once, then maintained incrementally.
    private var sizes: [String: Int] = [:]
    private var orderedNames: [String] = []
    private var cursor = 0
    private var bytes = 0
    private let byteLimit: Int
    private let countLimit: Int
    private var indexed = false

    init(directory: URL = URL.cachesDirectory.appending(path: "LumaCull/thumbnails-v1"),
         byteLimit: Int = 640 * 1024 * 1024, countLimit: Int = 16_000) {
        disk = directory
        self.byteLimit = byteLimit
        self.countLimit = countLimit
        let ram = Int(ProcessInfo.processInfo.physicalMemory / 40)
        images.totalCostLimit = min(448 << 20, max(128 << 20, ram))
        images.countLimit = 1024
        metadata.countLimit = 24_000
    }

    func image(_ key: String) -> CGImage? { images.object(forKey: key as NSString) }
    func info(_ key: String) -> MediaInfo? { metadata.object(forKey: key as NSString)?.info }

    func remember(_ info: MediaInfo, id: String, generation: Int) {
        lock.withLock {
            if version == generation { metadata.setObject(Entry(info), forKey: id as NSString) }
        }
    }

    func remember(_ image: CGImage, key: String, persist: Bool, generation: Int) {
        let accepted = lock.withLock {
            guard generation == version else { return false }
            let cost = image.bytesPerRow * image.height
            if cost < images.totalCostLimit {
                images.setObject(image, forKey: key as NSString, cost: cost)
            }
            return persist
        }
        guard accepted, writeLimit.wait(timeout: .now()) == .success else { return }
        writer.async { [self] in
            defer { writeLimit.signal() }
            guard self.generation == generation else { return }
            autoreleasepool { save(image, key: key) }
        }
    }

    func diskImage(_ key: String, maxPixel: Int, generation: Int) -> CGImage? {
        guard lock.withLock({ version == generation && !clearing }) else { return nil }
        let url = disk.appendingPathComponent(fileName(key))
        // Use downsampling here too, so a damaged cache file cannot trigger an unbounded decode.
        guard FileManager.default.fileExists(atPath: url.path),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ] as CFDictionary)
    }

    func clear() {
        let newVersion = lock.withLock {
            version += 1
            clearing = true
            images.removeAllObjects()
            metadata.removeAllObjects()
            return version
        }
        writer.async { [self] in
            try? FileManager.default.removeItem(at: disk)
            sizes.removeAll()
            orderedNames.removeAll()
            bytes = 0
            cursor = 0
            indexed = false
            lock.withLock { if version == newVersion { clearing = false } }
        }
    }

    private func fileName(_ key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return Data(digest).base64EncodedString().replacingOccurrences(of: "/", with: "_") + ".jpg"
    }

    private func index() {
        let fm = FileManager.default
        try? fm.createDirectory(at: disk, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let existing = (try? fm.contentsOfDirectory(at: disk, includingPropertiesForKeys: Array(keys))) ?? []
        var dates: [(String, Date)] = []
        for file in existing where file.pathExtension == "jpg" {
            guard let values = try? file.resourceValues(forKeys: keys), let n = values.fileSize else { continue }
            let name = file.lastPathComponent
            sizes[name] = n
            bytes += n
            dates.append((name, values.contentModificationDate ?? .distantPast))
        }
        orderedNames = dates.sorted { $0.1 < $1.1 }.map(\.0)
        indexed = true
        trim()
    }

    private func save(_ image: CGImage, key: String) {
        if !indexed { index() }
        let name = fileName(key)
        let url = disk.appendingPathComponent(name)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.write(to: url, atomically: true) else { return }
        if let old = sizes[name] { bytes -= old } else { orderedNames.append(name) }
        sizes[name] = data.length
        bytes += data.length
        trim()
    }

    private func trim() {
        while (bytes > byteLimit || sizes.count > countLimit), cursor < orderedNames.count {
            let name = orderedNames[cursor]
            cursor += 1
            try? FileManager.default.removeItem(at: disk.appendingPathComponent(name))
            bytes -= sizes.removeValue(forKey: name) ?? 0
        }
        if cursor > 1024 {
            orderedNames.removeFirst(cursor)
            cursor = 0
        }
    }
}
