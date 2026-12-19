import Foundation

/// Created only by an explicit user action for codecs unavailable to AVKit. No bundled
/// downloader or shell commands. The temporary proxy is discarded when its owner goes away.
final class ClipProxy: Sendable {
    static let ffmpeg: URL? = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        .first(where: FileManager.default.isExecutableFile(atPath:))
        .map { URL(fileURLWithPath: $0) }

    enum Failure: LocalizedError {
        case unavailable, space, failed, tooLarge

        var errorDescription: String? {
            switch self {
            case .unavailable: return "未找到可用的本机 FFmpeg"
            case .space: return "本机可用空间不足，请用默认播放器打开"
            case .failed: return "无法生成临时预览，请用默认播放器打开"
            case .tooLarge: return "预览超过临时空间上限，请用默认播放器打开"
            }
        }
    }

    private let folder: URL
    let url: URL

    private init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumaCull-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        url = folder.appendingPathComponent("preview.mp4")
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    static func make(for input: URL) async throws -> ClipProxy {
        guard let ffmpeg, input.isFileURL else { throw Failure.unavailable }
        let proxy = try ClipProxy()
        let available = try proxy.folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        // Leave 1 GiB free, cap individual proxies at 2 GiB and reject truncated encodes.
        let limit = min(2 << 30, available - (1 << 30))
        guard limit > 8 << 20 else { throw Failure.space }
        let format = "scale=w='min(1920,iw)':h='min(1920,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
        let common = [
            "-nostdin", "-nostats", "-loglevel", "error",
            "-protocol_whitelist", "file",
            "-format_whitelist", "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,asf,mpeg,mpegts,flv,mxf,dv,rm,h264,hevc",
            "-i", input.path, "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "-1",
            "-map_chapters", "-1", "-vf", format, "-pix_fmt", "yuv420p", "-sn", "-dn"
        ]
        for encoder in [
            ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-b:v", "6M"],
            ["-c:v", "libx264", "-preset", "veryfast", "-crf", "21"]
        ] {
            try Task.checkCancellation()
            let args = common + encoder + ["-c:a", "aac", "-b:a", "160k", "-fs", String(limit), "-y", proxy.url.path]
            let code = try await TranscodeProcess().run(ffmpeg, arguments: args)
            try Task.checkCancellation()
            let size = (try? proxy.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size < limit else { throw Failure.tooLarge }
            if code == 0, size > 0 { return proxy }
        }
        throw Failure.failed
    }
}

private final class TranscodeProcess: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    func run(_ executable: URL, arguments: [String]) async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    guard !cancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    process.executableURL = executable
                    process.arguments = arguments
                    process.standardInput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    process.standardOutput = FileHandle.nullDevice
                    process.terminationHandler = { finished in continuation.resume(returning: finished.terminationStatus) }
                    do { try process.run() }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: {
            self.lock.withLock {
                self.cancelled = true
                if self.process.isRunning { self.process.terminate() }
            }
        }
    }
}
