import AppKit
import Testing
@testable import LumaCull

@Suite("Review shortcuts")
struct ShortcutTests {
    @Test("A, S and D match the legacy flags, including with Caps Lock")
    func marks() {
        for (key, legacy, flag) in [("a", "p", Flag.pick), ("s", "x", .reject), ("d", "u", .neutral)] {
            #expect(ReviewShortcut(key:key, modifiers:[], repeating:false) == .mark(flag))
            #expect(ReviewShortcut(key:key.uppercased(), modifiers:.capsLock, repeating:false) == .mark(flag))
            #expect(ReviewShortcut(key:legacy, modifiers:[], repeating:false) == .mark(flag))
        }
    }

    @Test("Shift-S controls slides and holding a key or using a command cannot mark the next item")
    func safeguards() {
        #expect(ReviewShortcut(key:"S", modifiers:.shift, repeating:false) == .slideshow)
        #expect(ReviewShortcut(key:"s", modifiers:.shift, repeating:true) == nil)
        for key in ["a", "s", "d", "p", "x", "u"] {
            #expect(ReviewShortcut(key:key, modifiers:[], repeating:true) == nil)
            for mods: NSEvent.ModifierFlags in [.command, .control, .option, [.command, .shift]] {
                #expect(ReviewShortcut(key:key, modifiers:mods, repeating:false) == nil)
            }
        }
    }
}
