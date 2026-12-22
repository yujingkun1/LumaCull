import SwiftUI

struct Browser: View {
    @ObservedObject var s: Studio
    @ViewState private var showDate = false
    @FocusState private var searching: Bool
    private var filter: Filters { s.filters }
    var body: some View {
        VStack(spacing:0) {
            toolbar
            if filter.shelf.smart || filter.shelf == .rejected || filter.shelf == .picks { contextBar }
            Rule()
            if s.assets.isEmpty {
                EmptyMessage(icon:"folder",title:"这个文件夹没有可浏览的素材",text:"可在设置里开启「包含子文件夹」，然后重新扫描。")
            } else if s.matches.count == 0 {
                empty
            } else {
                GeometryReader { proxy in
                    HStack(spacing:0) {
                        if filter.pane != .videos { column(.photo) }
                        if filter.pane == .both { Rule(vertical:true) }
                        if filter.pane != .photos {
                            column(.video).frame(width:filter.pane == .both ? max(202,min(375,proxy.size.width * 0.27)) : nil)
                        }
                    }
                }
            }
        }
    }
    private var toolbar: some View {
        HStack(spacing:9) {
            Text(filter.shelf.rawValue).font(.system(size:18,weight:.semibold)).fixedSize()
            if !filter.shelf.smart {
                HStack(spacing:2) {
                    ForEach(Pane.allCases, id:\.self) { pane in
                        let on = filter.pane == pane
                        Button(pane.rawValue) { s.filters.pane = pane; s.applyFilters() }
                            .buttonStyle(ActionStyle(fill:on ? Palette.lifted : .clear,ink:on ? Palette.ink : Palette.muted,height:24,horizontal:8))
                    }
                }.padding(3).onPanel(Palette.shadow).layoutPriority(1)
            }
            Spacer(minLength:0)
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Palette.muted)
                TextField("文件名 / 相机",text:s.filterBinding(\.search))
                    .textFieldStyle(.plain).font(.system(size:12)).focused($searching)
                    .onReceive(NotificationCenter.default.publisher(for:.focusSearch)) { _ in searching = true }
                if !filter.search.isEmpty {
                    Button { s.filters.search = ""; s.applyFilters() } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain)
                }
            }.padding(.horizontal,9).frame(minWidth:78,idealWidth:160,maxWidth:185,minHeight:29).onPanel(Color.white.opacity(0.065))
            Button { showDate.toggle() } label: {
                HStack(spacing:5) {
                    Image(systemName:"calendar")
                    if filter.hasDates { Text(filter.from == filter.to ? filter.from.map(day) ?? "日期" : "日期范围") }
                    else { Text("日期") }
                }
            }.buttonStyle(ActionStyle(fill:filter.hasDates ? Palette.gold.opacity(0.14) : Color.white.opacity(0.065),ink:filter.hasDates ? Palette.gold : Palette.ink))
                .popover(isPresented:$showDate) { CalendarFilter(s:s,open:$showDate) }
            Menu {
                Section("最低星级") {
                    ForEach(0...5,id:\.self) { i in
                        Button { s.filters.minStars = i; s.applyFilters() } label: {
                            if filter.minStars == i { Label(i == 0 ? "全部星级" : "至少 \(i) 星",systemImage:"checkmark") }
                            else { Text(i == 0 ? "全部星级" : "至少 \(i) 星") }
                        }
                    }
                }
                Toggle("仅含 RAW",isOn:s.filterBinding(\.onlyRaw))
                Divider()
                Button("清除筛选条件") { s.resetFilters() }
            } label: {
                Image(systemName:"line.3.horizontal.decrease.circle").font(.system(size:15))
                    .foregroundStyle(filter.minStars > 0 || filter.onlyRaw ? Palette.gold : Palette.ink)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("星级及格式")
            if filter.shelf != .similar && filter.shelf != .top {
                Menu {
                    Picker("排序依据",selection:s.filterBinding(\.ordering)) {
                        ForEach(Ordering.allCases,id:\.self) { order in Text(order.rawValue).tag(order) }
                    }
                    Divider()
                    Toggle("降序",isOn:s.filterBinding(\.descending))
                } label: {
                    Label(filter.ordering.rawValue,systemImage:filter.descending ? "arrow.down" : "arrow.up")
                }.menuStyle(.borderlessButton).fixedSize().help("排序")
            }
            if filter.narrowed { Glyph("xmark.circle.fill","清除筛选条件",color:Palette.gold) { s.resetFilters() } }
        }.padding(.horizontal,16).frame(height:55).background(Palette.side.opacity(0.8))
    }
    @ViewBuilder private var contextBar: some View {
        HStack(spacing:12) {
            if filter.shelf == .picks {
                Image(systemName:"flag.fill").foregroundStyle(Palette.green)
                Text("已保留 \(s.tally.picks) 项").fontWeight(.semibold)
                Text(s.matches.count == s.tally.picks ? "RAW 与配对照片一起复制" : "当前显示 \(s.matches.count) 项")
                    .foregroundStyle(Palette.muted).lineLimit(1)
                Spacer()
                Button { s.show(.copyPicks) } label: { Label("复制已保留…",systemImage:"folder.badge.plus") }
                    .buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base))
                    .disabled(s.tally.picks == 0).help("选择文件夹，批量复制已保留的原片与视频")
            } else if filter.shelf == .rejected {
                Image(systemName:"trash").foregroundStyle(Palette.red)
                Text("正在复核 \(s.matches.count) / \(s.tally.rejected) 项").fontWeight(.semibold)
                Text("按 D 清除所选标记").foregroundStyle(Palette.muted)
                Spacer()
                Button("移入废纸篓…") { s.requestTrash() }
                    .buttonStyle(ActionStyle(fill:Palette.red,ink:Palette.base)).disabled(s.matches.count == 0 || s.indexing && filter.hasDates)
            } else if filter.shelf == .top {
                Text("按评分取前")
                TextField("张数",value:Binding(get:{s.filters.limit},set:{ s.filters.limit = min(100000,max(1,$0)); s.applyFilters() }),format:.number.grouping(.never))
                    .frame(width:55).textFieldStyle(.roundedBorder).monospacedDigit()
                Text("张")
                Stepper("名额",value:s.filterBinding(\.limit),in:1...100000).labelsHidden()
                Toggle("每个场景限一张",isOn:s.filterBinding(\.uniqueScenes)).toggleStyle(.checkbox)
                Spacer()
                Button("保留本页 \(s.matches.count) 张") { s.changeMarks(Set(s.matches.photos.map(\.id))) { $0.flag = .pick } }
                    .buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.12),ink:Palette.gold)).disabled(s.matches.count == 0 || s.aiWorking || s.aiPhase != nil || (filter.hasDates && s.indexing))
            } else if filter.shelf == .similar {
                Text("按组排列").fontWeight(.medium)
                Text("每组建议保留一张，跳过已有星级与保留标记").foregroundStyle(Palette.muted).lineLimit(1)
                Spacer()
                Button("标记建议删除项") { s.markSuggestions() }
                    .buttonStyle(ActionStyle(fill:Palette.red.opacity(0.11),ink:Palette.red)).disabled(s.matches.count == 0 || s.aiWorking || s.aiPhase != nil)
            } else if filter.shelf == .person {
                Menu {
                    ForEach(s.people,id:\.id) { person in
                        Button("\(s.personName(person.id))  ·  \(person.members.count)") { s.shelf(.person,person:person.id) }
                    }
                } label: { Text(filter.person.map(s.personName) ?? "选择人物") }
                    .fixedSize().disabled(s.people.isEmpty)
                Button("命名与合并") { s.show(.people) }.buttonStyle(ActionStyle(fill:Palette.lifted)).disabled(s.people.isEmpty)
                Spacer()
                Button("从此人物移除所选") {
                    if let id = s.filters.person { s.edits.removed[id,default:[]].formUnion(s.selection); s.savePeople() }
                }.buttonStyle(ActionStyle(ink:Palette.muted)).disabled(s.selection.isEmpty)
            } else {
                Text("根据画面内容筛选，可叠加日期与星级").foregroundStyle(Palette.muted)
                Spacer()
            }
            if filter.shelf.smart && s.tally.analyzed < s.tally.photos && !s.aiWorking {
                Button("继续分析") { s.analyze() }.buttonStyle(ActionStyle(ink:Palette.gold))
            }
        }.font(.system(size:12)).padding(.horizontal,16).frame(height:43).background(filter.shelf == .rejected ? Palette.red.opacity(0.07) : Palette.bar)
    }

    @ViewBuilder private var empty: some View {
        if filter.shelf.smart && (s.aiWorking || s.aiPhase != nil) {
            EmptyMessage(icon:"sparkles",title:s.aiPhase ?? "正在本机分析照片",text:"已分析 \(s.tally.analyzed) / \(s.tally.photos) 张，其他素材仍可正常浏览。")
        } else if filter.shelf == .picks && s.tally.picks == 0 {
            EmptyMessage(icon:"flag",title:"还没有保留的素材",text:"浏览时按 A 标记保留，之后可以在这里一起复制。")
        } else if filter.shelf == .rejected && !filter.narrowed && s.tally.rejected == 0 {
            EmptyMessage(icon:"checkmark.circle",title:"没有待删除的素材",text:"浏览时按 S 标记，在这里复核并移入废纸篓。")
        } else if filter.shelf == .similar {
            EmptyMessage(icon:"square.on.square",title:"没有找到符合条件的相似组",text:"每组至少需要两张照片符合当前条件。")
        } else {
            EmptyMessage(icon:"photo.on.rectangle",title:"没有符合条件的素材",text:filter.narrowed ? "试试清除日期、关键词或星级限制。" : "调整当前分类，或打开其他文件夹。")
        }
    }
    private func column(_ kind:MediaKind) -> some View {
        let photo = kind == .photo
        let count = s.matches[kind].count
        return VStack(spacing:0) {
            HStack(spacing:7) {
                Image(systemName:photo ? "photo" : "video").foregroundStyle(s.active == kind ? Palette.gold : Palette.muted)
                Text(photo ? "照片" : "视频").font(.system(size:13,weight:.medium))
                Text(String(count)).mono(11.5).foregroundStyle(Palette.muted)
                if photo && s.tally.pairs > 0 && !filter.narrowed && filter.shelf == .all {
                    Text("·  \(s.tally.pairs) 组双格式").font(.system(size:11)).foregroundStyle(Palette.muted)
                }
                Spacer()
                if count > 0 {
                    Glyph(photo ? "play.rectangle" : "play.fill",photo ? "幻灯播放  ⇧ S" : "立即播放") {
                        if photo { s.toggleSlideShow() }
                        else { s.view(s.active == .video ? s.current : s.matches.videos.first); s.playing = true; s.update() }
                    }
                }
            }.padding(.leading,16).padding(.trailing,10).frame(height:39)
            if count == 0 { EmptyMessage(icon:photo ? "photo" : "film",title:photo ? "暂无照片" : "暂无视频") }
            else { ContactSheet(studio:s,kind:kind) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).background(photo ? Palette.base : Palette.shadow.opacity(0.44))
    }
}

struct CalendarFilter: View {
    @ObservedObject var s: Studio
    @Binding var open: Bool
    @ViewState private var start = Date()
    @ViewState private var end = Date()
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("拍摄日期").font(.headline)
            DatePicker("从",selection:$start,displayedComponents:.date)
            DatePicker("到",selection:$end,displayedComponents:.date)
            HStack {
                Button("仅起始日") { end = start }
                Button("所选拍摄日") { start = s.currentEntry.info?.captureDate ?? s.current?.date ?? Date(); end = start }
            }.buttonStyle(.borderless)
            Text("按拍摄信息筛选，缺失时使用文件修改日。").font(.caption).foregroundStyle(Palette.muted)
            HStack {
                Button("清除") { s.filters.from = nil; s.filters.to = nil; s.applyFilters(); open = false }
                Spacer()
                Button("应用日期") { s.filters.from = min(start,end); s.filters.to = max(start,end); s.applyFilters(); open = false }
                    .buttonStyle(.borderedProminent)
            }
        }.padding(18).frame(width:276).onAppear {
            start = s.filters.from ?? s.currentEntry.info?.captureDate ?? s.current?.date ?? Date()
            end = s.filters.to ?? start
        }
    }
}
