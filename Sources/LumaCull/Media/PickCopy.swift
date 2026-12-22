import Foundation

/// A reviewable snapshot. A count alone cannot detect two phones swapping picks.
struct PickCopyPlan {
    let session:UUID
    let filtered:Bool
    let items:[Asset]
    let ratings:[String:Int]
    let photos:Int
    let pairs:Int
    let size:Int64
    let visible:Int
    let total:Int
    var videos:Int { items.count - photos }
    var files:Int { items.count + pairs }
}

extension Studio {
    func pickCopyPlan(filtered:Bool) -> PickCopyPlan {
        var items = [Asset](), ratings = [String:Int]()
        var photos = 0, pairs = 0, visible = 0, total = 0
        var size:Int64 = 0
        for asset in assets {
            guard let mark = entries[asset.id]?.mark, mark.flag == .pick else { continue }
            total += 1
            if matches.index[asset.id] != nil { visible += 1 }
            else if filtered { continue }
            items.append(asset)
            if asset.kind == .photo { photos += 1 }
            if asset.isPair { pairs += 1 }
            if asset.rawURL != nil, mark.stars > 0 { ratings[asset.id] = mark.stars }
            size += asset.bytes
        }
        return PickCopyPlan(session:session,filtered:filtered,items:items,ratings:ratings,
                            photos:photos,pairs:pairs,size:size,visible:visible,total:total)
    }

    /// Keep confirmation and dispatch on the main actor so a live edit can't change
    /// the batch between revalidation and acquiring the normal file-operation lock.
    func confirmPickCopy(_ plan:PickCopyPlan,to folder:URL) -> String? {
        guard !blocked, panel == .copyPicks || panel == .export || panel == .proofs, session == plan.session, let root else {
            return "素材目录已变化，请重新打开复制窗口。"
        }
        guard !plan.items.isEmpty else { return "没有可复制的已保留素材。" }
        guard folder.isFileURL,
              root.standardizedFileURL.resolvingSymlinksInPath().path != folder.standardizedFileURL.resolvingSymlinksInPath().path
        else { return "请选择与素材来源不同的文件夹。" }
        let current = pickCopyPlan(filtered:plan.filtered)
        guard current.items == plan.items, !includeXMP || current.ratings == plan.ratings else {
            return "保留名单或星级有变动，已刷新。请核对后再次确认。"
        }
        copyOriginals(plan.items,to:folder,label:"复制已保留")
        return nil
    }
}
