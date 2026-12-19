import SwiftUI
import UniformTypeIdentifiers

struct PresetShelf: View {
    @ObservedObject var library: PresetLibrary
    let draft:Preset?
    let apply:(Preset) -> Void
    var allowApply = true
    var saveOnOpen = false
    @Environment(\.dismiss) private var dismiss
    @ViewState private var filter = ""
    @ViewState private var input = ""
    @ViewState private var editing:Preset?
    @ViewState private var updating:UUID?
    @ViewState private var confirm:Preset?
    @ViewState private var eraseText = true
    @ViewState private var message = ""
    @ViewState private var failure = false
    @FocusState private var focused:Bool

    private var visible:[Preset] {
        library.ordered.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
    }
    private func feedback(_ value:String, error:Bool = false) { failure = error; message = value }
    private func run(_ work:() throws -> Void) {
        do { try work() }
        catch { feedback(error.localizedDescription,error:true) }
    }
    private func edit(_ p:Preset,replacing:UUID? = nil) {
        confirm = nil
        updating = replacing
        editing = p
        input = p.name
        feedback("")
        DispatchQueue.main.async { focused = true }
    }
    private func save() {
        guard var p = editing else { return }
        p.name = input
        run {
            let saved = try library.save(p,replacing:updating)
            editing = nil; filter = ""
            feedback("已保存「\(saved.name)」")
        }
    }
    private func read() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "导入拾光预设"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run {
            let list = try library.merge(PresetFile.read(url))
            filter = ""
            feedback("已添加 \(list.count) 套预设，同名项自动保留两份")
        }
    }
    private func share(_ values:[Preset]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "LumaCull-Presets.json"
        panel.prompt = "导出预设"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run {
            guard url.resolvingSymlinksInPath() != library.file.resolvingSymlinksInPath() else {
                throw PresetError("请选择预设库以外的位置")
            }
            try PresetFile(presets:values).data(hideText:eraseText).write(to:url,options:.atomic)
            feedback("已导出 \(values.count) 套预设" + (eraseText ? "，已移除自定义文字" : "，包含自定义文字"))
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:8) {
                Text(draft == nil ? "选择预设并导出" : "我的预设").font(.system(size:16,weight:.semibold))
                Text("\(library.items.count)").mono().foregroundStyle(Palette.muted)
                Spacer()
                if let draft {
                    Button { edit(draft) } label: { Label("存为新预设",systemImage:"plus") }
                        .buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base))
                    Glyph("xmark","关闭预设库") { dismiss() }
                }
            }
            if let editing {
                VStack(alignment:.leading,spacing:10) {
                    Text(updating == nil ? "给新预设取名" : "确认更新这套预设").font(.headline)
                    TextField("例如  京都街拍 · 轻胶片",text:$input).textFieldStyle(.roundedBorder)
                        .focused($focused).onSubmit { save() }
                    Text(editing.summary).font(.caption).foregroundStyle(Palette.muted)
                    HStack {
                        Toggle("置顶收藏",isOn:Binding(get:{ self.editing?.favorite ?? false },set:{ self.editing?.favorite = $0 })).toggleStyle(.checkbox)
                        Spacer()
                        Button("取消") { self.editing = nil; feedback("") }.buttonStyle(ActionStyle())
                        Button(updating == nil ? "保存" : "确认更新") { save() }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base))
                    }
                }.padding(13).onPanel(Palette.lifted)
            } else if let confirm {
                HStack {
                    Text("删除「\(confirm.name)」？").lineLimit(2)
                    Spacer()
                    Button("取消") { self.confirm = nil }.buttonStyle(ActionStyle())
                    Button("删除预设") { run {
                        try library.remove(confirm.id)
                        self.confirm = nil
                        feedback("已移除预设，原片和导出的照片均保留")
                    } }.buttonStyle(ActionStyle(fill:Palette.red,ink:Palette.base))
                }.padding(12).onPanel()
            } else {
                if library.items.count >= 5 || !filter.isEmpty {
                    TextField("搜索我的预设",text:$filter).textFieldStyle(.roundedBorder)
                }
                if library.items.isEmpty {
                    VStack(spacing:9) {
                        Image(systemName:"slider.horizontal.2.square").font(.system(size:27)).foregroundStyle(Palette.gold)
                        Text(draft == nil ? "按 E 调色，点「存为预设」保存第一套方案" : "保存滤镜、边框、文字和导出规格")
                        Text("也可以从其他设备导入拾光预设文件").font(.caption).foregroundStyle(Palette.muted)
                    }.frame(maxWidth:.infinity).padding(.vertical,22).onPanel()
                } else if visible.isEmpty {
                    Text("没有匹配的预设").foregroundStyle(Palette.muted)
                } else {
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(visible) { item in row(item) }
                        }
                    }.frame(height:min(CGFloat(visible.count)*55,220))
                }
                Rule()
                HStack {
                    Button("导入…",action:read).buttonStyle(ActionStyle(fill:Palette.lifted))
                    Button("全部导出…") { share(library.items) }.buttonStyle(ActionStyle(fill:Palette.lifted))
                        .disabled(library.items.isEmpty)
                    Spacer()
                    Toggle("分享时隐藏文字",isOn:$eraseText).toggleStyle(.checkbox).font(.caption)
                        .help("从分享的预设中移除地点、署名和题注，保留预设名称")
                }
            }
            if let warning = library.readError {
                Text(warning).foregroundStyle(Palette.red).font(.caption)
            } else if !message.isEmpty {
                Text(message).foregroundStyle(failure ? Palette.red : Palette.green).font(.caption).lineLimit(3)
            }
        }
        .onAppear { if saveOnOpen, let draft { edit(draft) } }
        .foregroundStyle(Palette.ink)
    }

    private func row(_ p:Preset) -> some View {
        HStack(spacing:4) {
            Glyph(p.favorite ? "star.fill" : "star",p.favorite ? "取消置顶" : "置顶收藏",color:p.favorite ? Palette.gold : Palette.muted) {
                run {
                    var copy = p; copy.favorite.toggle()
                    try library.save(copy,replacing:p.id)
                }
            }
            Button { apply(p) } label: {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(p.name).font(.system(size:13,weight:.medium)).lineLimit(1)
                        Text(p.summary).font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName:draft == nil ? "square.and.arrow.up" : "arrow.up.left.circle")
                        .foregroundStyle(Palette.gold)
                }.contentShape(Rectangle()).frame(height:49)
            }.buttonStyle(.plain).disabled(!allowApply).help(draft == nil ? "使用此预设批量导出" : "套用预设")
            Menu {
                if var copy = draft {
                    Button("用当前参数更新…") {
                        copy.name = p.name; copy.favorite = p.favorite
                        edit(copy,replacing:p.id)
                    }
                }
                Button("重命名…") { edit(p,replacing:p.id) }
                Button("另存为…") { var copy = p; copy.name += " 副本"; edit(copy) }
                Button("导出此预设…") { share([p]) }
                Divider()
                Button("删除…",role:.destructive) { confirm = p; feedback("") }
            } label: { Image(systemName:"ellipsis.circle").frame(width:23,height:25) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("管理「\(p.name)」")
        }.padding(.horizontal,6).onPanel(Palette.bar)
    }
}

