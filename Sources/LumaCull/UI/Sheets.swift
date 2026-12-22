import SwiftUI
import AppKit

struct Sheets: View {
    @ObservedObject var s: Studio
    let which: Panel
    @ViewState private var exportMode = 0
    @ViewState private var proofPreview = false
    @ViewState private var sheetMode = false
    @ViewState private var layout = ProofPageLayout()
    @ViewState private var clearConfirm = false
    @ViewState private var originalRecursive = false
    private var title: String {
        switch which {
        case .color: "调色与边框"
        case .quick: "预设导出"
        case .shortcuts: "快捷键"
        case .settings: "偏好设置"
        case .phone: "手机选片"
        case .export, .proofs: "导出"
        case .trash: "确认移入废纸篓"
        case .copyPicks: "复制已保留"
        case .external: "外部模型评分"
        case .recovery: "恢复记录"
        case .people: "人物管理"
        case .errors: "操作提示"
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Text(title).font(.system(size:19,weight:.semibold))
                Spacer()
                Glyph("xmark","关闭") { s.dismiss() }.keyboardShortcut(.cancelAction)
            }
            Rule()
            switch which {
            case .color, .quick: EmptyView()
            case .shortcuts: shortcuts
            case .trash: trash
            case .copyPicks: PickCopySheet(s:s)
            case .export, .proofs: export
            case .settings: settings
            case .phone: PhoneSheet(s:s)
            case .people: people
            case .external: external
            case .recovery: recovery
            case .errors:
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:9) {
                        ForEach(s.errors.indices,id:\.self) { i in
                            Text(s.errors[i]).font(.body).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:280)
            }
        }.padding(24).frame(width:which == .shortcuts ? 610 : 530).background(Palette.side)
            .onAppear { originalRecursive = s.recursive; sheetMode = which == .proofs }
            .onDisappear {
                s.savePreferences()
                if which == .settings, let root = s.root, originalRecursive != s.recursive, !s.blocked { s.open(root,preserve:true) }
            }
    }
    private var shortcuts: some View {
        let keys = [
            ("⌘ O","打开文件夹"),("⌘ R","重新扫描"),
            ("←   →","上一张 / 下一张"),("Tab","在照片与视频间切换"),
            ("空格","预览 / 视频播放暂停"),("Esc","退出预览 / 清空筛选"),
            ("A","保留或取消保留"),("S   /   ⌫","标记或取消待删"),
            ("D","清除所选标记"),("⌘ ⌫","复核待删 / 打开确认框"),
            ("1 – 5","设置星级"),("0","清除星级"),
            ("⌘ Z","撤销标记"),("⇧ ⌘ Z","重做标记"),
            ("C","并排比较两张照片"),("Z","适应窗口 / 100%"),
            ("⇧ S","开始或暂停幻灯播放"),("M","视频静音开关"),
            ("I","显示素材信息"),("F","全屏切换"),
            ("E","调色、参数与边框"),("⇧ ⌘ C","复制素材名到 Lightroom"),
            ("⌘ F","查找文件或相机"),("⌘ E","复制原片"),
            ("⇧ ⌘ E","预设导出"),("⌘ S","在调色面板存为新预设"),
            ("⇧ ⌘ P","预览与导出联系表")
        ]
        return VStack(alignment:.leading,spacing:14) {
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                ForEach(keys.indices,id:\.self) { index in
                    HStack {
                        Shortcut(keys[index].0).frame(width:72,alignment:.leading)
                        Text(keys[index].1).font(.system(size:12.5))
                        Spacer()
                    }
                }
            }
            Rule()
            Text("按住 ⌘ 点选多张，按住 Shift 连选一段。并排比较时左边固定，右边可用方向键切换。")
                .foregroundStyle(Palette.muted).lineSpacing(4)
        }
    }
    private var trash: some View {
        let files = s.pending.flatMap(\.files)
        let pairs = s.pending.filter(\.isPair).count
        return VStack(alignment:.leading,spacing:14) {
            Text("\(s.pending.count) 项素材   ·   \(files.count) 个文件   ·   \(bytes(files.reduce(0) { $0 + $1.bytes }))")
                .font(.system(size:15,weight:.semibold)).foregroundStyle(Palette.red)
            Text("仅处理复核页中符合筛选条件的待删素材。\(pairs) 组双格式会一起移入系统废纸篓。文件若已在外部改动，将跳过该项。")
                .lineSpacing(4)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:9) {
                    ForEach(s.pending) { a in
                        HStack {
                            Thumb(asset:a).frame(width:51,height:38).clipShape(RoundedRectangle(cornerRadius:4))
                            VStack(alignment:.leading,spacing:3) {
                                Text(a.files.map(\.url.lastPathComponent).joined(separator:"  +  ")).font(.system(size:12,weight:.medium)).lineLimit(2)
                                Text(a.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.head)
                            }
                            Spacer()
                            Text(bytes(a.bytes)).mono()
                        }
                    }
                }.padding(10)
            }.frame(height:min(247,CGFloat(s.pending.count)*49+24)).onPanel(Palette.base)
            HStack {
                Spacer()
                Button("返回复核") { s.dismiss() }.buttonStyle(ActionStyle(fill:Palette.lifted))
                Button("确认移入废纸篓") { s.confirmTrash() }.buttonStyle(ActionStyle(fill:Palette.red,ink:Palette.base))
            }
        }
    }
    private var export: some View {
        let selected = s.selected
        let picked = s.assets.filter { s.entries[$0.id]?.mark.flag == .pick }
        let filtered = s.matches.all.filter { s.entries[$0.id]?.mark.flag != .reject }
        let lists = [selected,picked,filtered].map { list in
            sheetMode ? list.filter { $0.kind == .photo && s.entries[$0.id]?.mark.flag != .reject } : list
        }
        let chosen = lists[exportMode]
        return VStack(alignment:.leading,spacing:17) {
            Picker("导出类型",selection:$sheetMode) {
                Text("复制原片").tag(false)
                Text("联系表 · A4").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Picker("导出范围",selection:$exportMode) {
                Text("当前选中   ·   \(lists[0].count) 项").tag(0)
                Text("整个目录已保留   ·   \(lists[1].count) 项").tag(1)
                Text("当前筛选结果，排除待删   ·   \(lists[2].count) 项").tag(2)
            }.pickerStyle(.radioGroup)
            if sheetMode {
                TextField("联系表标题，留空时使用「选片联系表」",text:$layout.heading).textFieldStyle(.roundedBorder)
                HStack {
                    Picker("每页",selection:$layout.columns) {
                        Text("4 × 5  紧凑").tag(4)
                        Text("3 × 4  大图").tag(3)
                    }.frame(maxWidth:222)
                    Spacer()
                    Toggle("显示星级",isOn:$layout.showStars).toggleStyle(.checkbox)
                }
                Text("保留照片比例，附文件名与编号。只使用照片，跳过待删项。")
                    .font(.caption).foregroundStyle(Palette.muted)
                HStack {
                    Text("A4   ·   300 dpi   ·   JPEG   ·   \(layout.count(chosen.count)) 页").mono()
                    Spacer()
                    Button("预览") { proofPreview = true }
                        .buttonStyle(ActionStyle(fill:Palette.lifted)).disabled(chosen.isEmpty)
                        .sheet(isPresented:$proofPreview) {
                            ProofPreview(layout:layout,photos:chosen.map {
                                ProofPageLayout.Cell(asset:$0,stars:s.entries[$0.id]?.mark.stars ?? 0)
                            })
                        }
                    Button("导出联系表…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false; panel.canChooseDirectories = true
                        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
                        panel.prompt = "保存联系表"
                        if panel.runModal() == .OK, let folder = panel.url {
                            s.makeSheets(layout,photos:chosen,folder:folder)
                        }
                    }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base)).disabled(chosen.isEmpty)
                }
            } else {
            Toggle("为有星级的 RAW 副本生成 XMP 评分文件",isOn:s.binding(\.includeXMP))
                .help("方便 Lightroom Classic 读取星级。仅输出到目标文件夹。")
            Text("双格式原片会一起复制，保留子目录结构，遇到同名文件会跳过。")
                .foregroundStyle(Palette.muted).lineSpacing(4)
            Button("复制这组文件名，粘贴到 Lightroom") { s.copyStems(chosen); s.dismiss() }
                .buttonStyle(ActionStyle(fill:Palette.lifted)).disabled(chosen.isEmpty)
            HStack {
                Text("\(chosen.reduce(0) { $0 + $1.files.count }) 个文件   ·   \(bytes(chosen.reduce(0) { $0 + $1.bytes }))").mono()
                Spacer()
                Button("选择目标文件夹…") {
                    let originalSession = s.session
                    let picks = exportMode == 1 ? s.pickCopyPlan(filtered:false) : nil
                    guard let folder = CopyFolder.choose(prompt:"复制到这里"), s.panel == which, originalSession == s.session else { return }
                    if let picks {
                        if let error = s.confirmPickCopy(picks,to:folder) { s.showErrors([error]) }
                    } else {
                        s.copyOriginals(chosen,to:folder)
                    }
                }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base)).disabled(chosen.isEmpty)
            }
            }
        }
    }

    private var settings: some View {
        VStack(alignment:.leading,spacing:14) {
            Toggle("打开文件夹时包含子文件夹",isOn:s.binding(\.recursive))
            Toggle("单张保留或标记待删后，自动浏览下一张",isOn:s.binding(\.autoAdvance))
            Toggle("进入视频预览时自动播放",isOn:s.binding(\.autoplay))
            Toggle("当前视频结束后播放下一条",isOn:s.binding(\.continuous))
            Rule()
            Toggle("打开文件夹后自动在本机分析照片与人物",isOn:s.binding(\.autoAI))
            Text("分析数据、人物特征和打分保存在这台 Mac 上。AI 建议只辅助挑选，删除始终需要你确认。可在素材信息中单独启用外部评分。").font(.system(size:12)).foregroundStyle(Palette.muted).lineSpacing(4)
            HStack {
                Button("清空缩略图") { Preview.clearCache(); s.dismiss(); s.toast("已清理缩略图缓存") }
                    .buttonStyle(ActionStyle(fill:Palette.lifted))
                Button(clearConfirm ? "再次点击清除全部分析与人物" : "清除全部 AI 数据…") {
                    if clearConfirm { s.clearIntelligence() } else { clearConfirm = true }
                }.buttonStyle(ActionStyle(ink:Palette.red))
                Spacer()
            }
            Rule()
            HStack {
                Text("拾光  LumaCull    \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版")").foregroundStyle(Palette.muted).font(.caption)
                Spacer()
                Button("完成") { s.dismiss() }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base)).keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder private var people: some View {
        Text("本机按脸部分组，可能出现误分。可在人物页移除选错的照片，不影响原片。").foregroundStyle(Palette.muted).lineSpacing(3)
        ScrollView {
            LazyVStack(spacing:10) {
                ForEach(s.people,id:\.id) { p in
                    HStack(spacing:12) {
                        if let cover = s.byID[p.cover] { Thumb(asset:cover,face:p.box).frame(width:40,height:40).clipShape(Circle()) }
                        TextField(s.personName(p.id),text:Binding(get:{ s.edits.names[p.id] ?? "" },set:{ s.edits.names[p.id] = $0; s.savePeople() })).textFieldStyle(.roundedBorder)
                        Text("\(p.members.count) 张").font(.caption)
                        Menu("合并到") {
                            ForEach(s.people.filter { $0.id != p.id },id:\.id) { other in
                                Button(s.personName(other.id)) {
                                    s.edits.merged[p.id] = other.id
                                    s.savePeople()
                                }
                            }
                        }.fixedSize().disabled(s.people.count < 2)
                        Button("查看") { s.dismiss(); s.shelf(.person,person:p.id) }.buttonStyle(ActionStyle(ink:Palette.gold))
                    }
                }
            }
        }.frame(height:min(CGFloat(s.people.count)*52,342))
        Button("还原自动分组与移除记录") { s.edits.merged = [:]; s.edits.removed = [:]; s.savePeople() }
            .buttonStyle(ActionStyle(fill:Palette.lifted))
    }
    @ViewBuilder private var external: some View {
        let count = s.selected.filter { $0.kind == .photo }.count
        Text("仅在点击发送后，将选中的 \(count) 张照片以最长边 768 像素的 JPEG 发给指定服务。去除原文件信息。评分会用于智能精选，服务商可能计费。")
            .foregroundStyle(Palette.muted).lineSpacing(4)
        VStack(alignment:.leading,spacing:9) {
            Text("兼容 Chat Completions 的完整接口地址").font(.caption)
            TextField("https://…/v1/chat/completions",text:s.binding(\.remoteEndpoint))
            TextField("视觉模型名称",text:s.binding(\.remoteModel))
            SecureField("API Key，仅保留在本次运行内",text:s.binding(\.remoteKey))
        }.textFieldStyle(.roundedBorder)
        HStack {
            Button("清空密钥") { s.remoteKey = ""; s.update() }.buttonStyle(ActionStyle(ink:Palette.muted))
            Spacer()
            Button("发送 \(count) 张预览并评分") { s.rescore() }
                .buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base)).disabled(count == 0 || s.remoteWorking || s.remoteEndpoint.isEmpty || s.remoteModel.isEmpty)
        }
    }
    @ViewBuilder private var recovery: some View {
        if s.history.isEmpty { Text("暂无可恢复的记录。").foregroundStyle(Palette.muted) }
        else {
            Text("按批次恢复到原位置，已有同名文件时跳过。清空系统废纸篓后无法通过这里恢复。").foregroundStyle(Palette.muted).lineSpacing(4)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:13) {
                    ForEach(s.history.indices,id:\.self) { i in
                        let batch = s.history[i]
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                Text("\(batch.date.formatted())  ·  \(batch.records.count) 项")
                                Text(batch.location).font(.caption).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button("恢复") { s.recover(i) }.buttonStyle(ActionStyle(fill:Palette.lifted,ink:Palette.gold))
                        }
                    }
                }
            }.frame(height:min(300,CGFloat(s.history.count)*56))
        }
    }
}

