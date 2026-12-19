// Invoked by qa/cross_platform.py on macOS with the production Swift sources.
import Foundation

@main struct PresetAudit {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        let cases = root.appendingPathComponent("cases")
        let input = root.appendingPathComponent("input")
        let output = root.appendingPathComponent("mac")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        for url in try fm.contentsOfDirectory(at: cases, includingPropertiesForKeys: nil) {
            do {
                _ = try PresetFile.parse(PresetFile.read(url))
                precondition(url.lastPathComponent.hasPrefix("valid-"), "Accepted \(url.lastPathComponent)")
            } catch {
                precondition(url.lastPathComponent.hasPrefix("invalid-"), "Rejected \(url.lastPathComponent)")
            }
        }

        let libraryURL = root.appendingPathComponent("library.json")
        let library = PresetLibrary(file: libraryURL)
        let payload = try PresetFile.read(root.appendingPathComponent("windows.json"))
        let first = try library.merge(payload)
        let second = try library.merge(payload)
        precondition(first.count == second.count && !first.isEmpty)
        for (one, copy) in zip(first, second) {
            precondition(one.id != copy.id && copy.name == one.name + " (2)")
        }
        let reopened = PresetLibrary(file: libraryURL)
        precondition(reopened.items == library.items)
        let partial = try PresetFile.read(cases.appendingPathComponent("invalid-partial.json"))
        do {
            try library.merge(partial)
            preconditionFailure("Invalid import succeeded")
        } catch {
            precondition(PresetLibrary(file: libraryURL).items == reopened.items)
        }
        let data = try PresetFile(presets: first).data()
        try data.write(to: root.appendingPathComponent("mac.json"))
        let redacted = try PresetFile(presets: first).data(hideText: true)
        try redacted.write(to: root.appendingPathComponent("redacted.json"))

        let photos = try LibraryIO.scan(input, recursive: false, progress: { _ in })
        precondition(photos.count == 3 && photos.filter(\.isPair).count == 1)
        var published: [String: String] = [:]
        for photo in photos {
            let url = try await first[0].export(photo, to: output)
            let original = try Data(contentsOf: url)
            let duplicate = try await first[0].export(photo, to: output)
            let after = try Data(contentsOf: url)
            precondition(duplicate != url && original == after)
            published[photo.name] = url.lastPathComponent
        }
        for preset in first {
            let file = try await preset.export(photos[0], to: output)
            published[preset.frame] = file.lastPathComponent
        }
        try JSONEncoder().encode(published).write(to: root.appendingPathComponent("mac-files.json"))
    }
}
