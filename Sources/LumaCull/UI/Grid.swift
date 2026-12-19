import AppKit
import SwiftUI

/// A bounded contact sheet. Only the viewport and one row on either side own layers or decode tasks.
struct ContactSheet: NSViewRepresentable {
    @ObservedObject var studio: Studio
    let kind: MediaKind
    var film = false
    func makeNSView(context: Context) -> ContactScroll {
        ContactScroll(studio:studio, kind:kind, film:film)
    }
    func updateNSView(_ view: ContactScroll, context: Context) { view.reload(kind:kind) }
    static func dismantleNSView(_ view: ContactScroll, coordinator: ()) { view.clear() }
}

private final class SheetCanvas: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
final class ContactScroll: NSScrollView {
    let studio: Studio
    let film: Bool
    var kind: MediaKind
    private let canvas = SheetCanvas()
    private var cells: [Int:FrameTile] = [:]
    private var version = -1, marks = -1, serial = -1
    private var columns = 0
    private var dx: CGFloat = 0, dy: CGFloat = 0
    private var tileWidth: CGFloat = 0, tileHeight: CGFloat = 0
    private var measured: CGSize = .zero
    private var reflowing = false
    private var sizeHint = 0.0
    private var focused: Set<String> = []
    private var previous: String?
    private let pad: CGFloat = 12
    private var count: Int { studio.matches[kind].count }

    init(studio: Studio, kind: MediaKind, film: Bool) {
        self.studio = studio
        self.kind = kind
        self.film = film
        super.init(frame:.zero)
        drawsBackground = false
        borderType = .noBorder
        scrollerStyle = .overlay
        hasVerticalScroller = !film
        hasHorizontalScroller = film
        autohidesScrollers = true
        documentView = canvas
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector:#selector(scrolled), name:NSView.boundsDidChangeNotification, object:contentView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    override var acceptsFirstResponder: Bool { false }
    override func layout() {
        super.layout()
        if contentSize != measured && !reflowing { reshape(); showCurrent(); refresh(true) }
    }
    func clear() {
        for tile in cells.values { tile.stop(); tile.removeFromSuperview() }
        cells.removeAll()
    }
    func reload(kind: MediaKind) {
        let changed = self.kind != kind || version != studio.listVersion
        let sizeChanged = sizeHint != studio.targetSize
        self.kind = kind
        if changed || sizeChanged || columns == 0 {
            sizeHint = studio.targetSize
            version = studio.listVersion
            reshape()
        }
        if serial != studio.scrollSerial || sizeChanged {
            serial = studio.scrollSerial
            showCurrent()
        }
        let update = changed || sizeChanged || marks != studio.marksVersion
            || previous != studio.current?.id || focused != studio.selection
        if update {
            focused = studio.selection
            previous = studio.current?.id
            marks = studio.marksVersion
            refresh(true)
        }
    }
    private func reshape() {
        guard !reflowing, contentSize.width > 2, contentSize.height > 2 else { return }
        reflowing = true
        defer { reflowing = false }
        measured = contentSize
        if film {
            columns = max(1,count)
            tileHeight = max(30,measured.height - 8)
            tileWidth = floor(tileHeight * 1.52)
            dx = tileWidth + 5
            dy = tileHeight
            canvas.frame = CGRect(x:0,y:0,width:max(measured.width,dx * CGFloat(count) + 2*pad),height:measured.height)
        } else {
            let room = max(90, measured.width - 2 * pad)
            columns = max(1,Int((room + 9) / (CGFloat(studio.targetSize) + 9) + 0.25))
            dx = (room + 9) / CGFloat(columns)
            tileWidth = floor(dx - 9)
            tileHeight = floor(tileWidth * (kind == .video ? 0.563 : 0.6667)) + 27
            dy = tileHeight + 10
            let rows = (count + columns - 1) / columns
            canvas.frame = CGRect(x:0,y:0,width:measured.width,height:max(measured.height, CGFloat(rows)*dy+14))
        }
        let adjusted = contentView.constrainBoundsRect(contentView.bounds)
        if adjusted.origin != contentView.bounds.origin { contentView.scroll(to:adjusted.origin) }
    }
    private func tileRect(_ i:Int) -> CGRect {
        CGRect(x:floor(CGFloat(i % max(1,columns))*dx+pad),
               y:film ? 4 : floor(CGFloat(i/max(1,columns))*dy+6),width:tileWidth,height:tileHeight)
    }
    private func showCurrent() {
        guard studio.active == kind, columns > 0, count > 0, studio.position < count else { return }
        let frame = tileRect(studio.position)
        if film {
            let x = min(max(0, frame.midX - contentSize.width/2),max(0,canvas.frame.width-contentSize.width))
            contentView.scroll(to:CGPoint(x:x,y:0))
            reflectScrolledClipView(contentView)
        } else { canvas.scrollToVisible(frame.insetBy(dx:0,dy:-4)) }
    }
    @objc private func scrolled() { if !reflowing { refresh(false) } }
    private func refresh(_ force:Bool) {
        guard dx > 0, dy > 0, columns > 0, !reflowing else { return }
        let visible = contentView.bounds
        let first = film ? Int(visible.minX/dx)-3 : (Int(visible.minY/dy)-1)*columns
        let last = film ? Int(visible.maxX/dx)+4 : (Int(visible.maxY/dy)+2)*columns
        let range = max(0,min(count,first))..<max(0,min(count,last))
        for i in cells.keys where !range.contains(i) {
            let cell = cells.removeValue(forKey:i)
            cell?.stop()
            cell?.removeFromSuperview()
        }
        let list = studio.matches[kind]
        for i in range {
            let tile: FrameTile
            if let existing = cells[i] {
                if !force { continue }
                tile = existing
            } else {
                tile = FrameTile()
                tile.owner = self
                cells[i] = tile
                canvas.addSubview(tile)
            }
            tile.frame = tileRect(i)
            tile.configure(list[i],studio:studio,film:film)
        }
    }
}

@MainActor
private final class FrameTile: NSView {
    weak var owner: ContactScroll?
    private var asset: Asset?
    private var loader: Task<Void,Never>?
    private let picture = CALayer()
    private let stripe = CALayer()
    private let border = CALayer()
    private let caption = CATextLayer()
    private let label = CATextLayer()
    private let format = CATextLayer()
    private let score = CATextLayer()
    private let marker = CATextLayer()
    private let unreadable = CATextLayer()

