#if DEBUG
import SwiftUI
import AppKit

/// Optional, local UI regression run. Only renders the explicitly passed test directory.
/// No file operation is confirmed here. This code is excluded from production builds.
@MainActor
func runUISmoke(_ s: Studio, window: NSWindow, path: String) {
    guard ProcessInfo.processInfo.environment["LUMACULL_TEST_HOME"] != nil else { return }
    let url = URL(fileURLWithPath:path,isDirectory:true)
    Task { @MainActor in
        try? FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        @MainActor func snap(_ key:String) async {
            try? await Task.sleep(for:.milliseconds(650))
            guard let view = (window.attachedSheet ?? window).contentView else { return }
            view.layoutSubtreeIfNeeded()
            let r = view.bounds
            guard let rep = view.bitmapImageRepForCachingDisplay(in:r) else { return }
            view.cacheDisplay(in:r,to:rep)
            try? rep.representation(using:.png,properties:[:])?.write(to:url.appendingPathComponent(key+".png"))
        }
        @MainActor func press(_ key:String,_ code:UInt16=0) {
            if let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code) {
                _ = LumaApplication.delegate.key(event)
            }
        }
        window.setContentSize(.init(width:1290,height:790))
        while s.scanning { try? await Task.sleep(for:.milliseconds(80)) }
        guard !s.assets.isEmpty else { await snap("welcome"); NSApp.terminate(nil); return }
        if ProcessInfo.processInfo.environment["LUMACULL_PICKS_SNAPSHOT"] != nil {
            window.setContentSize(.init(width:1030,height:655))
            s.changeMarks(Set(s.assets.map(\.id))) { $0.flag = .pick; $0.stars = 4 }
            s.shelf(.picks)
            await snap("picks")
            s.show(.copyPicks)
            await snap("copy-picks")
            s.dismiss()
            try? await Task.sleep(for:.milliseconds(400))
            precondition(!s.blocked && s.panel == nil)
            NSApp.terminate(nil)
            return
        }
        if ProcessInfo.processInfo.environment["LUMACULL_LIVE_SNAPSHOT"] != nil {
            window.setContentSize(.init(width:1030,height:655))
            s.show(.phone)
            await snap("live-entry")
            do {
                try s.beginSharing(ip:"127.0.0.1",port:0)
                await snap("live-code")
                s.dismiss()
                await snap("live-status")
                precondition(s.live?.url.isEmpty == false)
                s.endSharing()
            } catch { preconditionFailure(error.localizedDescription) }
            NSApp.terminate(nil)
            return
        }
        await snap("import")
        s.analyze()
        while s.aiWorking || s.aiPhase != nil || s.indexing { try? await Task.sleep(for:.milliseconds(120)) }
        await snap("grid")
        if let a = s.matches.photos.first(where: { $0.isPair }) {
            s.focus(a); press("x")
            precondition(s.entries[a.id]?.mark.flag == .reject)
            s.shelf(.rejected); await snap("review")
            s.requestTrash(); await snap("trash")
            s.dismiss(); try? await Task.sleep(for:.milliseconds(420))
            s.flag(.neutral); s.shelf(.all)
            s.focus(a); press(" ",49); await snap("viewer")
            press("",124); precondition(s.current != a)
            s.exitViewer()
        }
        s.shelf(.similar); await snap("similar")
        s.shelf(.person); s.inspector = true; s.update(); await snap("person")
        s.shelf(.top); await snap("top")
        s.inspector = false; s.shelf(.all)
        if let a = s.matches.videos.first {
            s.view(a); await snap("video"); s.exitViewer()
        }
        if let hero = s.matches.photos.first(where:{ $0.name == "Z8" }) ?? s.matches.photos.first {
            s.focus(hero); s.openColor()
            try? await Task.sleep(for:.seconds(1.4))
            await snap("color"); s.dismiss()
            try? await Task.sleep(for:.milliseconds(450))
        }
        s.show(.quick)
        await snap("quick")
        s.dismiss()
        try? await Task.sleep(for:.milliseconds(450))
        window.setContentSize(.init(width:1030,height:655))
        s.inspector = true; s.update(); await snap("narrow")
        print("UI smoke: \(s.assets.count) assets, \(s.tally.pairs) pairs, \(s.tally.analyzed) AI, \(s.groups.count) similar, \(s.people.count) people")
        NSApp.terminate(nil)
    }
}
#endif
