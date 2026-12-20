import Foundation

/// The public ID is an index into an immutable snapshot. No client-provided URL is
/// ever resolved against the disk. The same numeric ID in a new session is unrelated.
@MainActor
final class LiveGallery {
    nonisolated let assets: [Asset]
    nonisolated let title: String
    nonisolated let deadline: Date
    private weak var studio: Studio?
    private let session: UUID
    private let positions: [String:Int]
    private nonisolated let pages = CatalogPages()
    private var revision = 0
    private var lastChanged: [Int:Int] = [:]
    private var server: PhoneHost?
    private var expiry: Task<Void,Never>?
    private(set) var url = ""

    init(_ s: Studio, lifetime: TimeInterval = 1800) {
        studio = s
        session = s.session
        title = s.root?.lastPathComponent ?? ""
        assets = s.assets
        deadline = Date().addingTimeInterval(lifetime)
        positions = Dictionary(uniqueKeysWithValues:s.assets.enumerated().map { ($1.id,$0) })
    }

    private var current: Studio? {
        guard let studio, studio.live === self, studio.session == session,
              Date() < deadline else { return nil }
        return studio
    }

    func start(ip:String, port:UInt16) throws {
        let host = try PhoneHost(ip:ip,port:port,gallery:self)
        server = host
        host.start { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, let s = current else { return }
                switch result {
                case .success(let url): self.url = url; s.update()
                case .failure(let error):
                    s.endSharing()
                    s.showErrors(["共享已停止，请检查局域网权限和本机地址。\(error.localizedDescription)"])
                }
            }
        }
        expiry = Task { @MainActor [weak self, deadline] in
            try? await Task.sleep(for:.seconds(max(0,deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, let s = studio, s.live === self else { return }
            s.endSharing()
            s.toast("手机共享已到期，标记已保留")
        }
    }

    func stop() {
        expiry?.cancel()
        server?.stop()
        server = nil
    }

    // One stamp per changed row, independent of session duration or number of clients.
    func record(_ changes:[String:Decision]) {
        guard !changes.isEmpty else { return }
        revision += 1
        for key in changes.keys {
            if let id = positions[key] { lastChanged[id] = revision }
        }
    }

    struct Row: Encodable, Sendable {
        let id: Int
        let flag: String
        let stars: Int
        let name: String?
        let kind: String?
        let paired: Bool?
        init(_ id:Int, _ mark:Decision, _ asset:Asset? = nil) {
            self.id = id
            flag = mark.flag.phoneValue
            stars = mark.stars
            name = asset?.url.lastPathComponent
            kind = asset?.kind.rawValue
            paired = asset?.isPair
        }
    }
    struct Page: Encodable, Sendable {
        let title: String?
        let rev: Int
        let items: [Row]
    }

    // Only take a consistent snapshot on the UI actor. Filename conversion and
    // JSON encoding for a whole card run off the UI actor.
    private func snapshot() -> (Int,[String:Entry])? {
        guard let s = current else { return nil }
        return (revision,s.entries)
    }
    nonisolated func catalog() async -> LiveReply {
        guard let (rev,entries) = await snapshot() else { return .gone }
        return await pages.encode(rev:rev,assets:assets,title:title,entries:entries)
    }
    // Serialize full-catalog builds. Concurrent phones reuse the same immutable
    // JSON bytes. Polls normally only need changes(since:).
    private actor CatalogPages {
        private var last:(Int,LiveReply)?
        func encode(rev:Int,assets:[Asset],title:String,entries:[String:Entry]) -> LiveReply {
            if let last, last.0 == rev { return last.1 }
            guard !Task.isCancelled else { return .gone }
            let rows = assets.enumerated().map { i, asset in
                Row(i,entries[asset.id]?.mark ?? Decision(),asset)
            }
            let response = LiveReply.json(Page(title:title,rev:rev,items:rows))
            if rev > (last?.0 ?? -1) { last = (rev,response) }
            return response
        }
    }
    func changes(since:Int) -> Page? {
        guard let s = current, since >= 0, since <= revision else { return nil }
        var items = [Row]()
        if since != revision {
            for (id,stamp) in lastChanged where stamp > since {
                items.append(Row(id,s.entries[assets[id].id]?.mark ?? Decision()))
            }
        }
        return Page(title:nil,rev:revision,items:items)
    }

    func edit(_ id:Int, field:String, expected:String, value:String) -> LiveReply {
        guard let s = current, let asset = assets[safe:id], s.byID[asset.id] != nil,
              !Task.isCancelled else { return .gone }
        guard !s.blocked, s.panel != .trash, s.panel != .recovery else { return .init("423 Locked") }
        var mark = s.entries[asset.id]?.mark ?? Decision()
        switch field {
        case "flag":
            guard let next = Flag(phone:value), Flag(phone:expected) != nil else { return .missing }
            guard expected == mark.flag.phoneValue || mark.flag == next else { return .conflict }
            mark.flag = next
        case "stars":
            guard let next = Int(value), (0...5).contains(next), value.count == 1,
                  let old = Int(expected), (0...5).contains(old), expected.count == 1 else { return .missing }
            guard old == mark.stars || mark.stars == next else { return .conflict }
            mark.stars = next
        default: return .missing
        }
        s.changeMarks([asset.id]) { $0 = mark }
        return .json(Row(id,mark))
    }
}

private extension Flag {
    var phoneValue:String {
        switch self {
        case .neutral: "none"
        case .pick: "pick"
        case .reject: "reject"
        }
    }
    init?(phone:String) {
        switch phone {
        case "none": self = .neutral
        case "pick": self = .pick
        case "reject": self = .reject
        default: return nil
        }
    }
}

extension Studio {
    func beginSharing(ip:String, port:UInt16 = 49383, lifetime:TimeInterval = 1800) throws {
        guard root != nil, !assets.isEmpty, !blocked, live == nil else {
            throw PresetError("请先打开要共享的素材文件夹")
        }
        let gallery = LiveGallery(self,lifetime:lifetime)
        try gallery.start(ip:ip,port:port)
        live = gallery
        update()
    }

    func endSharing() {
        guard let gallery = live else { return }
        live = nil
        gallery.stop()
        update()
    }
}
