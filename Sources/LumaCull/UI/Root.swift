import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @ObservedObject var s: Studio
    @ViewState private var dropping = false
    var body: some View {
        ZStack {
            Palette.base.ignoresSafeArea()
            VStack(spacing:0) {
                titlebar
                Rule()
                if let live = s.live {
                    HStack(spacing:10) {
                        Image(systemName:"iphone.radiowaves.left.and.right")
                        Text("图库共享中").fontWeight(.semibold)
                        Text("标记和星级双向同步  ·  \(live.deadline.formatted(date:.omitted,time:.shortened)) 结束").foregroundStyle(Palette.muted)
                        Spacer()
                        Button("查看二维码") { s.show(.phone) }
                            .buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.11),ink:Palette.gold,height:24))
                        Button("停止共享") { s.endSharing() }
                            .buttonStyle(ActionStyle(fill:Palette.lifted,height:24))
                    }.font(.system(size:12)).foregroundStyle(Palette.gold).padding(.horizontal,16)
                        .frame(height:36).background(Palette.gold.opacity(0.055))
                    Rule()
                }
                if s.root == nil { Welcome(s:s,dragging:dropping) }
                else {
                    HStack(spacing:0) {
                        if s.showSidebar && !s.viewing { SideRail(s:s).frame(width:184); Rule(vertical:true) }
                        VStack(spacing:0) {
                            if s.viewing { Viewer(s:s) }
                            else { Browser(s:s) }
                            Rule()
                            ReviewBar(s:s)
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                        if s.inspector { Rule(vertical:true); Inspector(s:s).frame(width:227) }
                    }
                }
            }.disabled(s.blocked)
            if dropping && s.root != nil { RoundedRectangle(cornerRadius:14).stroke(Palette.gold,lineWidth:3).padding(4) }
            if let notice = s.notice {
                VStack { Spacer(); Text(notice.text).font(.system(size:13,weight:.medium)).padding(.horizontal,18).padding(.vertical,11).onPanel(Palette.lifted,radius:10).shadow(color:.black.opacity(0.35),radius:12,y:4).padding(.bottom,70) }
                    .allowsHitTesting(false)
            }
            if s.blocked { progress }
        }
        .foregroundStyle(Palette.ink)
        .background(Palette.base)
        .ignoresSafeArea()
        .onDrop(of:[UTType.fileURL],isTargeted:$dropping) { providers in
            guard !s.blocked, s.panel == nil, let p = providers.first else { return false }
            p.loadItem(forTypeIdentifier:UTType.fileURL.identifier,options:nil) { data,_ in
                let url = (data as? URL) ?? (data as? Data).flatMap { URL(dataRepresentation:$0,relativeTo:nil) }
                guard let url, url.isFileURL else { return }
                Task { @MainActor in s.open(url.hasDirectoryPath ? url : url.deletingLastPathComponent()) }
            }
            return true
        }
        .sheet(item:s.binding(\.panel)) { panel in
            Group {
                if panel == .color, let hero = s.colorSelection.first {
                    ColorDesk(s:s, asset:hero, selection:s.colorSelection)
                } else if panel == .quick { QuickExport(s:s) }
                else { Sheets(s:s,which:panel) }
            }.preferredColorScheme(.dark).tint(Palette.gold)
        }
    }
    private var progress: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing:16) {
                if let op = s.busy {
                    Text(op.label).font(.headline)
                    ProgressView(value:Double(op.done),total:Double(max(1,op.total)))
                    Text("\(op.done) / \(op.total)").mono()
                    if let job = s.presetJob {
                        Button("停止后续导出") { job.cancel() }.buttonStyle(ActionStyle(fill:Palette.lifted))
                    }
                } else {
                    ProgressView().controlSize(.small)
                    Text("已发现 \(s.scanCount) 个文件").font(.headline)
                    Button("取消扫描") { s.scanTask?.cancel() }.buttonStyle(ActionStyle(fill:Palette.lifted))
                }
            }.frame(width:240).padding(24).onPanel(Palette.bar,radius:16)
        }
    }
    private var titlebar: some View {
        HStack(spacing:9) {
            Color.clear.frame(width:73,height:2)
            LensMark().frame(width:25,height:25)
            Text("拾光").font(.system(size:15.5,weight:.bold))
            if s.root == nil { Text("LumaCull").font(.system(size:15,weight:.medium,design:.rounded)).foregroundStyle(Palette.muted) }
            if let folder = s.root {
                Glyph("sidebar.left","素材侧栏",selected:s.showSidebar && !s.viewing) {
                    if s.viewing { s.exitViewer() } else { s.showSidebar.toggle(); s.update() }
                }
                Rule(vertical:true).frame(height:19)
                Menu {
                    Button("打开其他文件夹…") { s.openPanel() }
                    Button("在访达中显示") { NSWorkspace.shared.open(folder) }
                    Divider()
                    ForEach(s.recents,id:\.self) { path in Button(path) { s.open(URL(fileURLWithPath:path,isDirectory:true)) } }
                } label: {
                    HStack(spacing:7) {
                        Image(systemName:"folder")
                        Text(folder.lastPathComponent).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                        Image(systemName:"chevron.down").font(.system(size:10))
                    }.contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal:false,vertical:true).frame(maxWidth:190,alignment:.leading).help(folder.path)
                Spacer(minLength:0)
                if s.indexing {
                    Text("读取拍摄信息  \(s.tally.info) / \(s.assets.count)").font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                } else if s.aiWorking && s.viewing {
                    Text("分析中  \(s.tally.analyzed) / \(s.tally.photos)").font(.caption).foregroundStyle(Palette.gold)
                }
                Glyph("arrow.clockwise","重新扫描  ⌘R") { s.open(folder,preserve:true) }
                Button { s.openPanel() } label: { Label("打开文件夹",systemImage:"folder.badge.plus") }
                    .buttonStyle(ActionStyle(fill:Color.white.opacity(0.065))).help("⌘O")
                Button { s.openColor() } label: { Label("调色与边框",systemImage:"camera.filters") }
                    .buttonStyle(ActionStyle(fill:Color.white.opacity(0.07),ink:Palette.gold)).disabled(s.current == nil || s.active == .video && s.selection.count <= 1).help("预览风格与学习调色  E")
                Button { s.show(.quick) } label: { Label("预设导出",systemImage:"square.stack.3d.up") }
                    .buttonStyle(ActionStyle(fill:Color.white.opacity(0.07))).help("用已保存的预设批量导出  ⇧⌘E")
                Button { s.show(.export) } label: { Label("导出",systemImage:"square.and.arrow.up") }
                    .buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base)).disabled(s.assets.isEmpty).help("复制原片或制作联系表  ⌘E")
                Rule(vertical:true).frame(height:19)
                Glyph("info.circle","素材信息  I",selected:s.inspector) { s.inspector.toggle(); s.update() }
            } else { Spacer() }
            if s.root == nil {
                Button { s.show(.phone) } label: { Label("手机选片",systemImage:"qrcode.viewfinder") }
                    .buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.09),ink:Palette.gold))
            } else {
                Glyph("qrcode.viewfinder","手机选片",selected:s.live != nil) { s.show(.phone) }
            }
            Glyph("keyboard","快捷键  ?") { s.show(.shortcuts) }
            Glyph("gearshape","设置  ⌘,") { s.show(.settings) }
        }.padding(.leading,7).padding(.trailing,13).frame(height:51)
            .background(Palette.side).background(WindowDrag())
    }
}
struct WindowDrag: NSViewRepresentable {
    final class Draggable: NSView { override var mouseDownCanMoveWindow: Bool { true } }
    func makeNSView(context:Context) -> NSView { Draggable() }
    func updateNSView(_ view:NSView, context:Context) {}
}

