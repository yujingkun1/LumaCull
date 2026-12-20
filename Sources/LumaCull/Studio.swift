import SwiftUI
import AppKit
import Combine

enum Panel: String, Identifiable {
    case shortcuts, phone, trash, export, proofs, external, settings, recovery, people, errors, color, quick
    var id: String { rawValue }
}

struct Tally {
    var photos = 0, videos = 0, pairs = 0, picks = 0, rejected = 0, analyzed = 0
    var portrait = 0, landscape = 0, info = 0
    var neutral: Int { photos + videos - picks - rejected }
}
struct FolderHistory: Codable, Sendable {
    var location: String
    var records: [TrashRecord]
    var date: Date
}
struct FileWork {
    let label: String
    let total: Int
    var done = 0
}
struct PeopleEdits: Codable, Sendable {
    var names: [String:String] = [:]
    var merged: [String:String] = [:]
    var removed: [String:Set<String>] = [:]
}
struct AlertLine: Equatable, Identifiable {
    let id = UUID()
    let text: String
}

@MainActor
final class Studio: @preconcurrency ObservableObject {
    static let shared = Studio()
    let objectWillChange = ObservableObjectPublisher()
    var root: URL?
    var live: LiveGallery?
    var includeXMP = false
    var recursive = Preferences.store.object(forKey:"recursive") as? Bool ?? true
    var autoAdvance = Preferences.store.object(forKey:"advance") as? Bool ?? true
    var autoplay = Preferences.store.object(forKey:"play") as? Bool ?? true
    var autoAI = Preferences.store.bool(forKey:"autoAI")
    var continuous = Preferences.store.bool(forKey:"continuous")
    var targetSize = max(144, Preferences.store.object(forKey:"tileSize") as? Double ?? 195)
    var recents = Preferences.store.stringArray(forKey: "recent") ?? []
    var showSidebar = true
    var inspector = false
    var busy: FileWork?
    var scanning = false
    var scanCount = 0
    var aiWorking = false
    var aiSkipped = 0
    var aiPhase: String?
    var remoteWorking = false
    var indexing = false
    var analysisAttempted = false
    var session = UUID()
    var generation = UUID()
    var marksVersion = 0
    var listVersion = 0
    var scrollSerial = 0
    var scanTask: Task<Void, Never>?
    var indexTask: Task<Void, Never>?
    var visionTask: Task<Void, Never>?
    var groupingTask: Task<Void, Never>?
    var remoteTask: Task<Void, Never>?
    var prefetchTask: Task<Void, Never>?
    var assets: [Asset] = []
    var byID: [String:Asset] = [:]
    var entries: [String:Entry] = [:]
    var tally = Tally()
    var groups: [SimilarGroup] = []
    var groupIndex: [String:Int] = [:]
    var detected: [PersonCluster] = []
    var people: [PersonCluster] = []
    var edits = PeopleEdits()
    var filters = Filters()
    var matches = MatchSet()
    var selection: Set<String> = []
    var anchor: String?
    var current: Asset?
    var active: MediaKind { current?.kind ?? .photo }
    var viewing = false
    var reference: Asset?
    var zoom = 0.0
    var useRaw = false
    var playing = false
    var muted = true
    var speed = 1.0
    var slideShow = false
    var slideTask: Task<Void,Never>?
    let presets = PresetLibrary()
    var presetJob: Task<Void,Never>?
    var lastOutputs: [URL] = []
    var colorSelection: [Asset] = []
    var panel: Panel?
    var notice: AlertLine?
    var errors: [String] = []
    var pending: [Asset] = []
    var history: [FolderHistory] = []
    var undoMarks: [[String:Decision]] = []
    var redoMarks: [[String:Decision]] = []
    var remoteEndpoint = Preferences.store.string(forKey:"endpoint") ?? ""
    var remoteModel = Preferences.store.string(forKey:"model") ?? ""
    var remoteKey = ""
    let catalog: Catalog
    var blocked: Bool { busy != nil || scanning }
    var selected: [Asset] {
        if let current, selection.count == 1, selection.contains(current.id) { return [current] }
        return matches.all.filter { selection.contains($0.id) }
    }
    var position: Int { current.flatMap { matches.index[$0.id] } ?? 0 }
    var currentEntry: Entry { current.flatMap { entries[$0.id] } ?? Entry() }
    var memberAssets: [Asset] {
        guard let id = current?.id, let i = groupIndex[id] else { return [] }
        return groups[i].ids.compactMap { matches.index[$0] == nil ? nil : byID[$0] }
    }

    init(catalog: Catalog = .shared) {
        self.catalog = catalog
        do {
            history = try catalog.state("history", as: [FolderHistory].self) ?? []
            edits = try catalog.state("people", as: PeopleEdits.self) ?? PeopleEdits()
        } catch { errors = [error.localizedDescription]; panel = .errors }
    }