struct QuickExport: View {
    @ObservedObject var s:Studio
    @ViewState private var picks = false
    @ViewState private var destination = Preferences.store.string(forKey:"quickDestination") ?? ""
    @ViewState private var feedback = ""
    private var selected:[Asset] { s.selected.filter { $0.kind == .photo && s.entries[$0.id]?.mark.flag != .reject } }
    private var kept:[Asset] { s.assets.filter { $0.kind == .photo && s.entries[$0.id]?.mark.flag == .pick } }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Picker("导出照片",selection:$picks) {
                    Text("当前所选  \(selected.count)").tag(false)
                    Text("全部保留  \(kept.count)").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
                Glyph("xmark","关闭") { s.dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Label(destination.isEmpty ? "每次询问保存位置" : destination,systemImage:"folder")
                    .font(.caption).lineLimit(1).truncationMode(.middle).help(destination)
                Spacer()
                Button("固定目录…") { if let url = choose() { remember(url.path) } }
                    .buttonStyle(ActionStyle(fill:Palette.lifted,height:25))
                if !destination.isEmpty {
                    Glyph("xmark.circle","取消固定目录") { remember("") }
                }
            }
            if let last = s.lastOutputs.first {
                Button("查看上批结果 · " + last.deletingLastPathComponent().lastPathComponent) {
                    NSWorkspace.shared.activateFileViewerSelecting(Array(s.lastOutputs.prefix(30)))
                }.buttonStyle(ActionStyle(ink:Palette.gold,height:22,horizontal:1))
            }
            Rule()
            PresetShelf(library:s.presets,draft:nil,apply:send,allowApply:!(picks ? kept : selected).isEmpty)
            Text(feedback.isEmpty ? "仅导出 JPEG 副本，跳过视频和待删照片。同名文件自动编号。" : feedback)
                .foregroundStyle(feedback.isEmpty ? Palette.muted : Palette.red).font(.caption)
        }.onAppear { picks = selected.isEmpty && !kept.isEmpty }
            .padding(20).frame(width:467).background(Palette.side).foregroundStyle(Palette.ink)
    }
    private func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "选择 JPEG 目录"
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func remember(_ path:String) {
        destination = path
        feedback = ""
        Preferences.store.set(path,forKey:"quickDestination")
    }
    private func send(_ p:Preset) {
        let photos = picks ? kept : selected
        guard !photos.isEmpty, !s.blocked else { return }
        guard let folder = destination.isEmpty ? choose() : URL(fileURLWithPath:destination,isDirectory:true) else { return }
        guard FileManager.default.isWritableFile(atPath:folder.path) else {
            feedback = "上次选择的目录不可用，请选择新目录"; return
        }
        s.startBatch(p,photos,folder)
    }
}

extension Studio {
    func startBatch(_ p:Preset,_ photos:[Asset],_ folder:URL) {
        guard !blocked, !photos.isEmpty else { return }
        panel = nil
        busy = FileWork(label:"导出 · " + p.name,total:photos.count)
        update()
        presetJob = Task { @MainActor in
            var failed = [String](), saved = [URL]()
            for (i,photo) in photos.enumerated() {
                if Task.isCancelled { break }
                do { saved.append(try await p.export(photo,to:folder)) }
                catch { if !Task.isCancelled { failed.append(photo.name + " · " + error.localizedDescription) } }
                busy?.done = i+1
                update()
            }
            busy = nil
            presetJob = nil
            lastOutputs = saved
            let status = (Task.isCancelled ? "已停止 · " : "") + "已导出 \(saved.count) / \(photos.count) 张"
            toast(status)
            if !failed.isEmpty { showErrors([status] + failed) }
        }
    }
}
