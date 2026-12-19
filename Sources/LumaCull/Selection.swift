import Foundation

enum Shelf: String, CaseIterable, Identifiable {
    case all = "全部素材", picks = "已保留", rejected = "待删除", unmarked = "未标记"
    case top = "智能精选", similar = "相似照片", portrait = "人像", landscape = "风景", person = "人物"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .picks: "flag"
        case .rejected: "trash"
        case .unmarked: "circle.dashed"
        case .top: "sparkles"
        case .similar: "square.on.square"
        case .portrait: "person.crop.rectangle"
        case .landscape: "mountain.2"
        case .person: "person.2"
        }
    }
    var smart: Bool { ![.all,.picks,.unmarked,.rejected].contains(self) }
}

enum Pane: String, CaseIterable {
    case both = "双栏", photos = "照片", videos = "视频"
}
enum Ordering: String, CaseIterable {
    case name = "文件名", time = "拍摄时间", stars = "星级", quality = "AI 评分", size = "文件大小"
}
struct Filters: Equatable {
    var shelf = Shelf.all
    var pane = Pane.both
    var search = ""
    var from: Date?
    var to: Date?
    var minStars = 0
    var ordering = Ordering.name
    var descending = false
    var limit = 30
    var uniqueScenes = true
    var person: String?
    var onlyRaw = false
    var hasDates: Bool { from != nil || to != nil }
    var narrowed: Bool { hasDates || !search.isEmpty || minStars > 0 || onlyRaw }
}

struct MatchSet {
    var photos: [Asset] = []
    var videos: [Asset] = []
    var index: [String:Int] = [:]
    var count: Int { photos.count + videos.count }
    subscript(_ kind: MediaKind) -> [Asset] { kind == .photo ? photos : videos }
    var all: [Asset] { photos + videos }
}

/// Ranking and date bounds always apply to individual shots, never physical file pairs.
struct CollectionQuery {
    var filters: Filters
    var entries: [String:Entry]
    var groups: [SimilarGroup]
    var people: [PersonCluster]

    func run(_ assets: [Asset], calendar: Calendar = .current) -> MatchSet {
        let f = filters
        let needle = f.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let lo = f.from.map { calendar.startOfDay(for: $0) }
        let hi = f.to.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
        let faceMembers = f.person.map { id in Set(people.first(where: { $0.id == id })?.members ?? []) }
        var eligible: [Asset] = []
        eligible.reserveCapacity(assets.count)
        for a in assets {
            if f.pane == .photos && a.kind == .video || f.pane == .videos && a.kind == .photo { continue }
            if f.onlyRaw && a.rawURL == nil { continue }
            if f.shelf.smart && a.kind == .video { continue }
            let e = entries[a.id] ?? Entry()
            if f.minStars > e.mark.stars { continue }
            if !needle.isEmpty && !a.files.contains(where: { $0.url.lastPathComponent.localizedCaseInsensitiveContains(needle) }) && e.info?.camera?.localizedCaseInsensitiveContains(needle) != true { continue }
            let date = e.info?.captureDate ?? a.date
            if let lo, date < lo { continue }
            if let hi, date >= hi { continue }
            switch f.shelf {
            case .all, .similar: break
            case .rejected: if e.mark.flag != .reject { continue }
            case .picks: if e.mark.flag != .pick { continue }
            case .unmarked: if e.mark.flag != .neutral { continue }
            case .portrait: if e.analysis?.portrait != true { continue }
            case .landscape: if e.analysis?.landscape != true { continue }
            case .person: if !(faceMembers?.contains(a.id) ?? false) { continue }
            case .top: if e.score < 0 || e.mark.flag == .reject { continue }
            }
            eligible.append(a)
        }
        if f.shelf == .similar {
            let dict = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0) })
            eligible = groups.flatMap { group -> [Asset] in
                let visible = group.ids.compactMap { dict[$0] }
                return visible.count > 1 ? visible : []
            }
        } else if f.shelf == .top {
            eligible.sort { (entries[$0.id]?.score ?? -1) > (entries[$1.id]?.score ?? -1) }
            if f.uniqueScenes {
                var indexes: [String:Int] = [:]
                for (i, g) in groups.enumerated() { for id in g.ids { indexes[id] = i } }
                var seen: Set<Int> = []
                eligible = eligible.filter { a in
                    guard let k = indexes[a.id] else { return true }
                    return seen.insert(k).inserted
                }
            }
            eligible = Array(eligible.prefix(max(1, f.limit)))
        } else if f.ordering == .name {
            if f.descending { eligible.reverse() }
        } else {
            eligible.sort { a, b in
                let (left, right) = f.descending ? (b,a) : (a,b)
                let l = entries[left.id], r = entries[right.id]
                switch f.ordering {
                case .stars: return (l?.mark.stars ?? 0) < (r?.mark.stars ?? 0)
                case .quality: return (l?.score ?? -1) < (r?.score ?? -1)
                case .size: return left.bytes < right.bytes
                case .time: return (l?.info?.captureDate ?? left.date) < (r?.info?.captureDate ?? right.date)
                default: return false
                }
            }
        }
        var result = MatchSet()
        result.index.reserveCapacity(eligible.count)
        for a in eligible {
            if a.kind == .photo {
                result.index[a.id] = result.photos.count
                result.photos.append(a)
            } else {
                result.index[a.id] = result.videos.count
                result.videos.append(a)
            }
        }
        return result
    }
}
