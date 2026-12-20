import Foundation
import AppKit

extension Studio {
    func stopWork() {
        endSharing()
        session = UUID()
        generation = UUID()
        scanTask?.cancel()
        indexTask?.cancel()
        groupingTask?.cancel()
        visionTask?.cancel()
        remoteTask?.cancel()
        prefetchTask?.cancel()
        remoteWorking = false
        aiWorking = false
        aiPhase = nil
        indexing = false
        scanning = false
        stopSlideShow()
    }

    func open(_ folder: URL, preserve: Bool = false) {
        guard busy == nil else { return }
        exitViewer()
        stopWork()
        let token = session, deep = recursive, catalog = catalog
        let location = folder.standardizedFileURL
        scanning = true
        scanCount = 0
        update()
        scanTask = Task.detached(priority:.userInitiated) { [weak self] in
            do {
                let assets = try LibraryIO.scan(location, recursive:deep) { [weak self] count in
                    Task { @MainActor in
                        guard let self, self.session == token, self.scanning else { return }
                        self.scanCount = count
                        self.update()
                    }
                }
                try Task.checkCancellation()
                let cached = try catalog.load(assets.map(\.id))
                try Task.checkCancellation()
                await self?.install(assets, entries:cached, folder:location, preserve:preserve, token:token)
            } catch {
                await self?.scanFailed(error, token:token)
            }
        }
    }
    private func scanFailed(_ error: Error, token: UUID) {
        guard session == token else { return }
        scanning = false
        if !(error is CancellationError) { showErrors([error.localizedDescription]) }
        startIndexing()
        update()
    }
    private func install(_ list: [Asset], entries saved: [String:Entry], folder: URL, preserve: Bool, token: UUID) {
        guard session == token else { return }
        scanning = false
        root = folder
        recents.removeAll { $0 == folder.path }
        recents.insert(folder.path, at:0)
        recents = Array(recents.prefix(8))
        Preferences.store.set(recents,forKey:"recent")
        assets = list
        byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id,$0) })
        entries = saved
        undoMarks = []; redoMarks = []
        groups = []; groupIndex = [:]; people = []; detected = []
        if !preserve { filters = Filters(); current = nil; selection = [] }
        analysisAttempted = false
        aiSkipped = 0
        recount()
        applyFilters(keep:preserve)
        startIndexing()
        if autoAI && tally.photos > tally.analyzed { analyze() }
        else if tally.analyzed > 0 { cluster() }
    }
    func recount() {
        tally = Tally()
        for a in assets {
            if a.kind == .photo { tally.photos += 1 } else { tally.videos += 1 }
            if a.isPair { tally.pairs += 1 }
            if let e = entries[a.id] {
                if e.mark.flag == .reject { tally.rejected += 1 }
                if e.mark.flag == .pick { tally.picks += 1 }
                if e.info != nil { tally.info += 1 }
                if let ai = e.analysis {
                    tally.analyzed += 1
                    if ai.portrait { tally.portrait += 1 }
                    if ai.landscape { tally.landscape += 1 }
                }
            }
        }
    }

    private func startIndexing() {
        let pending = assets.filter { entries[$0.id]?.info == nil }
        guard !pending.isEmpty else { return }
        let token = session
        indexing = true
        indexTask = Task.detached(priority:.background) { [weak self] in
            await withTaskGroup(of:(String,MediaInfo).self) { jobs in
                var iterator = pending.makeIterator()
                func add(_ a: Asset) { jobs.addTask { (a.id, await Preview.info(a)) } }
                for _ in 0..<3 { if let a = iterator.next() { add(a) } }
                var batch: [String:MediaInfo] = [:]
                var last = Date()
                while let (id,info) = await jobs.next() {
                    if Task.isCancelled { jobs.cancelAll(); break }
                    batch[id] = info
                    if let a = iterator.next() { add(a) }
                    if batch.count >= 512 || Date().timeIntervalSince(last) > 0.45 {
                        await self?.saveInfo(batch, token:token, done:false)
                        batch = [:]; last = Date()
                    }
                }
                await self?.saveInfo(batch, token:token, done:true)
            }
        }
    }
    private func saveInfo(_ batch: [String: MediaInfo], token: UUID, done: Bool) {
        guard session == token else { return }
        for (id, info) in batch {
            if entries[id]?.info == nil { tally.info += 1 }
            entries[id,default:Entry()].info = info
        }
        write(.info,batch)
        indexing = !done
        marksVersion &+= 1
        if filters.hasDates || filters.ordering == .time || !filters.search.isEmpty {
            applyFilters(scroll:false)
        } else { update() }
    }

    func analyze() {
        guard !blocked, !aiWorking else { return }
        let jobs = assets.filter { $0.kind == .photo && entries[$0.id]?.analysis == nil }
        guard !jobs.isEmpty else { if tally.photos > 0 { cluster() }; return }
        analysisAttempted = true
        aiWorking = true
        aiSkipped = 0
        aiPhase = nil
        groupingTask?.cancel()
        generation = UUID()
        let token = session
        update()
        visionTask = Task.detached(priority:.utility) { [weak self] in
            await withTaskGroup(of:(String,Analysis?).self) { group in
                var queue = jobs.makeIterator()
                func add(_ a: Asset) {
                    group.addTask {
                        guard !Task.isCancelled, let cg = await Preview.image(a, maxPixel:1280),
                              !Task.isCancelled else { return (a.id,nil) }
                        return (a.id, autoreleasepool { try? LocalVision.analyze(cg) })
                    }
                }
                for _ in 0..<2 { if let a = queue.next() { add(a) } }
                var batch: [String:Analysis] = [:]
                var skipped = 0
                var last = Date()
                while let (id, result) = await group.next() {
                    if let result { batch[id] = result }
                    else if !Task.isCancelled { skipped += 1 }
                    if Task.isCancelled { group.cancelAll(); break }
                    if let a = queue.next() { add(a) }
                    if batch.count >= 64 || Date().timeIntervalSince(last) > 0.5 {
                        await self?.saveAnalysis(batch, skipped:skipped, token:token, done:false)
                        batch = [:]; last = Date()
                    }
                }
                await self?.saveAnalysis(batch, skipped:skipped, token:token, done:true)
            }
        }
    }
    private func saveAnalysis(_ batch: [String:Analysis], skipped: Int, token: UUID, done: Bool) {
        guard session == token else { return }
        for (id,ai) in batch {
            tally.analyzed += 1
            if ai.portrait { tally.portrait += 1 }
            if ai.landscape { tally.landscape += 1 }
            entries[id,default:Entry()].analysis = ai
        }
        write(.vision1,batch)
        aiSkipped = skipped
        marksVersion &+= 1
        if filters.shelf.smart || filters.ordering == .quality { applyFilters(scroll:false) }
        if done {
            aiWorking = false
            cluster()
            if skipped > 0 { toast("有 \(skipped) 张照片无法分析，可稍后重试") }
        }
        update()
    }
    func cluster() {
        groupingTask?.cancel()
        generation = UUID()
        let token = generation
        aiPhase = "正在整理场景与人物"
        let items: [(String,Analysis,Date)] = assets.compactMap { a in
            guard let e = entries[a.id], var analysis = e.analysis else { return nil }
            analysis.score = e.score
            return (a.id,analysis,e.info?.captureDate ?? a.date)
        }
        update()
        groupingTask = Task.detached(priority:.utility) { [weak self] in
            let groups = LocalVision.groups(items)
            guard !Task.isCancelled else { return }
            let persons = LocalVision.people(items)
            guard !Task.isCancelled else { return }
            await self?.applyGroups(groups, persons:persons, token:token)
        }
    }

    private func applyGroups(_ output: [SimilarGroup], persons: [PersonCluster], token: UUID) {
        guard generation == token else { return }
        aiPhase = nil
        groups = output
        groupIndex = [:]
        for (index, g) in groups.enumerated() {
            for id in g.ids { groupIndex[id] = index }
        }
        detected = persons
        refreshPeople()
    }
    func refreshPeople() {
        var result: [String:PersonCluster] = [:]
        for cluster in detected {
            var key = cluster.id
            var visited = Set<String>()
            while let next = edits.merged[key], visited.insert(key).inserted { key = next }
            let removed = edits.removed[key] ?? []
            var value = result[key] ?? PersonCluster(id:key, members:[], cover:cluster.cover, box:cluster.box)
            let present = Set(value.members)
            value.members += cluster.members.filter { !removed.contains($0) && !present.contains($0) }
            if !value.members.isEmpty { result[key] = value }
        }
        people = result.values.sorted { $0.members.count != $1.members.count ? $0.members.count > $1.members.count : $0.id < $1.id }
        if filters.shelf == .person && !people.contains(where: { $0.id == filters.person }) {
            filters.person = people.first?.id
        }
        if filters.shelf.smart { applyFilters(scroll:false) } else { update() }
    }
    func personName(_ id: String) -> String {
        if let name = edits.names[id], !name.isEmpty { return name }
        return "人物 " + String((people.firstIndex(where: { $0.id == id }) ?? 0) + 1)
    }
    func savePeople() {
        write(.value, ["people":edits])
        refreshPeople()
    }

    func isKeeper(_ a: Asset) -> Bool {
        guard let index = groupIndex[a.id] else { return false }
        let group = groups[index]
        let visible = group.ids.filter { matches.index[$0] != nil && entries[$0]?.mark.flag != .reject }
        if let picked = visible.first(where: { entries[$0]?.mark.flag == .pick }) { return a.id == picked }
        return a.id == visible.first
    }
    func markSuggestions() {
        var ids: Set<String> = []
        for group in groups {
            let available = group.ids.filter { matches.index[$0] != nil && entries[$0]?.mark.flag != .reject }
            let keeper = available.first { entries[$0]?.mark.flag == .pick } ?? available.first
            guard available.count >= 2 else { continue }
            for id in available where id != keeper && entries[id]?.mark.flag != .pick && (entries[id]?.mark.stars ?? 0) == 0 {
                ids.insert(id)
            }
        }
        changeMarks(ids) { $0.flag = .reject }
        toast(ids.isEmpty ? "没有可标记的建议项" : "已标记 \(ids.count) 项，待复核。已跳过星标和保留项。")
    }

    func requestTrash() {
        guard !blocked, tally.rejected > 0 else { return }
        guard filters.shelf == .rejected, !viewing else { shelf(.rejected); return }
        pending = matches.all.filter { entries[$0.id]?.mark.flag == .reject }
        guard !pending.isEmpty else { return }
        panel = .trash
        update()
    }
    func confirmTrash() {
        guard panel == .trash, !blocked, let root, !pending.isEmpty, filters.shelf == .rejected,
              pending.allSatisfy({ entries[$0.id]?.mark.flag == .reject && matches.index[$0.id] != nil }) else {
            panel = nil; toast("待删除列表有变动，请重新复核"); return
        }
        let items = pending
        pending = []
        performIO(label:"移入废纸篓", items:items.count, operation:.trash) { progress in
            LibraryIO.trash(items,root:root,progress:progress)
        }
    }

    func export(to url: URL) {
        guard !blocked, let root, !pending.isEmpty else { return }
        let items = pending
        pending = []
        let ratings = includeXMP ? Dictionary(uniqueKeysWithValues:items.map { ($0.id,entries[$0.id]?.mark.stars ?? 0) }) : [:]
        performIO(label:"复制原片", items:items.count, operation:.export) { progress in
            LibraryIO.export(items,root:root,to:url,ratings:ratings,progress:progress)
        }
    }
    func recover(_ i: Int) {
        guard !blocked, let batch = history[safe:i] else { return }
        performIO(label:"从废纸篓恢复",items:batch.records.count,operation:.restore(i)) { _ in
            LibraryIO.restore(batch.records)
        }
    }
    enum Operation { case trash, export, restore(Int) }
    private func performIO(label: String, items: Int, operation: Operation,
                           action: @escaping @Sendable (@escaping @Sendable (Int) -> Void) -> IOReport) {
        panel = nil
        if case .export = operation {} else { stopWork() }
        busy = FileWork(label:label,total:items)
        update()
        Task.detached(priority:.userInitiated) { [weak self] in
            let report = action { [weak self] n in
                if n == items || n % max(1,items / 80) == 0 {
                    Task { @MainActor in self?.busy?.done = n; self?.update() }
                }
            }
            await self?.finishedIO(report,operation:operation)
        }
    }
    private func finishedIO(_ report: IOReport, operation: Operation) {
        let label = busy?.label ?? ""
        busy = nil
        var refresh = true
        switch operation {
        case .trash:
            if let root, !report.records.isEmpty {
                history.insert(.init(location:root.path,records:report.records,date:Date()),at:0)
            }
        case .restore(let index):
            if report.records.isEmpty { history.remove(at:index) }
            else { history[index].records = report.records }
            do {
                let previous = try catalog.load(report.completed)
                let cleared = Dictionary(uniqueKeysWithValues:report.completed.map { ($0,Decision(flag:.neutral, stars:previous[$0]?.mark.stars ?? 0)) })
                write(.mark,cleared)
            } catch { showErrors([error.localizedDescription]) }
            filters = Filters()
        case .export: refresh = false
        }
        if refresh {
            write(.value,["history":history])
            if let root { open(root,preserve:true) }
        }
        toast("\(label) · 完成 \(report.completed.count) 项")
        if !report.failures.isEmpty { showErrors(report.failures) }
    }
}

extension Studio {
    func makeSheets(_ layout:ProofPageLayout, photos:[Asset], folder:URL) {
        guard !blocked,!photos.isEmpty else { return }
        let cells = photos.map { ProofPageLayout.Cell(asset:$0,stars:entries[$0.id]?.mark.stars ?? 0) }
        let pages = layout.count(cells.count)
        busy = FileWork(label:"导出联系表",total:pages)
        panel = nil
        update()
        presetJob = Task { @MainActor in
            var files = [URL](), failures = [String]()
            for page in 0..<pages {
                do {
                    let output = try await layout.save(cells,page:page,folder:folder)
                    files.append(output.url)
                    failures += output.missing.map { $0 + " · 无法读取预览，已留空" }
                    busy?.done = page+1
                    update()
                } catch {
                    if !Task.isCancelled { failures.append(error.localizedDescription) }
                    break
                }
            }
            busy = nil; presetJob = nil; lastOutputs = files
            let status = (Task.isCancelled ? "已停止 · " : "") + "联系表已导出 \(files.count) / \(pages) 页"
            toast(status)
            if !failures.isEmpty { showErrors([status] + failures) }
            else if let first = files.first { NSWorkspace.shared.activateFileViewerSelecting([first]) }
        }
    }
}
