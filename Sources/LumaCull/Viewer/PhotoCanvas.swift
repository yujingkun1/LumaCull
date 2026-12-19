import AppKit
import SwiftUI

// Select the property wrapper on CLT hosts without the SwiftUI macro plugin.
private typealias ViewerState<Value> = SwiftUI.State<Value>

/// A single image layer is reused across changes of resolution. A result tagged with a
/// previous asset ID is never drawn under the new filename, even during rapid key repeat.
struct PhotoCanvas: View {
    let asset: Asset
    let raw: Bool
    @Binding var zoom: Double

    private struct Request: Equatable {
        let assetID: String
        let develop: Bool
        let native: Bool
        var side: Int { native ? Preview.maximumSide : 2560 }
    }

    private struct Frame {
        var request: Request
        var image: CGImage
        var nativeSize: CGSize
    }

    @ViewerState private var frame: Frame?
    @ViewerState private var loading = true
    @ViewerState private var failed: Request?

    var body: some View {
        let request = Request(assetID: asset.id, develop: raw && asset.rawURL != nil, native: zoom > 0)
        ZStack {
            if let frame, frame.request.assetID == asset.id {
                PanZoomCanvas(image: frame.image, originalSize: frame.nativeSize, zoom: $zoom)
                    .id(asset.id)
                    .accessibilityLabel(asset.name)
                    .accessibilityHint("双击切换原始尺寸，用触控板缩放或拖动查看细节")
                if failed == request || (loading && frame.request != request) {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            if failed == request {
                                Image(systemName: "exclamationmark.triangle")
                                Text(request.develop ? "无法解码 RAW，当前显示预览图" : "无法读取大图，当前显示预览图")
                            } else {
                                ProgressView().controlSize(.small)
                                Text(request.develop ? "正在解码 RAW" : "正在加载原图")
                            }
                        }
                        .font(.caption)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .allowsHitTesting(false)
                    }
                }
            } else if failed == request {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 30))
                    Text("无法预览照片").font(.headline)
                    Text("请确认文件仍在原位置，且格式受系统支持。")
                        .foregroundStyle(.secondary)
                    Button("在访达中查看") { NSWorkspace.shared.activateFileViewerSelecting([asset.url]) }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: request, priority: .userInitiated) {
            await load(request)
        }
    }

    @MainActor
    private func load(_ request: Request) async {
        failed = nil
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        let fast = Request(assetID: asset.id, develop: false, native: false)
        let hasCurrentFrame = frame?.request.assetID == asset.id

        if let full = Preview.cached(asset, side: request.side, raw: request.develop) {
            frame = makeFrame(full, request: request)
            return
        }
        // Keep the current image visible while developing a RAW or resolving a zoom.
        if !hasCurrentFrame {
            if let cached = Preview.cached(asset, side: 2560) ?? Preview.cached(asset, side: 512) {
                frame = makeFrame(cached, request: fast)
            } else if let thumbnail = await Preview.image(asset, maxPixel: 512), !Task.isCancelled {
                frame = makeFrame(thumbnail, request: fast)
            }
        }

        guard !Task.isCancelled else { return }
        let result = await Preview.image(asset, maxPixel: request.side, raw: request.develop)
        guard !Task.isCancelled else { return }
        if let result {
            frame = makeFrame(result, request: request)
        } else {
            failed = request
        }
    }

    private func makeFrame(_ image: CGImage, request: Request) -> Frame {
        Frame(request: request, image: image, nativeSize: CGSize(width: image.width, height: image.height))
    }
}

private struct PanZoomCanvas: NSViewRepresentable {
    let image: CGImage
    let originalSize: CGSize
    @Binding var zoom: Double

    func makeNSView(context: Context) -> PixelView { PixelView() }

    func updateNSView(_ view: PixelView, context: Context) {
        view.onZoom = { value in zoom = value }
        view.update(image, size: originalSize, zoom: zoom)
    }
}

/// Use display pixels for 100%, including on a Retina display. Repositioning the layer does
/// not redraw a large bitmap. Anchor and pan are normalized to survive progressive decoding.
private final class PixelView: NSView {
    private let imageLayer = CALayer()
    private var sourceSize = CGSize.zero
    private var zoom: CGFloat = 0
    private var center = CGPoint(x: 0.5, y: 0.5)
    var onZoom: ((Double) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .nearest
        layer?.addSublayer(imageLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private var pixelRatio: CGFloat { window?.backingScaleFactor ?? 2 }
    private var fit: CGFloat {
        min(bounds.width / max(1, sourceSize.width), bounds.height / max(1, sourceSize.height)) * pixelRatio
    }

    func update(_ image: CGImage, size: CGSize, zoom: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if imageLayer.contents as AnyObject? !== image { imageLayer.contents = image }
        CATransaction.commit()
        sourceSize = size
        if self.zoom != zoom, zoom == 0 { center = CGPoint(x: 0.5, y: 0.5) }
        self.zoom = zoom
        position()
    }

    override func layout() {
        super.layout()
        position()
    }

    private func position() {
        guard !bounds.isEmpty, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let scale = (zoom > 0 ? zoom : fit) / pixelRatio
        let w = sourceSize.width * scale
        let h = sourceSize.height * scale
        let x = w <= bounds.width ? (bounds.width - w) / 2 :
            min(0, max(bounds.width - w, bounds.midX - center.x * w))
        let y = h <= bounds.height ? (bounds.height - h) / 2 :
            min(0, max(bounds.height - h, bounds.midY - center.y * h))
        let origin = convertFromBacking(convertToBacking(CGPoint(x: x, y: y)).roundedToPixel)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(origin: origin, size: CGSize(width: w, height: h))
        CATransaction.commit()
    }

    private func changeZoom(_ value: CGFloat, at event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let old = imageLayer.frame
        guard !old.isEmpty, !bounds.isEmpty else { return }
        let new = value == 0 ? 0 : min(12, max(0.05, value))
        if new == 0 {
            center = CGPoint(x: 0.5, y: 0.5)
        } else {
            center.x = (point.x - old.minX) / old.width + (bounds.midX - point.x) * pixelRatio / (sourceSize.width * new)
            center.y = (point.y - old.minY) / old.height + (bounds.midY - point.y) * pixelRatio / (sourceSize.height * new)
        }
        zoom = new
        position()
        onZoom?(new)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { changeZoom(zoom > 0 ? 0 : 1, at: event) }
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification != 0 else { return }
        changeZoom((zoom > 0 ? zoom : fit) * max(0.2, 1 + event.magnification), at: event)
    }

    override func smartMagnify(with event: NSEvent) {
        changeZoom(zoom > 0 ? 0 : 1, at: event)
    }

    private func pan(x dx: CGFloat, y dy: CGFloat) {
        let old = imageLayer.frame
        guard !old.isEmpty, zoom > 0 else { return }
        center.x = (bounds.midX - old.minX - dx) / old.width
        center.y = (bounds.midY - old.minY - dy) / old.height
        position()
    }

    override func mouseDragged(with event: NSEvent) { pan(x: event.deltaX, y: -event.deltaY) }

    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.option) {
            let delta = min(2, max(-2, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.12)))
            changeZoom((zoom > 0 ? zoom : fit) * exp(delta), at: event)
        } else if zoom > 0 {
            pan(x: event.scrollingDeltaX, y: -event.scrollingDeltaY)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

private extension CGPoint {
    var roundedToPixel: CGPoint { CGPoint(x: x.rounded(), y: y.rounded()) }
}
