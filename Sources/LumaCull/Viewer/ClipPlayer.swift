import SwiftUI
import AVKit

struct ClipPlayer: View {
    let asset: Asset
    @Binding var playing: Bool
    @Binding var muted: Bool
    let speed: Double
    let onEnded: () -> Void

    var body: some View {
        ClipContent(asset: asset, playing: $playing, muted: $muted, speed: speed, onEnded: onEnded)
            .id(asset.id)
    }
}

private struct ClipContent: View {
    let asset: Asset
    @Binding var playing: Bool
    @Binding var muted: Bool
    let speed: Double
    let onEnded: () -> Void

    @StateObject private var session = ClipSession()

    var body: some View {
        ZStack {
            if session.converting {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("正在生成本机临时预览…")
                    Button("取消") { session.cancelProxy() }
                }
            } else if let message = session.message {
                VStack(spacing: 12) {
                    Image(systemName: "film").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text(message).font(.headline)
                    HStack {
                        if ClipProxy.ffmpeg != nil {
                            Button("生成临时预览") { session.convert(asset.url) }
                                .help("使用本机 FFmpeg 生成 H.264 临时副本，离开这段视频后自动清理")
                        }
                        Button("默认播放器打开") { NSWorkspace.shared.open(asset.url) }
                        Button("在访达中查看") { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }
                    }
                    if ClipProxy.ffmpeg != nil {
                        Text("临时预览只在本机转码，不会修改原片。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .padding()
            } else {
                NativePlayer(player: session.player)
                if session.loading { ProgressView().controlSize(.small).allowsHitTesting(false) }
                if session.hasProxy {
                    VStack {
                        HStack {
                            Text("临时预览")
                                .font(.caption)
                                .padding(7)
                                .background(.regularMaterial, in: Capsule())
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            session.start(url: asset.url, playing: $playing, muted: $muted, speed: speed, onEnded: onEnded)
        }
        .onDisappear { session.close() }
        .onChange(of: playing) { _, value in session.setPlaying(value) }
        .onChange(of: muted) { _, value in session.player.isMuted = value }
        .onChange(of: speed) { _, value in session.setSpeed(value) }
    }
}

private struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        view.showsFrameSteppingButtons = true
        view.showsSharingServiceButton = false
        view.allowsPictureInPicturePlayback = false
        view.allowsVideoFrameAnalysis = false
        view.updatesNowPlayingInfoCenter = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

@MainActor
private final class ClipSession: ObservableObject {
    let player = AVPlayer()
    @Published var message: String?
    @Published var loading = true
    @Published var converting = false
    private var proxy: ClipProxy?
    var hasProxy: Bool { proxy != nil }
    private var preparation: Task<Void, Never>?
    private var conversion: Task<Void, Never>?
    private var playing: Binding<Bool> = .constant(false)
    private var muted: Binding<Bool> = .constant(false)
    private var speed: Float = 1
    private var onEnded: (() -> Void)?
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var ended = false

    func start(url: URL, playing: Binding<Bool>, muted: Binding<Bool>, speed: Double, onEnded: @escaping () -> Void) {
        self.playing = playing
        self.muted = muted
        self.onEnded = onEnded
        setSpeed(speed)
        load(url)
    }

    private func load(_ url: URL) {
        unload()
        loading = true
        message = nil
        ended = false
        let movie = Preview.movie(url)
        preparation = Task { [weak self] in
            do {
                let tracks = try await movie.loadTracks(withMediaType: .video)
                guard let first = tracks.first, try await first.load(.isDecodable) else {
                    if !Task.isCancelled { self?.fail() }
                    return
                }
                guard !Task.isCancelled else { return }
                self?.attach(AVPlayerItem(asset: movie))
            } catch {
                if !Task.isCancelled { self?.fail() }
            }
        }
    }

    private func attach(_ item: AVPlayerItem) {
        player.isMuted = muted.wrappedValue
        player.replaceCurrentItem(with: item)
        observations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    if item.status == .failed { self.fail() }
                    if item.status == .readyToPlay { self.loading = false }
                }
            },
            player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak item] player, _ in
                Task { @MainActor in
                    guard let self, let item, player.currentItem === item else { return }
                    let active = player.timeControlStatus != .paused
                    if active { self.ended = false }
                    if self.playing.wrappedValue != active { self.playing.wrappedValue = active }
                }
            },
            player.observe(\.isMuted, options: [.new]) { [weak self, weak item] player, _ in
                Task { @MainActor in
                    guard let self, let item, player.currentItem === item else { return }
                    if self.muted.wrappedValue != player.isMuted { self.muted.wrappedValue = player.isMuted }
                }
            }
        ]
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.ended = true
                    self.playing.wrappedValue = false
                    self.onEnded?()
                }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.fail()
                }
            }
        ]
        setPlaying(playing.wrappedValue)
    }

    func setSpeed(_ requested: Double) {
        speed = requested.isFinite ? min(8, max(0.1, Float(requested))) : 1
        player.defaultRate = speed
        if player.rate > 0 { player.rate = speed }
    }

    func setPlaying(_ value: Bool) {
        guard player.currentItem != nil else { return }
        if value {
            if ended { player.seek(to: .zero); ended = false }
            if player.rate != speed { player.playImmediately(atRate: speed) }
        } else if player.rate != 0 || player.timeControlStatus != .paused {
            player.pause()
        }
    }

    private func fail(_ error: String = "系统无法直接播放这段视频") {
        unload()
        loading = false
        message = error
        playing.wrappedValue = false
    }

    func convert(_ url: URL) {
        cancelProxy()
        converting = true
        conversion = Task { [weak self] in
            do {
                let result = try await ClipProxy.make(for: url)
                guard let self, !Task.isCancelled else { return }
                self.proxy = result
                self.converting = false
                self.playing.wrappedValue = true
                self.load(result.url)
            } catch {
                guard !Task.isCancelled else { return }
                self?.converting = false
                self?.fail(error.localizedDescription)
            }
        }
    }

    func cancelProxy() {
        conversion?.cancel()
        conversion = nil
        converting = false
    }

    private func unload() {
        preparation?.cancel()
        preparation = nil
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func close() {
        unload()
        cancelProxy()
        proxy = nil
        onEnded = nil
        playing = .constant(false)
        muted = .constant(false)
    }
}