extension Studio {
    func clearIntelligence() {
        dismiss()
        stopWork()
        autoAI = false
        savePreferences()
        do {
            try catalog.clearAI()
            edits = PeopleEdits()
            write(.value,["people":edits])
            groups = []; groupIndex = [:]; detected = []; people = []
            for id in entries.keys { entries[id]?.analysis = nil; entries[id]?.advice = nil }
            recount()
            shelf(.all)
            toast("已清除全部分析结果，保留标记和星级")
        } catch { showErrors([error.localizedDescription]) }
    }
}

private struct ProofPreview:View {
    let layout:ProofPageLayout
    let photos:[ProofPageLayout.Cell]
    @Environment(\.dismiss) private var dismiss
    @ViewState private var page = 0
    @ViewState private var image:NSImage?
    @ViewState private var error = ""
    private var count:Int { layout.count(photos.count) }
    var body:some View {
        VStack(spacing:12) {
            HStack {
                Text("预览联系表").font(.headline)
                Spacer()
                Glyph("chevron.left","上一页") { page -= 1 }.disabled(page == 0)
                Text("\(page+1) / \(count)").mono()
                Glyph("chevron.right","下一页") { page += 1 }.disabled(page+1 >= count)
                Spacer()
                Glyph("xmark","关闭预览") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ZStack {
                Palette.base
                if let image {
                    Image(nsImage:image).resizable().scaledToFit()
                } else if error.isEmpty { ProgressView().controlSize(.small) }
            }
            if !error.isEmpty { Text(error).foregroundStyle(Palette.red).font(.caption) }
        }.padding(14).frame(width:510,height:min(760,(NSScreen.main?.visibleFrame.height ?? 890)-125))
            .foregroundStyle(Palette.ink).background(Palette.side).task(id:page) {
                image = nil; error = ""
                do {
                    let result = try await layout.raster(photos,page:page)
                    try Task.checkCancellation()
                    image = NSImage(data:result.jpeg)
                    if !result.missing.isEmpty { error = "有 \(result.missing.count) 张照片无法预览，导出时将保留空位。" }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
}