struct Welcome: View {
    @ObservedObject var s: Studio
    let dragging: Bool
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:0) {
                Text("L U M A C U L L     /     拾  光").mono(11).foregroundStyle(Palette.gold)
                Text("挑出值得留下的瞬间").font(.system(size:31, weight:.semibold)).padding(.top,16)
                Text("把拍摄文件夹拖到窗口，或从本机与存储卡打开。")
                    .font(.system(size:14)).foregroundStyle(Palette.muted).padding(.top,12)
                HStack(spacing:15) {
                    Button { s.openPanel() } label: {
                        Label("打开文件夹",systemImage:"folder.badge.plus").font(.system(size:14,weight:.semibold))
                    }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base,height:42,horizontal:21))
                    Shortcut("⌘ O")
                    Toggle("包含子文件夹",isOn:s.binding(\.recursive)).font(.system(size:12)).foregroundStyle(Palette.muted).toggleStyle(.checkbox)
                }.padding(.top,28)
                if !s.recents.isEmpty {
                    HStack {
                        Text("最近打开").font(.system(size:12,weight:.semibold))
                        Spacer()
                        Button("清空记录") { s.recents.removeAll(); Preferences.store.removeObject(forKey:"recent"); s.update() }
                            .buttonStyle(.plain).foregroundStyle(Palette.muted).font(.caption)
                    }.padding(.top,44).padding(.bottom,7)
                    ForEach(s.recents.prefix(3),id:\.self) { path in
                        Rule()
                        Button {
                            s.open(URL(fileURLWithPath:path,isDirectory:true))
                        } label: {
                            HStack(spacing:10) {
                                Image(systemName:"folder").foregroundStyle(Palette.gold)
                                Text(URL(fileURLWithPath:path).lastPathComponent).lineLimit(1)
                                Spacer()
                                Text((path as NSString).deletingLastPathComponent).lineLimit(1).truncationMode(.head).foregroundStyle(Palette.muted).frame(maxWidth:180,alignment:.trailing)
                                Image(systemName:"chevron.right").font(.caption)
                            }
                        }.buttonStyle(ActionStyle(height:38,horizontal:2))
                    }
                }
                HStack(spacing:6) {
                    Image(systemName:"lock")
                    Text("本地预览与 AI 分析   ·   原片保留在原目录")
                }.font(.system(size:12)).foregroundStyle(Palette.muted).padding(.top,34)
            }.frame(width:420,alignment:.leading)
            Spacer().frame(width:62)
            VStack(spacing:24) {
                Spacer()
                ZStack {
                    ForEach(0..<3,id:\.self) { index in
                        let angle = [-12.0,11.0,-2.0][index]
                        RoundedRectangle(cornerRadius:10,style:.continuous)
                            .fill(index == 2 ? Palette.bar : Palette.lifted)
                            .overlay(RoundedRectangle(cornerRadius:10).stroke(.white.opacity(index == 2 ? 0.22 : 0.09)))
                            .frame(width:198,height:144).shadow(color:.black.opacity(0.28),radius:14,y:5)
                            .rotationEffect(.degrees(angle)).offset(x:CGFloat(index-1)*8,y:CGFloat(index)*3)
                    }
                    LensMark().frame(width:90,height:90).offset(x:8,y:6)
                }.padding(.bottom,10)
                VStack(spacing:9) {
                    Text(dragging ? "松开以打开" : "拖放素材文件夹").font(.system(size:16,weight:.semibold))
                    Text("RAW + JPG 自动配对    /    视频独立浏览").font(.system(size:12)).foregroundStyle(Palette.muted)
                }
                Spacer()
            }.frame(width:355,height:360)
                .background(RadialGradient(colors:[Palette.gold.opacity(0.085),Color.clear],center:.center,startRadius:0,endRadius:236))
                .overlay(RoundedRectangle(cornerRadius:22).stroke(dragging ? Palette.gold : Color.white.opacity(0.18),style:StrokeStyle(lineWidth:1.1,dash:[5,5])))
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}
struct SideRail: View {
    @ObservedObject var s: Studio
    private func row(_ f: Shelf,_ n: Int? = nil) -> some View {
        let current = f == s.filters.shelf
        let ink = current ? Palette.gold : f == .rejected && (n ?? 0)>0 ? Palette.red : Palette.ink
        return Button { s.shelf(f) } label: {
            HStack(spacing:10) {
                Image(systemName:f.symbol).frame(width:17).foregroundStyle(current || f == .rejected ? ink : Palette.muted)
                Text(f.rawValue).font(.system(size:13,weight:current ? .semibold : .regular))
                Spacer(minLength:2)
                if let n { Text(String(n)).mono().foregroundStyle(current ? Palette.gold : Palette.muted) }
            }
        }.buttonStyle(ActionStyle(fill:current ? Palette.gold.opacity(0.12) : .clear,ink:ink,height:34,horizontal:10))
    }
    private func title(_ name:String) -> some View {
        Text(name).font(.system(size:11,weight:.medium)).foregroundStyle(Palette.muted).padding(.leading,10).padding(.top,16).padding(.bottom,7)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:2) {
                    title("素材库")
                    row(.all,s.assets.count)
                    row(.picks,s.tally.picks)
                    row(.unmarked,s.tally.neutral)
                    row(.rejected,s.tally.rejected)
                    Rule().padding(.horizontal,8).padding(.top,13)
                    title("智能筛选")
                    row(.top)
                    row(.similar,s.groups.isEmpty ? nil : s.groups.count).help("按场景分组，数字为组数")
                    row(.portrait,s.tally.analyzed == 0 ? nil : s.tally.portrait)
                    row(.landscape,s.tally.analyzed == 0 ? nil : s.tally.landscape)
                    row(.person,s.people.isEmpty ? nil : s.people.count)
                    if !s.people.isEmpty {
                        ForEach(s.people.prefix(4),id:\.id) { person in
                            Button { s.shelf(.person,person:person.id) } label: {
                                HStack(spacing:9) {
                                    if let a = s.byID[person.cover] {
                                        Thumb(asset:a,face:person.box).frame(width:23,height:23).clipShape(Circle())
                                    }
                                    Text(s.personName(person.id)).lineLimit(1)
                                    Spacer(minLength:2)
                                    Text(String(person.members.count)).mono().foregroundStyle(Palette.muted)
                                }
                            }.buttonStyle(ActionStyle(ink:s.filters.person == person.id ? Palette.gold : Palette.ink,height:32))
                        }
                        Button("管理全部人物") { s.show(.people) }.buttonStyle(ActionStyle(ink:Palette.muted))
                    }
                }
            }
            VStack(alignment:.leading,spacing:9) {
                if s.remoteWorking || s.aiWorking || s.aiPhase != nil {
                    HStack {
                        Text(s.aiPhase ?? (s.remoteWorking ? "外部评分中" : "本机分析中")).font(.caption).foregroundStyle(Palette.gold)
                        Spacer()
                        if s.aiWorking || s.remoteWorking {
                            Button("暂停") { s.visionTask?.cancel(); s.remoteTask?.cancel() }.buttonStyle(.plain).font(.caption)
                        }
                    }
                    ProgressView(value:Double(s.tally.analyzed),total:Double(max(s.tally.photos,1))).controlSize(.small)
                    Text("\(s.tally.analyzed) / \(s.tally.photos)   张照片").mono().foregroundStyle(Palette.muted)
                } else {
                    Button {
                        if s.tally.analyzed == s.tally.photos { s.shelf(.top) }
                        else { s.analyze() }
                    } label: {
                        Label(s.tally.analyzed == s.tally.photos && s.tally.photos > 0 ? "查看智能精选" : (s.tally.analyzed > 0 ? "继续本机分析" : "开始本机分析"),systemImage:"sparkles")
                            .frame(maxWidth:.infinity)
                    }.buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.13),ink:Palette.gold,height:33)).disabled(s.tally.photos == 0)
                    Text(s.tally.analyzed == 0 ? "在本机运行，无需上传" : "已分析 \(s.tally.analyzed) / \(s.tally.photos) 张")
                        .font(.system(size:11)).foregroundStyle(Palette.muted).frame(maxWidth:.infinity)
                }
            }.padding(.horizontal,6).padding(.vertical,15)
            Rule()
            Button { s.show(.recovery) } label: {
                HStack { Image(systemName:"clock.arrow.circlepath"); Text("恢复记录"); Spacer()
                    if !s.history.isEmpty { Text(String(s.history.count)).mono() }
                }
            }.buttonStyle(ActionStyle(ink:Palette.muted,height:42))
        }.padding(.horizontal,10).background(Palette.side)
    }
}