    func update() { objectWillChange.send() }
    func binding<T>(_ key: ReferenceWritableKeyPath<Studio,T>) -> Binding<T> {
        Binding(get: { self[keyPath:key] }, set: { self[keyPath:key] = $0; self.update() })
    }
    func filterBinding<T>(_ key: WritableKeyPath<Filters,T>) -> Binding<T> {
        Binding(get: { self.filters[keyPath:key] }, set: { self.filters[keyPath:key] = $0; self.applyFilters() })
    }
    func savePreferences() {
        let d = Preferences.store
        d.set(recursive, forKey:"recursive")
        d.set(autoAdvance, forKey:"advance")
        d.set(autoplay, forKey:"play")
        d.set(autoAI, forKey:"autoAI")
        d.set(continuous, forKey:"continuous")
        d.set(targetSize, forKey:"tileSize")
        d.set(remoteEndpoint, forKey:"endpoint")
        d.set(remoteModel, forKey:"model")
    }

    func toast(_ message: String) {
        let line = AlertLine(text:message)
        notice = line
        update()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.notice == line { self?.notice = nil; self?.update() }
        }
    }
    func showErrors(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        errors = lines
        panel = .errors
        update()
    }
    func write<T: Encodable & Sendable>(_ field: Catalog.Field, _ values: [String:T]) {
        catalog.write(field, values) { [weak self] message in
            Task { @MainActor [weak self] in self?.showErrors([message]) }
        }
    }
    func copyStems(_ list: [Asset]) {
        let names = list.map(\.name)
        guard !names.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(names.joined(separator:", "),forType:.string)
        toast("已复制 \(names.count) 个文件名，可粘贴到 Lightroom 文本筛选")
    }
    func reveal(_ asset: Asset) {
        NSWorkspace.shared.activateFileViewerSelecting(asset.files.map(\.url))
    }
    func openPanel(destination: Bool = false) {
        guard !blocked else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.canCreateDirectories = destination
        p.prompt = destination ? "复制到这里" : "打开文件夹"
        p.message = destination ? "保留原始文件名和子目录，不覆盖已有文件。" : "直接浏览本地素材，原片保留在当前目录。"
        guard p.runModal() == .OK, let url = p.url else { return }
        if destination { export(to:url) } else { open(url) }
    }

    func rebuild() {
        matches = CollectionQuery(filters: filters, entries: entries, groups: groups, people: people).run(assets)
        listVersion &+= 1
    }

    func applyFilters(keep: Bool = true, scroll: Bool = true) {
        let oldPosition = position
        let oldKind = active
        rebuild()
        if keep, let current, matches.index[current.id] != nil {
            if selection.count > 1 { selection = selection.filter { matches.index[$0] != nil } }
            if selection.isEmpty { selection = [current.id] }
        } else {
            let list = matches[oldKind]
            let next = keep && !list.isEmpty ? list[min(oldPosition,list.count - 1)] : (matches.photos.first ?? matches.videos.first)
            focus(next, scroll:false)
        }
        if let ref = reference, matches.index[ref.id] == nil || ref == current { reference = nil }
        if current == nil { exitViewer() }
        if scroll { scrollSerial &+= 1 }
        update()
    }
    func shelf(_ shelf: Shelf, person: String? = nil) {
        exitViewer()
        if shelf == .rejected {
            filters = Filters()
        } else if !shelf.smart && filters.shelf.smart {
            filters.pane = .both
        }
        filters.shelf = shelf
        filters.person = person
        if shelf.smart { filters.pane = .photos }
        if shelf == .person, person == nil { filters.person = people.first?.id }
        applyFilters(keep:false)
        if shelf.smart && tally.analyzed < tally.photos && !aiWorking && !analysisAttempted { analyze() }
    }

    func resetFilters() {
        let old = filters
        filters = Filters()
        filters.shelf = old.shelf
        filters.person = old.person
        if old.shelf.smart { filters.pane = .photos }
        applyFilters()
    }

    func openColor() {
        let items = selected.filter { $0.kind == .photo }
        guard let first = items.first else { toast("请先选择照片"); return }
        let hero = active == .photo ? current ?? first : first
        colorSelection = [hero] + items.filter { $0 != hero }
        show(.color)
    }

    func focus(_ a: Asset?, scroll: Bool = true, extend: Bool = false, toggle: Bool = false) {
        if let a, let anchor, extend, let start = matches.index[anchor],
           let end = matches.index[a.id], byID[anchor]?.kind == a.kind {
            selection = Set(matches[a.kind][min(start,end)...max(start,end)].map(\.id))
        } else if let a, toggle {
            if selection.remove(a.id) == nil { selection.insert(a.id) }
            if selection.isEmpty { selection = [a.id] }
            self.anchor = a.id
        } else {
            selection = a.map { [$0.id] } ?? []
            anchor = a?.id
        }
        let chosen = a.flatMap { selection.contains($0.id) ? $0 : selection.first.flatMap { byID[$0] } }
        if current?.id != chosen?.id {
            current = chosen
            useRaw = false
            playing = viewing && autoplay && active == .video
            if chosen?.kind != .photo || reference == chosen { reference = nil }
            if active == .video { stopSlideShow() }
            if viewing { prefetch() }
        }
        if scroll { scrollSerial &+= 1 }
        update()
    }
    func selectAll() {
        selection = Set(matches.all.map(\.id))
        update()
    }
    func move(_ delta: Int, extend: Bool = false, wrap: Bool = false) {
        let items = matches[active]
        guard !items.isEmpty else { return }
        var i = position + delta
        if wrap { i = (i + items.count) % items.count }
        guard items.indices.contains(i) else { if slideShow { stopSlideShow() }; return }
        focus(items[i],extend:extend)
    }
    func switchMedia() {
        if let item = (active == .photo ? matches.videos : matches.photos).first { focus(item) }
    }
    func view(_ item: Asset? = nil) {
        guard let a = item ?? current else { return }
        viewing = true
        zoom = 0
        focus(a)
        playing = a.kind == .video && autoplay
        prefetch()
        update()
    }
    func exitViewer() {
        stopSlideShow()
        viewing = false
        reference = nil
        useRaw = false
        playing = false
        zoom = 0
        prefetchTask?.cancel()
        scrollSerial &+= 1
        update()
    }
    func compare() {
        if reference != nil { reference = nil; update(); return }
        guard active == .photo, let a = current else { return }
        let pair = selected.filter { $0.kind == .photo }
        let other = pair.first { $0 != a } ?? memberAssets.first { $0 != a } ??
            matches.photos[safe: position+1] ?? matches.photos[safe: position-1]
        guard let other else { toast("至少需要两张照片"); return }
        view(other)
        reference = a
        update()
    }

    func prefetch() {
        prefetchTask?.cancel()
        guard viewing, active == .photo else { return }
        let neighbors = [position + 1, position - 1].compactMap { matches.photos[safe:$0] }
        prefetchTask = Task.detached(priority:.utility) {
            try? await Task.sleep(for:.milliseconds(95))
            for a in neighbors {
                if Task.isCancelled { break }
                _ = await Preview.image(a, maxPixel:2560)
            }
        }
    }
    func toggleSlideShow() {
        if slideShow { stopSlideShow(); return }
        guard !matches.photos.isEmpty else { return }
        if !viewing || active == .video { view(active == .photo ? current : matches.photos.first) }
        slideShow = true
        update()
        slideTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled, self.slideShow, self.active == .photo else { break }
                if self.panel == nil { self.move(1) }
            }
        }
    }
    func stopSlideShow() {
        slideTask?.cancel()
        slideShow = false
        update()
    }

    func flag(_ value: Flag) {
        let state: Flag = selection.count == 1 && currentEntry.mark.flag == value ? .neutral : value
        changeMarks(selection, advance: state != .neutral) { $0.flag = state }
    }
    func stars(_ value: Int) { changeMarks(selection) { $0.stars = min(5,max(0,value)) } }
    func changeMarks(_ ids: Set<String>, advance: Bool = false, _ edit: (inout Decision) -> Void) {
        guard !blocked && !ids.isEmpty else { return }
        var changes: [String:Decision] = [:]
        for id in ids {
            let mark = entries[id]?.mark ?? Decision()
            var edited = mark
            edit(&edited)
            if mark != edited { changes[id] = edited }
        }
        guard !changes.isEmpty else { return }
        let old = current
        let undo = setMarks(changes)
        undoMarks.append(undo)
        if undoMarks.count > 150 { undoMarks.removeFirst() }
        redoMarks.removeAll()
        if advance && autoAdvance && ids.count == 1 && current == old { move(1) }
    }
    func setMarks(_ changes: [String:Decision]) -> [String:Decision] {
        var old: [String:Decision] = [:]
        for (id, value) in changes where byID[id] != nil {
            let previous = entries[id]?.mark ?? Decision()
            old[id] = previous
            tally.rejected += (value.flag == .reject ? 1:0) - (previous.flag == .reject ? 1:0)
            tally.picks += (value.flag == .pick ? 1:0) - (previous.flag == .pick ? 1:0)
            entries[id, default:Entry()].mark = value
        }
        live?.record(changes)
        write(.mark, changes)
        marksVersion &+= 1
        if [.rejected,.picks,.unmarked,.top].contains(filters.shelf) || filters.minStars > 0 || filters.ordering == .stars {
            applyFilters()
        } else { update() }
        return old
    }
    func undo(redo: Bool = false) {
        guard !blocked else { return }
        if redo, let state = redoMarks.popLast() { undoMarks.append(setMarks(state)) }
        else if !redo, let state = undoMarks.popLast() {
            redoMarks.append(setMarks(state))
            if state.count == 1, let id = state.keys.first, matches.index[id] != nil { focus(byID[id]) }
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
