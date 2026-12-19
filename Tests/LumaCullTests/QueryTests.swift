import Foundation
import Testing
@testable import LumaCull

private func shot(_ id: String, _ kind: MediaKind = .photo, pair: Bool = false,
                  date: Date = .distantPast, bytes: Int64 = 10) -> Asset {
    let extensions = kind == .video ? ["MOV"] : pair ? ["JPG", "NEF"] : ["JPG"]
    let files = extensions.map { ext in
        DiskFile(url: URL(fileURLWithPath: "/synthetic/\(id).\(ext)", isDirectory: false),
                 bytes: bytes, modified: date, inode: 1, device: 1)
    }
    return Asset(id: id, kind: kind, files: files, rawURL: pair ? files.last?.url : nil, date: date)
}

private func result(_ score: Int, portrait: Bool = false, landscape: Bool = false) -> Analysis {
    Analysis(score: score, portrait: portrait, landscape: landscape, reasons: ["清晰"],
             faces: [], descriptor: Data([0x01, 0xFA]))
}

@Suite("Selection and ranking")
struct QueryTests {
    @Test("Top N uses the selected civil day, EXIF first, and the best eligible member of each scene")
    func topByDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let start = calendar.startOfDay(for: noon)
        let end = try #require(calendar.date(byAdding: .day, value: 1, to: start))
        let assets = [
            shot("A", date: noon), shot("B", pair: true, date: start), shot("C"), shot("D", date: noon),
            shot("E", date: noon), shot("F", date: noon), shot("G", date: noon), shot("H", .video, date: noon)
        ]
        let entries: [String: Entry] = [
            "A": Entry(info: MediaInfo(captureDate: start.addingTimeInterval(-1)), analysis: result(100)),
            "B": Entry(analysis: result(92)),
            "C": Entry(info: MediaInfo(captureDate: end.addingTimeInterval(-1)), analysis: result(55),
                       advice: Advice(score: 95, reason: "构图", provider: "test")),
            "D": Entry(analysis: result(82)),
            "E": Entry(info: MediaInfo(captureDate: end), analysis: result(99)),
            "F": Entry(mark: Decision(flag: .reject), analysis: result(98)),
            "G": Entry(mark: Decision(flag: .pick)),
            "H": Entry(analysis: result(100))
        ]
        var query = CollectionQuery(filters: Filters(shelf: .top, from: noon, to: noon, limit: 2),
                                    entries: entries, groups: [SimilarGroup(ids: ["A", "F", "B", "C"])], people: [])
        let best = query.run(assets, calendar: calendar)
        #expect(best.all.map(\.id) == ["C", "D"])
        #expect(best.videos.isEmpty)
        query.filters.uniqueScenes = false
        #expect(query.run(assets, calendar: calendar).all.map(\.id) == ["C", "B"])
        query.filters.limit = 99
        #expect(query.run(assets, calendar: calendar).all.map(\.id) == ["C", "B", "D"])
    }

    @Test("Reject review includes only explicit flags, keeps pairs intact, and indexes each pane separately")
    func rejected() {
        let assets = [shot("A", pair: true), shot("B"), shot("C", .video), shot("D", .video), shot("E")]
        let entries = [
            "A": Entry(mark: Decision(flag: .reject, stars: 3), info: MediaInfo(camera: "NIKON Z 8")),
            "B": Entry(mark: Decision(flag: .pick), analysis: result(1)),
            "C": Entry(mark: Decision(flag: .pick)),
            "D": Entry(mark: Decision(flag: .reject))
        ]
        var query = CollectionQuery(filters: Filters(shelf: .rejected), entries: entries,
                                    groups: [SimilarGroup(ids: ["A", "B", "E"])], people: [])
        let review = query.run(assets)
        #expect(review.count == 2)
        #expect(review[.photo].map(\.id) == ["A"])
        #expect(review[.video].map(\.id) == ["D"])
        #expect(review.photos.first?.files.count == 2)
        #expect(review.index == ["A": 0, "D": 0])
        query.filters.search = "  .nef "
        #expect(query.run(assets).all.map(\.id) == ["A"])
        query.filters = Filters(shelf: .rejected, pane: .photos, search: "nikon", minStars: 3, onlyRaw: true)
        #expect(query.run(assets).all.map(\.id) == ["A"])
        query.filters.minStars = 4
        #expect(query.run(assets).count == 0)
        query.filters = Filters(shelf: .picks)
        #expect(query.run(assets).all.map(\.id) == ["B", "C"])
        query.filters = Filters(shelf: .unmarked)
        #expect(query.run(assets).all.map(\.id) == ["E"])
    }

    @Test("Similar groups remain adjacent and hide singletons after filtering")
    func similar() {
        let assets = [shot("A"), shot("B"), shot("C"), shot("D"), shot("E"), shot("F", .video)]
        let entries = Dictionary(uniqueKeysWithValues: ["A", "B", "C", "E"].map {
            ($0, Entry(mark: Decision(stars: 4)))
        })
        let groups = [SimilarGroup(ids: ["B", "A", "C"]), SimilarGroup(ids: ["D", "E", "F", "missing"])]
        var query = CollectionQuery(filters: Filters(shelf: .similar), entries: entries, groups: groups, people: [])
        #expect(query.run(assets).all.map(\.id) == ["B", "A", "C", "D", "E"])
        query.filters.minStars = 4
        #expect(query.run(assets).all.map(\.id) == ["B", "A", "C"])
        query.filters.search = "A.JPG"
        #expect(query.run(assets).count == 0)
    }

    @Test("A group portrait can match two different people, and stale person IDs return no photos")
    func people() {
        let assets = [shot("A"), shot("B"), shot("C"), shot("D"), shot("F", .video)]
        let entries = [
            "A": Entry(analysis: result(80, portrait: true)),
            "B": Entry(analysis: result(95, portrait: true, landscape: true)),
            "C": Entry(analysis: result(85, portrait: true)),
            "D": Entry(analysis: result(70, landscape: true))
        ]
        let people = [
            PersonCluster(id: "left", members: ["A", "B", "F"], cover: "A", box: .zero),
            PersonCluster(id: "right", members: ["B", "C"], cover: "C", box: .zero)
        ]
        var query = CollectionQuery(filters: Filters(shelf: .person, person: "left"),
                                    entries: entries, groups: [], people: people)
        #expect(query.run(assets).all.map(\.id) == ["A", "B"])
        query.filters.person = "right"
        #expect(query.run(assets).all.map(\.id) == ["B", "C"])
        query.filters.person = "stale"
        #expect(query.run(assets).count == 0)
        query.filters = Filters(shelf: .portrait)
        #expect(query.run(assets).all.map(\.id) == ["A", "B", "C"])
        query.filters = Filters(shelf: .landscape)
        #expect(query.run(assets).all.map(\.id) == ["B", "D"])
    }

    @Test("Sort by total pair size, rating, quality, capture date and original filename order")
    func sortOrders() {
        let assets = [
            shot("A", pair: true, date: .distantPast, bytes: 8),
            shot("B", date: Date(timeIntervalSince1970: 1), bytes: 10),
            shot("C", date: Date(timeIntervalSince1970: 2), bytes: 14)
        ]
        let entries = [
            "A": Entry(mark: Decision(stars: 3), info: MediaInfo(captureDate: .distantFuture), analysis: result(90)),
            "B": Entry(mark: Decision(stars: 5), analysis: result(85)),
            "C": Entry(analysis: result(98))
        ]
        var query = CollectionQuery(filters: Filters(descending: true), entries: entries, groups: [], people: [])
        #expect(query.run(assets).all.map(\.id) == ["C", "B", "A"])
        query.filters.ordering = .size
        #expect(query.run(assets).all.map(\.id) == ["A", "C", "B"])
        query.filters.ordering = .stars
        #expect(query.run(assets).all.map(\.id) == ["B", "A", "C"])
        query.filters.ordering = .quality
        #expect(query.run(assets).all.map(\.id) == ["C", "A", "B"])
        query.filters.ordering = .time
        query.filters.descending = false
        #expect(query.run(assets).all.map(\.id) == ["B", "C", "A"])
    }
}

