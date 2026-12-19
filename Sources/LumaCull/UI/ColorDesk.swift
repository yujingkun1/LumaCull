import SwiftUI
import AppKit

struct ColorDesk: View {
    @ObservedObject var s: Studio
    let asset: Asset
    let selection: [Asset]
    @ViewState private var source: CGImage?
    @ViewState private var output: CGImage?
    @ViewState private var variants: [String:CGImage] = [:]
    @ViewState private var info = MediaInfo()
    @ViewState private var guide: Guide?
    @ViewState private var looks: [Look] = []
    @ViewState private var activeID = "neutral"
    @ViewState private var category = "全部"
    @ViewState private var grade = Grade()
    @ViewState private var strength = 1.0
    @ViewState private var mode = 0
    @ViewState private var frame = FrameDesign.none
    @ViewState private var fields = FrameFields()
    @ViewState private var fieldPopover = false
    @ViewState private var longEdge = 0
    @ViewState private var jpegLevel = 94
    @ViewState private var shelf = false
    @ViewState private var naming = false
    @ViewState private var named:Preset?
    @ViewState private var message = ""
    @ViewState private var saving = false
    @ViewState private var saveTask: Task<Void,Never>?
    @ViewState private var previewTask: Task<Void,Never>?
    @ViewState private var outputs: [URL] = []
    @ViewState private var failures: [String] = []
    private var chosen: Look? { looks.first { $0.id == activeID } }
    private var name: String {
        if let p = named, p.grade == grade, p.strength == strength, p.design == frame, p.fields == fields { return p.name }
        if activeID == "auto" { return "智能校正" }
        if activeID == "custom" || activeID == "neutral" && grade != Grade() { return "自定调色" }
        return chosen?.name ?? "自然原色"
    }
    private var suggestions: [Look] {
        (guide?.ids ?? []).compactMap { id in looks.first(where:{ $0.id == id }) }
    }
    private var list: [Look] {
        if category == "推荐" { return suggestions }
        if category == "全部" { return looks }
        return looks.filter { $0.category == category }
    }
    private var windowSize: CGSize {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width:1320,height:850)
        return .init(width:min(1250,max(910,screen.width-130)),height:min(850,max(580,screen.height-124)))
    }
    var body: some View {
        VStack(spacing:0) {
            top
            Rule()
            HStack(spacing:0) {
                VStack(spacing:0) {
                    ZStack {
                        Palette.shadow
                        if let source {
                            if mode == 2 {
                                HStack(spacing:1) {
                                    photo(source,"原图")
                                    photo(output ?? source,"调整后")
                                }
                            } else { photo(mode == 1 ? source : output ?? source,mode == 1 ? "原图" : "") }
                        } else if message.isEmpty { ProgressView().controlSize(.small) }
                        else { EmptyMessage(icon:"photo",title:"无法读取这张照片") }
                    }
                    Rule()
                    styles
                }
                Rule(vertical:true)
                adjustments.frame(width:322)
            }
            Rule()
            bottom
        }
        .frame(width:windowSize.width,height:windowSize.height)
        .foregroundStyle(Palette.ink).background(Palette.side)
        .task { await load() }
        .onChange(of:grade) { _,_ in render() }
        .onChange(of:strength) { _,_ in render() }
        .onChange(of:frame) { _,_ in render() }
        .onChange(of:fields) { _,_ in render() }
        .onDisappear { previewTask?.cancel() }
        .interactiveDismissDisabled(saving)
    }
    private func photo(_ image:CGImage,_ caption:String) -> some View {
        Image(decorative:image,scale:1).resizable().scaledToFit()
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay(alignment:.topLeading) {
                if !caption.isEmpty {
                    Text(caption).font(.caption).padding(6).onPanel(Color.black.opacity(0.63),radius:5).padding(10)
                }
            }.padding(10)
    }
    private var snapshot:Preset {
        Preset(name:String(name.prefix(48)),grade:grade,strength:strength,frame:frame.code,fields:fields,longEdge:longEdge,quality:jpegLevel)
    }
    private func applyPreset(_ p:Preset) {
        named = p
        activeID = "custom"
        grade = p.grade
        strength = p.strength
        frame = p.design
        fields = p.fields
        longEdge = p.longEdge
        jpegLevel = p.quality
        mode = 0
        message = "已套用「" + p.name + "」"
        shelf = false
        render()
    }
    private var top: some View {
        HStack(spacing:12) {
            Glyph("xmark","关闭  Esc") { s.dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
            Text("调色与边框").font(.system(size:16,weight:.semibold))
            Text(asset.url.lastPathComponent).lineLimit(1).truncationMode(.middle).mono().foregroundStyle(Palette.muted)
            Spacer()
            Picker("前后对比",selection:$mode) {
                Text("效果").tag(0); Text("原图").tag(1); Text("并排对比").tag(2)
            }.pickerStyle(.segmented).labelsHidden().frame(width:212)
            Spacer()
            Button { naming = false; shelf = true } label: { Label("我的预设",systemImage:"square.stack.3d.up") }
                .buttonStyle(ActionStyle(fill:Palette.lifted)).disabled(saving)
            Button("存为预设") { naming = true; shelf = true }
                .buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.14),ink:Palette.gold)).keyboardShortcut("s",modifiers:.command)
                .disabled(saving)
            Button("重置") { apply("neutral"); frame = .none; fields = FrameFields(); strength = 1; mode = 0; longEdge = 0; jpegLevel = 94; message = "" }
                .buttonStyle(ActionStyle(fill:Palette.lifted))
            if Preferences.store.data(forKey:"lastLook") != nil {
                Button("上次参数") { reloadPrevious() }.buttonStyle(ActionStyle(ink:Palette.gold))
            }
        }.padding(.horizontal,14).frame(height:49).disabled(saving)
        .sheet(isPresented:$shelf) {
            PresetShelf(library:s.presets,draft:snapshot,apply:applyPreset,saveOnOpen:naming)
                .padding(18).frame(width:450).background(Palette.side)
        }
    }
    private var styles: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:2) {
                ForEach(["全部","推荐","人像","街头","风景","电影","黑白"],id:\.self) { c in
                    let active = c == category
                    Button(c) { category = c }.buttonStyle(ActionStyle(fill:active ? Palette.lifted : .clear,ink:active ? Palette.gold : Palette.muted,height:25,horizontal:9))
                        .disabled(c == "推荐" && suggestions.isEmpty)
                }
                Spacer()
                Text("\(list.count) 款").mono().foregroundStyle(Palette.muted)
            }
            ScrollViewReader { viewer in
                ScrollView(.horizontal,showsIndicators:true) {
                    HStack(spacing:9) {
                        ForEach(list) { style in
                            let active = style.id == activeID
                            Button { apply(style.id) } label: {
                                VStack(spacing:6) {
                                    ZStack(alignment:.topTrailing) {
                                        Rectangle().fill(Palette.shadow)
                                        if let cg = variants[style.id] ?? source {
                                            Image(decorative:cg,scale:1).resizable().scaledToFill().frame(width:99,height:64).clipped()
                                        }
                                        if guide?.ids.contains(style.id) == true {
                                            Image(systemName:"sparkles").font(.system(size:11)).foregroundStyle(Palette.gold)
                                                .padding(4).onPanel(Color.black.opacity(0.72),radius:5).padding(4)
                                        }
                                    }.frame(width:99,height:64)
                                        .clipShape(RoundedRectangle(cornerRadius:6))
                                        .overlay(RoundedRectangle(cornerRadius:6).stroke(active ? Palette.gold : .clear,lineWidth:2))
                                    Text(style.name).font(.system(size:11.5,weight:active ? .semibold : .regular))
                                        .foregroundStyle(active ? Palette.gold : Palette.ink)
                                }
                            }.buttonStyle(.plain).id(style.id).help(style.source)
                        }
                    }.padding(.horizontal,2).padding(.top,2).padding(.bottom,10)
                }.onChange(of:category) { _,_ in if let first = list.first { viewer.scrollTo(first.id,anchor:.leading) } }
                    .onChange(of:activeID) { _,id in viewer.scrollTo(id,anchor:.center) }
            }
        }.padding(.horizontal,14).padding(.top,9).frame(height:155)
    }
    private var adjustments: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Label("参数边框",systemImage:"rectangle.inset.filled").font(.system(size:13,weight:.medium))
                    Spacer()
                    Picker("参数边框",selection:$frame) {
                        ForEach(FrameDesign.allCases,id:\.self) { fm in Text(fm.rawValue).tag(fm) }
                    }.labelsHidden().frame(width:148)
                }
                if frame != .none {
                    Button { fieldPopover = true } label: {
                        HStack {
                            Image(systemName:"slider.horizontal.3")
                            Text("显示字段、地点与署名")
                            Spacer()
                            Image(systemName:"chevron.right")
                        }
                    }.buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.11),ink:Palette.gold,height:31))
                        .popover(isPresented:$fieldPopover,arrowEdge:.leading) { fieldControls }
                    Text([info.camera,info.exposure].compactMap{$0}.joined(separator:"  ·  ").nonEmpty ?? "无可用相机参数，采用简洁版式。")
                        .font(.system(size:11)).foregroundStyle(Palette.muted).lineLimit(3)
                }
                DisclosureGroup {
                    HStack {
                        Text("照片长边")
                        Spacer()
                        Picker("长边",selection:$longEdge) {
                            ForEach(Preset.sizes,id:\.self) { n in Text(n == 0 ? "原尺寸" : "\(n) px").tag(n) }
                        }.labelsHidden().frame(width:122)
                    }
                    HStack {
                        Text("JPEG 质量")
                        Slider(value:Binding(get:{Double(jpegLevel)},set:{jpegLevel=Int($0.rounded())}),in:60...100,step:1).controlSize(.small)
                        Text("\(jpegLevel)%").mono().frame(width:36)
                    }
                    Text("只缩小照片，添加边框后画布会略大。").font(.caption).foregroundStyle(Palette.muted)
                } label: {
                    Text("导出规格   ·   " + snapshot.sizeLabel + "   ·   \(jpegLevel)%").font(.system(size:12,weight:.medium))
                }.font(.system(size:12))
                Rule()
                HStack {
                    Image(systemName:"sparkles").foregroundStyle(Palette.gold)
                    Text("这张怎么调").font(.system(size:14,weight:.semibold))
                    Spacer()
                    Button("应用建议") {
                        guard let guide else { return }
                        activeID = "auto"; grade = guide.suggestion; strength = 1; mode = 0
                    }.buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.11),ink:Palette.gold,height:26)).disabled(guide == nil)
                }
                if let guide {
                    Canvas { c,size in
                        let width = size.width / CGFloat(max(guide.histogram.count,1))
                        for (i,x) in guide.histogram.enumerated() {
                            let h = max(0.5,CGFloat(x)*size.height)
                            c.fill(Path(CGRect(x:CGFloat(i)*width,y:size.height-h,width:max(1,width-0.5),height:h)),with:.color(Color(white:0.46+0.45*Double(i)/64)))
                        }
                    }.frame(height:36).accessibilityLabel("原片亮度直方图")
                    ForEach(guide.tips,id:\.self) { tip in Text(tip).font(.system(size:12)).foregroundStyle(Palette.ink.opacity(0.88)).lineSpacing(3).fixedSize(horizontal:false,vertical:true) }
                    HStack(spacing:4) {
                        ForEach(suggestions) { look in
                            Button(look.name) { category = "推荐"; apply(look.id) }
                                .buttonStyle(ActionStyle(fill:Palette.lifted,ink:Palette.gold,height:25,horizontal:7))
                        }
                    }
                } else { Text("分析画面内容与亮度分布…").font(.caption).foregroundStyle(Palette.muted) }
                Rule()
                HStack {
                    Text(name).font(.system(size:14,weight:.semibold))
                    Spacer()
                    Button("存为下次参数") { savePrevious(); message = "已保存，下一张可沿用这组参数" }
                        .buttonStyle(ActionStyle(ink:Palette.muted,height:23,horizontal:3))
                }
                slider("强度",$strength,0...1,percent:true)
                if let look = chosen {
                    Text(look.lesson).font(.system(size:12)).lineSpacing(3).fixedSize(horizontal:false,vertical:true).foregroundStyle(Palette.muted)
                    if let url = URL(string:look.url),url.scheme == "https" {
                        Link(destination:url) { Label(look.source,systemImage:"arrow.up.right.square").font(.system(size:11)) }.foregroundStyle(Palette.gold)
                        Text("拾光原创近似调色，点击查看灵感来源。").font(.system(size:11)).foregroundStyle(Palette.muted)
                    }
                }
                Rule()
                Text("对照练习").font(.system(size:13,weight:.semibold))
                slider("曝光",$grade.ev,-2...2)
                slider("对比",$grade.contrast)
                slider("高光",$grade.highlights)
                slider("阴影",$grade.shadows)
                slider("冷暖",$grade.warmth)
                slider("色调",$grade.tint)
                slider("饱和度",$grade.saturation)
                slider("褪色",$grade.fade,0...100)
                slider("冷影暖光",$grade.split)
                Text("双击右侧数值可单独归零。高光溢出的区域无法从 JPEG 恢复细节。")
                    .font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
            }.padding(17)
        }.background(Palette.bar.opacity(0.52)).disabled(saving)
    }

    private var fieldControls: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("边框内容").font(.system(size:15, weight:.semibold))
                Spacer()
                Button("仅文字") {
                    fields = FrameFields(brand:false,camera:false,lens:false,focal:false,aperture:false,shutter:false,iso:false,date:false,location:fields.location,author:fields.author,caption:fields.caption)
                }.buttonStyle(.borderless)
                Button("全选") { fields = FrameFields(location:fields.location,author:fields.author,caption:fields.caption) }.buttonStyle(.borderless)
            }
            LazyVGrid(columns:[GridItem(.flexible(),alignment:.leading),GridItem(.flexible(),alignment:.leading)],spacing:11) {
                Toggle("相机品牌",isOn:$fields.brand)
                Toggle("机型",isOn:$fields.camera)
                Toggle("镜头",isOn:$fields.lens)
                Toggle("拍摄日期",isOn:$fields.date)
                Toggle("焦距",isOn:$fields.focal)
                Toggle("光圈",isOn:$fields.aperture)
                Toggle("快门速度",isOn:$fields.shutter)
                Toggle("感光度 ISO",isOn:$fields.iso)
            }.toggleStyle(.checkbox)
            Rule()
            Group {
                TextField("地点，例如 杭州 · 西湖",text:$fields.location)
                TextField("摄影署名",text:$fields.author)
                TextField("短标题",text:$fields.caption)
            }.textFieldStyle(.roundedBorder)
            Text("空白项自动隐藏。地点仅使用你输入的文字。批量导出共用文字，相机参数逐张读取。")
                .font(.caption).foregroundStyle(Palette.muted).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            HStack { Spacer(); Button("完成") { fieldPopover = false }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }
        }.padding(19).frame(width:315)
    }

    private func slider(_ text:String, _ value:Binding<Double>, _ range:ClosedRange<Double> = -100...100, percent:Bool = false) -> some View {
        HStack(spacing:7) {
            Text(text).font(.system(size:12)).frame(width:52,alignment:.leading)
            Slider(value:value,in:range).controlSize(.small)
            Text(percent ? "\(Int((value.wrappedValue*100).rounded()))%" : String(format:text == "曝光" ? "%+.2f" : "%+.0f",value.wrappedValue))
                .mono(11.5).foregroundStyle(Palette.gold).frame(width:48,alignment:.trailing)
                .onTapGesture(count:2) { value.wrappedValue = percent ? 1 : 0 }
        }
    }

    private var bottom: some View {
        HStack {
            if saving { ProgressView().controlSize(.small) }
            Text(message.isEmpty ? "sRGB JPEG 副本   ·   保留原片   ·   配对素材使用相机直出图" : message)
                .font(.system(size:12)).foregroundStyle(failures.isEmpty ? Palette.muted : Palette.red).lineLimit(2).help(failures.joined(separator:"\n"))
            Spacer()
            if saving {
                Button("停止后续导出") { saveTask?.cancel() }.buttonStyle(ActionStyle(fill:Palette.lifted))
            } else {
                if !outputs.isEmpty {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(Array(outputs.prefix(30))) }.buttonStyle(ActionStyle(ink:Palette.gold))
                }
                if selection.count > 1 {
                    Button("应用到所选 \(selection.count) 张…") { export(selection) }.buttonStyle(ActionStyle(fill:Palette.lifted))
                }
                Button("导出这张…") { export([asset]) }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base,height:32,horizontal:16))
            }
        }.padding(.horizontal,15).frame(height:52).disabled(source == nil)
    }

    private func apply(_ id:String) {
        guard let style = looks.first(where: { $0.id == id }) else { return }
        named = nil; activeID = id
        grade = style.params
        mode = 0
        if strength == 0 { strength = 1 }
    }
    private func render() {
        guard let source else { return }
        let g = grade, amount = strength, design = frame, configuration = fields, info = info, asset = asset
        previewTask?.cancel()
        previewTask = Task {
            try? await Task.sleep(for:.milliseconds(23))
            guard !Task.isCancelled else { return }
            do {
                let work = Task.detached(priority:.userInitiated) {
                    let image = try Grading.render(source,grade:g,strength:amount)
                    return try Matting.render(image,frame:design,asset:asset,info:info,fields:configuration)
                }
                let cg = try await withTaskCancellationHandler { try await work.value } onCancel:{ work.cancel() }
                if !Task.isCancelled { output = cg; if mode == 1 { mode = 0 } }
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
    @MainActor private func load() async {
        do {
            let collection = try Grading.looks()
            looks = collection
            async let metadata = Preview.info(asset)
            guard let cg = await Preview.image(asset,maxPixel:1700),!Task.isCancelled else { message = "当前格式不可预览"; return }
            source = cg
            info = await metadata
            if frame != .none { render() }
            let known = s.entries[asset.id]?.analysis
            let thumbnail = await Preview.image(asset,maxPixel:512) ?? cg
            let hints = Task.detached(priority:.userInitiated) {
                let ai = known ?? (try? LocalVision.analyze(cg))
                return Grading.guide(cg,ai:ai,looks:collection)
            }
            for style in collection {
                if Task.isCancelled { hints.cancel(); return }
                let image = await Task.detached(priority:.utility) {
                    try? Grading.render(thumbnail,grade:style.params,strength:1)
                }.value
                variants[style.id] = image
            }
            guide = await hints.value
        } catch { message = error.localizedDescription }
    }
    private struct Previous: Codable { var grade:Grade; var amount:Double; var frame:String; var fields:FrameFields }
    private func savePrevious() {
        let settings = Previous(grade:grade,amount:strength,frame:frame.rawValue,fields:fields)
        if let data = try? JSONEncoder().encode(settings) { Preferences.store.set(data,forKey:"lastLook") }
    }
    private func reloadPrevious() {
        guard let data = Preferences.store.data(forKey:"lastLook"), let p = try? JSONDecoder().decode(Previous.self,from:data) else { return }
        named = nil; grade = p.grade; strength = p.amount; activeID = "custom"; frame = FrameDesign(rawValue:p.frame) ?? .none; fields = p.fields; mode = 0
    }
    private func export(_ assets:[Asset]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "导出 JPEG 副本"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var target = snapshot
        if frame != .none && named == nil { target.name += " - " + frame.rawValue }
        let recipe = target
        saving = true; outputs = []; failures = []
        saveTask = Task { @MainActor in
            for (i,item) in assets.enumerated() {
                if Task.isCancelled { break }
                message = "正在导出  \(i+1) / \(assets.count)"
                do {
                    let result = try await recipe.export(item,to:folder)
                    outputs.append(result)
                } catch { if !Task.isCancelled { failures.append(item.name + " · " + error.localizedDescription) } }
            }
            saving = false
            if let error = failures.first { message = "成功 \(outputs.count) 张，失败 \(failures.count) 张。\(error)" }
            else { message = (Task.isCancelled ? "已停止，" : "") + "已另存 \(outputs.count) 张 JPEG 副本" }
        }
    }
}
private extension String {
    var nonEmpty:String? { isEmpty ? nil : self }
}
