import AppKit
import SwiftUI

enum ReviewShortcut: Equatable {
    case mark(Flag), slideshow

    init?(key: String, modifiers: NSEvent.ModifierFlags, repeating: Bool) {
        guard !repeating, modifiers.intersection([.option, .control, .command]).isEmpty else { return nil }
        switch key.lowercased() {
        case "s" where modifiers.contains(.shift): self = .slideshow
        case "a", "p": self = .mark(.pick)
        case "s", "x": self = .mark(.reject)
        case "d", "u": self = .mark(.neutral)
        default: return nil
        }
    }
}

@main
@MainActor
final class LumaApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let delegate = LumaApplication()
    let studio = Studio.shared
    var window: NSWindow!
    var monitor: Any?

    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        menu()
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x:0,y:0,width:1440,height:880)
        let size = NSSize(width:min(1470,screen.width * 0.93),height:min(970,screen.height * 0.91))
        let window = NSWindow(contentRect:.init(origin:.zero,size:size),
                              styleMask:[.titled,.resizable,.closable,.miniaturizable,.fullSizeContentView],
                              backing:.buffered, defer:false)
        self.window = window
        window.minSize = .init(width:1030,height:655)
        window.title = "拾光 · LumaCull"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(white:0.072,alpha:1)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("LumaCull-1")
        let host = NSHostingView(rootView: RootView(s:studio).preferredColorScheme(.dark).tint(Palette.gold).environment(\.locale,Locale(identifier:"zh_CN")).ignoresSafeArea())
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self else { return event }
            return self.key(event) ? nil : event
        }
        if let index = CommandLine.arguments.firstIndex(of:"--folder"),
           let path = CommandLine.arguments[safe:index+1] {
            studio.open(URL(fileURLWithPath:path,isDirectory:true))
        }
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["LUMACULL_SNAPSHOT_DIR"] {
            runUISmoke(studio, window:window, path:path)
        }
        #endif
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { studio.busy == nil }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard studio.busy == nil else { studio.toast("请等待文件操作完成"); return .terminateCancel }
        studio.stopWork()
        studio.savePreferences()
        studio.catalog.flush()
        return .terminateNow
    }
    func application(_ application:NSApplication, open urls:[URL]) {
        guard let url = urls.first else { return }
        studio.open(url.hasDirectoryPath ? url : url.deletingLastPathComponent())
    }

    func menu() {
        let bar = NSMenu()
        func build(_ name:String) -> NSMenu {
            let item = NSMenuItem()
            bar.addItem(item)
            let submenu = NSMenu(title:name)
            item.submenu = submenu
            return submenu
        }
        let app = build("LumaCull")
        app.addItem(withTitle:"关于拾光",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(withTitle:"偏好设置…",action:#selector(settings),keyEquivalent:",").target = self
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏拾光",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出拾光",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = build("文件")
        file.addItem(withTitle:"打开文件夹…",action:#selector(open),keyEquivalent:"o").target = self
        file.addItem(withTitle:"重新扫描",action:#selector(rescan),keyEquivalent:"r").target = self
        file.addItem(withTitle:"复制已保留…",action:#selector(copyPicks),keyEquivalent:"").target = self
        file.addItem(withTitle:"复制原片…",action:#selector(export),keyEquivalent:"e").target = self
        file.addItem(withTitle:"从废纸篓恢复…",action:#selector(recovery),keyEquivalent:"").target = self
        let quick = file.addItem(withTitle:"预设导出…",action:#selector(batch),keyEquivalent:"e")
        quick.target = self
        quick.keyEquivalentModifierMask = [.command,.shift]
        let contact = file.addItem(withTitle:"导出联系表…",action:#selector(proofs),keyEquivalent:"p")
        contact.target = self
        contact.keyEquivalentModifierMask = [.command,.shift]
        let edit = build("编辑")
        for (name,action,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:name,action:Selector(action),keyEquivalent:key)
        }
        let view = build("窗口")
        view.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        view.addItem(withTitle:"关闭",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        view.addItem(withTitle:"进入全屏",action:#selector(NSWindow.toggleFullScreen(_:)),keyEquivalent:"f").keyEquivalentModifierMask = [.command,.control]
        NSApp.windowsMenu = view
        let help = build("帮助")
        help.addItem(withTitle:"键盘快捷键",action:#selector(hotkeys),keyEquivalent:"/").target = self
        NSApp.mainMenu = bar
    }
    @objc func open() { if studio.panel == nil { studio.openPanel() } }
    @objc func rescan() { if studio.panel == nil, let root = studio.root { studio.open(root,preserve:true) } }
    @objc func settings() { if studio.panel == nil { studio.show(.settings) } }
    @objc func hotkeys() { if studio.panel == nil { studio.show(.shortcuts) } }
    @objc func recovery() { if studio.panel == nil { studio.show(.recovery) } }
    @objc func proofs() { if studio.panel == nil, studio.root != nil { studio.show(.proofs) } }
    @objc func batch() { if studio.panel == nil, studio.root != nil { studio.show(.quick) } }
    @objc func copyPicks() {
        guard studio.panel == nil else { return }
        if studio.tally.picks == 0 { studio.toast("请先按 A 标记要保留的素材"); return }
        studio.show(.copyPicks)
    }
    @objc func export() { if studio.panel == nil, studio.root != nil { studio.show(.export) } }

    func key(_ event:NSEvent) -> Bool {
        let s = studio
        guard NSApp.keyWindow === window, window.attachedSheet == nil,
              s.panel == nil, !s.blocked else { return false }
        if window.firstResponder is NSTextView {
            if event.keyCode == 53 || event.keyCode == 36 { window.makeFirstResponder(nil); return true }
            return false
        }
        let mods = event.modifierFlags
        let k = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods.contains(.command) {
            switch k {
            case "c" where mods.contains(.shift): s.copyStems(s.selected)
            case "a" where !s.viewing: s.selectAll()
            case "z": s.undo(redo:mods.contains(.shift))
            case "f" where !mods.contains(.control): NotificationCenter.default.post(name:.focusSearch,object:nil)
            default:
                if event.keyCode == 51 && !event.isARepeat { s.requestTrash() }
                else { return false }
            }
            return true
        }
        if k == "?" { hotkeys(); return true }
        guard s.root != nil, !mods.contains(.control), !mods.contains(.option) else { return false }
        let extend = mods.contains(.shift) && !s.viewing
        switch event.keyCode {
        case 123,126: s.move(-1,extend:extend)
        case 124,125: s.move(1,extend:extend)
        case 48: s.switchMedia()
        case 53:
            if s.viewing { s.exitViewer() }
            else if s.selection.count > 1 { s.focus(s.current) }
            else { s.resetFilters() }
        case 36,49:
            if event.isARepeat { break }
            if !s.viewing { s.view() }
            else if event.keyCode == 49 && s.active == .video { s.playing.toggle(); s.update() }
            else { s.exitViewer() }
        case 51,117: if !event.isARepeat { s.flag(.reject) }
        case 115: s.focus(s.matches[s.active].first)
        case 119: s.focus(s.matches[s.active].last)
        default:
            if let shortcut = ReviewShortcut(key:k, modifiers:mods, repeating:event.isARepeat) {
                switch shortcut {
                case .mark(let flag): s.flag(flag)
                case .slideshow: s.toggleSlideShow()
                }
                return true
            }
            guard !event.isARepeat else { return true }
            switch k {
            case "e": s.openColor()
            case "0","1","2","3","4","5": s.stars(Int(k) ?? 0)
            case "i": s.inspector.toggle(); s.update()
            case "c": s.compare()
            case "z": if !s.viewing { s.view() }; s.zoom = s.zoom == 0 ? 1 : 0; s.update()
            case "g": s.exitViewer()
            case "f": window.toggleFullScreen(nil)
            case "m": s.muted.toggle(); s.update()
            default: return false
            }
        }
        return true
    }
}
extension Notification.Name { static let focusSearch = Notification.Name("app.LumaCull.search") }
extension Studio {
    func show(_ panel: Panel) {
        guard !blocked else { return }
        stopSlideShow()
        playing = false
        self.panel = panel
        update()
    }
    func dismiss() { panel = nil; update() }
}