@Suite("Local catalog")
struct CatalogTests {
    @Test("Concurrent metadata, AI and mark writes survive reopening across several SQL batches")
    func persistAndClear() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ids = (0..<835).map { "shot-\($0)" }
        let marks = Dictionary(uniqueKeysWithValues: ids.enumerated().map { index, id in
            (id, Decision(flag: index.isMultiple(of: 2) ? .pick : .reject, stars: index % 6))
        })
        let onError: @Sendable (String) -> Void = { message in Issue.record("Catalog write failed: \(message)") }
        do {
            let catalog = Catalog(directory: directory)
            DispatchQueue.concurrentPerform(iterations: 4) { index in
                switch index {
                case 0:
                    catalog.write(.mark, marks, onError: onError)
                case 1:
                    let info = MediaInfo(width: 8256, height: 5504, camera: "NIKON Z 8")
                    catalog.write(.info, Dictionary(uniqueKeysWithValues: ids.map { ($0, info) }), onError: onError)
                case 2:
                    catalog.write(.vision1, [ids[0]: result(83, portrait: true)], onError: onError)
                default:
                    let advice = Advice(score: 92, reason: "构图", provider: "test")
                    catalog.write(.advice, [ids[0]: advice], onError: onError)
                }
            }
            catalog.write(.mark, [ids[0]: Decision(flag: .reject, stars: 5)], onError: onError)
            catalog.write(.value, ["history": ["first", "second"]], onError: onError)
            catalog.flush()
        }
        let reopened = Catalog(directory: directory)
        let entries = try reopened.load(ids + ["missing"])
        #expect(entries.count == ids.count)
        #expect(entries[ids[0]]?.score == 92)
        #expect(entries[ids[0]]?.analysis?.descriptor == Data([0x01, 0xFA]))
        #expect(entries[ids[0]]?.mark == Decision(flag: .reject, stars: 5))
        for id in ids.dropFirst() {
            #expect(entries[id]?.mark == marks[id])
            #expect(entries[id]?.info?.camera == "NIKON Z 8")
        }
        try reopened.clearAI()
        let cleared = try reopened.load([ids[0]])[ids[0]]
        #expect(cleared?.analysis == nil)
        #expect(cleared?.advice == nil)
        #expect(cleared?.mark == Decision(flag: .reject, stars: 5))
        #expect(cleared?.info?.width == 8256)
        let history = try reopened.state("history", as: [String].self)
        #expect(history == ["first", "second"])
    }

    @Test("An encoding failure rolls back a batch and leaves the catalog writable")
    func rollback() throws {
        struct Payload: Encodable, Sendable {
            enum Failure: Error { case intentional }
            let shouldFail: Bool
            func encode(to encoder: Encoder) throws {
                if shouldFail { throw Failure.intentional }
                try Decision(flag: .reject, stars: 1).encode(to: encoder)
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = Catalog(directory: directory)
        let initial = Decision(flag: .pick, stars: 5)
        catalog.write(.mark, ["A": initial]) { message in Issue.record("Initial write failed: \(message)") }
        let failure = DispatchSemaphore(value: 0)
        catalog.write(.mark, ["A": Payload(shouldFail: false), "B": Payload(shouldFail: true)]) { _ in
            failure.signal()
        }
        catalog.flush()
        let callback = failure.wait(timeout: .now())
        #expect(callback == .success)
        catalog.write(.mark, ["C": initial]) { message in Issue.record("Recovery write failed: \(message)") }
        let loaded = try catalog.load(["A", "B", "C"])
        #expect(loaded["A"]?.mark == initial)
        #expect(loaded["B"] == nil)
        #expect(loaded["C"]?.mark == initial)
    }
}