    override init(frame: CGRect) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspect
        picture.backgroundColor = NSColor(white:0.048,alpha:1).cgColor
        for l in [picture, stripe, caption, format, label, score, marker, unreadable, border] {
            layer?.addSublayer(l)
            l.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            if let text = l as? CATextLayer {
                text.alignmentMode = .center
                text.truncationMode = .end
                text.foregroundColor = NSColor.white.cgColor
                text.fontSize = 10.5
                text.font = NSFont.systemFont(ofSize:10.5,weight:.semibold)
                text.cornerRadius = 3
            }
        }
        for badge in [label,score,marker,format] { badge.backgroundColor = NSColor(white:0.045,alpha:0.81).cgColor }
        caption.fontSize = 11.5
        caption.font = NSFont.monospacedSystemFont(ofSize:11.5, weight:.medium)
        caption.alignmentMode = .left
        caption.truncationMode = .middle
        border.cornerRadius = 7
        unreadable.foregroundColor = NSColor(white:0.65,alpha:1).cgColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    func stop() { loader?.cancel(); picture.contents = nil; asset = nil }
    func configure(_ a: Asset,studio: Studio,film: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let entry = studio.entries[a.id] ?? Entry()
        let flag = entry.mark.flag
        let active = studio.selection.contains(a.id)
        let focused = studio.current == a
        let orange = NSColor(srgbRed:0.985,green:0.716,blue:0.365,alpha:1)
        let red = NSColor(srgbRed:0.97,green:0.37,blue:0.35,alpha:1)
        let green = NSColor(srgbRed:0.51,green:0.86,blue:0.69,alpha:1)
        let w = bounds.width, h = bounds.height
        let bottom: CGFloat = film ? 0 : 26
        picture.frame = CGRect(x:0,y:bottom,width:w,height:h-bottom)
        picture.opacity = flag == .reject && studio.filters.shelf != .rejected && !focused ? 0.52 : 1
        border.frame = bounds
        stripe.frame = CGRect(x:0,y:0,width:w,height:bottom)
        stripe.backgroundColor = (active ? orange.withAlphaComponent(0.22) : NSColor(white:0.143,alpha:1)).cgColor
        border.borderWidth = focused ? 2.4 : (active ? 1.8 : 0.5)
        border.borderColor = (active ? orange : NSColor(white:1,alpha:0.08)).cgColor
        label.frame = CGRect(x:6,y:h-24,width:49,height:17)
        label.isHidden = film || a.kind != .video
        if !label.isHidden {
            let sec = Int(min(864000.0,max(0,entry.info?.duration ?? 0)))
            label.string = sec > 0 ? String(format:"▶ %d:%02d",sec/60,sec%60) : "▶"
        }
        let ext = a.url.pathExtension.uppercased()
        let badge = a.isPair ? "RAW+" : (a.rawURL != nil ? "RAW" : ext)
        format.frame = CGRect(x:w-48,y:h-24,width:41,height:17)
        format.isHidden = film
        format.string = badge
        format.foregroundColor = (a.isPair ? orange : NSColor.white.withAlphaComponent(0.88)).cgColor
        caption.isHidden = film
        let rating = entry.mark.stars
        let showScore = !film && (rating > 0 || entry.score >= 0) && w >= 120
        let scoreWidth: CGFloat = showScore ? 39 : 0
        caption.frame = CGRect(x:9,y:5,width:max(1,w-18-scoreWidth),height:16)
        caption.string = a.name
        caption.foregroundColor = (active ? orange : NSColor(white:0.81,alpha:1)).cgColor
        score.frame = CGRect(x:w-scoreWidth-6,y:4,width:scoreWidth,height:17)
        score.isHidden = !showScore
        score.string = rating > 0 ? "★ \(rating)" : "\(entry.score) 分"
        score.foregroundColor = (rating > 0 ? orange : NSColor(white:0.78,alpha:1)).cgColor
        let similar = studio.filters.shelf == .similar && !film
        marker.isHidden = flag == .neutral && !similar
        if !marker.isHidden {
            let keeper = similar && studio.isKeeper(a)
            let tint = flag == .pick ? green : (flag == .reject ? red : (keeper ? orange : NSColor(white:0.83,alpha:1)))
            marker.backgroundColor = tint.cgColor
            marker.foregroundColor = NSColor(white:0.07,alpha:1).cgColor
            let badge = flag == .pick ? "保留" : flag == .reject ? "待删" : (keeper ? "优选" : "相似")
            let group = (studio.groupIndex[a.id] ?? 0) + 1
            let text = film ? (flag == .pick ? "✓" : "×") : (similar ? "#\(group)   \(badge)" : badge)
            marker.string = text
            marker.frame = CGRect(x:6,y:bottom+6,width:film ? 18 : similar ? min(w-12,82) : 36,height:17)
        }
        unreadable.frame = CGRect(x:6,y:picture.frame.midY-9,width:w-12,height:18)
        if asset?.id != a.id {
            stop()
            asset = a
            unreadable.string = nil
            toolTip = a.files.map(\.url.lastPathComponent).joined(separator:" + ") + "  ·  " + a.url.deletingLastPathComponent().lastPathComponent
            loader = Task { [weak self] in
                let cg = await Preview.image(a,maxPixel:512)
                guard !Task.isCancelled, let self, self.asset?.id == a.id else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.picture.contents = cg
                self.unreadable.string = cg == nil ? (film ? "…" : "暂无预览") : nil
                CATransaction.commit()
            }
        }
        setAccessibilityElement(true)
        setAccessibilityLabel(a.url.lastPathComponent + (flag == .reject ? " 待删除" : flag == .pick ? " 已保留" : ""))
        setAccessibilityRole(.button)
    }
    override func mouseDown(with event: NSEvent) {
        guard let owner, let a = asset, !owner.studio.blocked else { return }
        let s = owner.studio
        window?.makeFirstResponder(nil)
        if event.clickCount >= 2 && !owner.film { s.view(a) }
        else { s.focus(a, scroll:owner.film, extend:!owner.film && event.modifierFlags.contains(.shift), toggle:!owner.film && event.modifierFlags.contains(.command)) }
    }
    override func accessibilityPerformPress() -> Bool {
        guard let a = asset else { return false }
        owner?.studio.view(a); return true
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let a = asset, let s = owner?.studio, !s.blocked else { return }
        if !s.selection.contains(a.id) { s.focus(a,scroll:false) }
        let menu = NSMenu()
        for (i,name) in ["打开预览","标为保留","标为待删除","清除标记","并排对比","在访达中显示"].enumerated() {
            let item = NSMenuItem(title:name,action:#selector(contextAction(_:)),keyEquivalent:"")
            item.tag = i; item.target = self; menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu,with:event,for:self)
    }
    @objc private func contextAction(_ item: NSMenuItem) {
        guard let s = owner?.studio, let a = asset else { return }
        switch item.tag {
        case 0: s.view(a)
        case 1: s.changeMarks(s.selection) { $0.flag = .pick }
        case 2: s.changeMarks(s.selection) { $0.flag = .reject }
        case 3: s.flag(.neutral)
        case 4: s.compare()
        default: s.reveal(a)
        }
    }
}
