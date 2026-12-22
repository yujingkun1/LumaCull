import SwiftUI

struct Viewer: View {
    @ObservedObject var s: Studio
    var body: some View {
        if let a = s.current {
            VStack(spacing:0) {
                HStack(spacing:6) {
                    Button { s.exitViewer() } label: { Label("返回",systemImage:"chevron.left") }
                        .buttonStyle(ActionStyle(fill:Palette.lifted)).help("Esc")
                    Text(a.url.lastPathComponent).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle).padding(.leading,5)
                    Text("\(s.position+1) / \(s.matches[a.kind].count)").mono().foregroundStyle(Palette.muted)
                    Spacer(minLength:0)
                    if a.kind == .photo {
                        if a.rawURL != nil {
                            Button(s.useRaw ? "RAW 显影" : (a.isPair ? "JPG 预览" : "内嵌预览")) { s.useRaw.toggle(); s.update() }
                                .buttonStyle(ActionStyle(fill:Palette.gold.opacity(0.10),ink:Palette.gold))
                                .help("切换相机预览与系统 RAW 显影")
                        }
                        Glyph("rectangle.split.2x1","并排对比  C",selected:s.reference != nil) { s.compare() }
                        Glyph("minus.magnifyingglass","缩小") { s.zoom = max(0.05, (s.zoom == 0 ? 0.5 : s.zoom) / 1.5); s.update() }
                        Button(s.zoom == 0 ? "适应" : "\(Int(s.zoom*100))%") { s.zoom = s.zoom == 0 ? 1 : 0; s.update() }
                            .buttonStyle(ActionStyle(fill:Palette.lifted,horizontal:8)).help("适应窗口 / 100%  Z")
                        Glyph("plus.magnifyingglass","放大") { s.zoom = min(8,s.zoom == 0 ? 1 : s.zoom*1.5); s.update() }
                        Glyph(s.slideShow ? "pause.fill" : "play.fill","幻灯播放  ⇧ S",selected:s.slideShow) { s.toggleSlideShow() }
                    } else {
                        Glyph(s.playing ? "pause.fill" : "play.fill","播放 / 暂停  空格") { s.playing.toggle(); s.update() }
                        Glyph(s.muted ? "speaker.slash.fill" : "speaker.wave.2.fill","静音  M") { s.muted.toggle(); s.update() }
                        Picker("倍速",selection:s.binding(\.speed)) {
                            ForEach([0.5,1,1.25,1.5,2,3],id:\.self) { n in Text(String(format:"%g ×",n)).tag(n) }
                        }.labelsHidden().frame(width:76)
                        Toggle("连播",isOn:s.binding(\.continuous)).toggleStyle(.checkbox)
                    }
                    Rule(vertical:true).frame(height:18)
                    Glyph("arrow.up.left.and.arrow.down.right","全屏  F") { NSApp.keyWindow?.toggleFullScreen(nil) }
                }.padding(.horizontal,13).frame(height:44).background(Palette.side)
                ZStack {
                    Palette.shadow
                    if a.kind == .photo {
                        HStack(spacing:2) {
                            if let ref = s.reference {
                                PhotoCanvas(asset:ref,raw:false,zoom:s.binding(\.zoom))
                                    .overlay(alignment:.topLeading) {
                                        Text("参考  ·  " + ref.name).font(.caption).padding(7).onPanel(Palette.bar.opacity(0.9)).padding(10)
                                    }
                                Rule(vertical:true)
                            }
                            PhotoCanvas(asset:a,raw:s.useRaw,zoom:s.binding(\.zoom))
                                .overlay(alignment:.topTrailing) {
                                    let mark = s.currentEntry.mark.flag
                                    if mark != .neutral {
                                        Text(mark == .pick ? "已保留" : "待删除").font(.system(size:12,weight:.medium))
                                            .padding(.horizontal,10).padding(.vertical,6)
                                            .foregroundStyle(mark == .pick ? Palette.green : Palette.red).onPanel(Palette.shadow.opacity(0.84)).padding(10)
                                    }
                                }
                        }
                    } else {
                        ClipPlayer(asset:a,playing:s.binding(\.playing),muted:s.binding(\.muted),speed:s.speed) {
                            if s.continuous && s.position + 1 < s.matches.videos.count {
                                s.move(1); s.playing = true; s.update()
                            }
                        }
                    }
                }
                Rule()
                ContactSheet(studio:s,kind:a.kind,film:true).frame(height:80).background(Palette.side)
            }
        }
    }
}

struct ReviewBar: View {
    @ObservedObject var s: Studio
    var body: some View {
        HStack(spacing:4) {
            Glyph("arrow.uturn.backward","撤销标记  ⌘Z") { s.undo() }.disabled(s.undoMarks.isEmpty)
            Rule(vertical:true).frame(height:18).padding(.horizontal,3)
            Glyph("chevron.left","上一个  ←") { s.move(-1) }.disabled(s.position < 1)
            if !s.viewing {
                Button { s.view() } label: { Text(s.selection.count > 1 ? "已选 \(s.selection.count)" : "预览").lineLimit(1) }
                    .buttonStyle(ActionStyle(fill:Palette.lifted,height:27,horizontal:9)).help("空格 / 回车")
            }
            Glyph("chevron.right","下一个  →") { s.move(1) }.disabled(s.position+1 >= s.matches[s.active].count)
            Spacer(minLength:2)
            markButton("保留","flag.fill","A",.pick,Palette.green)
            markButton("待删","xmark","S",.reject,Palette.red)
            markButton("清除","circle","D",.neutral,Palette.muted)
            Rule(vertical:true).frame(height:18).padding(.horizontal,6)
            HStack(spacing:0) {
                ForEach(1...5,id:\.self) { i in
                    let on = i <= s.currentEntry.mark.stars
                    Button { s.stars(i == s.currentEntry.mark.stars ? 0 : i) } label: {
                        Image(systemName:on ? "star.fill" : "star").font(.system(size:13)).frame(width:17)
                    }.buttonStyle(ActionStyle(ink:on ? Palette.gold : Palette.muted,horizontal:1)).help("\(i) 星")
                }
            }
            Spacer(minLength:2)
            if !s.viewing && !s.inspector {
                Image(systemName:"square.grid.3x3").foregroundStyle(Palette.muted)
                Slider(value:s.binding(\.targetSize),in:144...362).controlSize(.small).frame(minWidth:45,idealWidth:78,maxWidth:96)
            }
            Button { s.shelf(.rejected) } label: {
                HStack(spacing:5) { Image(systemName:"trash"); Text(String(s.tally.rejected)).monospacedDigit() }
            }.buttonStyle(ActionStyle(fill:s.tally.rejected > 0 ? Palette.red.opacity(0.11) : .clear,ink:s.tally.rejected > 0 ? Palette.red : Palette.muted))
                .help("复核所有待删除素材")
        }.padding(.horizontal,11).frame(height:51).background(Palette.side)
    }
    func markButton(_ name:String,_ symbol:String,_ key:String,_ value:Flag,_ color:Color) -> some View {
        let active = s.currentEntry.mark.flag == value && value != .neutral
        return Button { s.flag(value) } label: {
            HStack(spacing:5) {
                Image(systemName:symbol).font(.system(size:11,weight:.bold))
                Text(name)
                if !s.inspector { Shortcut(key) }
            }
        }.buttonStyle(ActionStyle(fill:active ? color.opacity(0.19) : Color.white.opacity(0.045),ink:color,height:31,horizontal:9)).disabled(s.selection.isEmpty)
    }
}
struct Inspector: View {
    @ObservedObject var s: Studio
    private func field(_ label:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.system(size:11)).foregroundStyle(Palette.muted)
            Text(value).font(.system(size:12.5,weight:.medium)).textSelection(.enabled).lineLimit(4).fixedSize(horizontal:false,vertical:true)
        }
    }
    var body: some View {
        ScrollView {
            if let a = s.current {
                let e = s.currentEntry
                VStack(alignment:.leading,spacing:15) {
                    HStack {
                        Text("素材信息").font(.system(size:14,weight:.semibold))
                        Spacer()
                        Glyph("folder","在访达中显示") { s.reveal(a) }
                    }
                    if !s.viewing { Thumb(asset:a).frame(height:132).clipShape(RoundedRectangle(cornerRadius:6)) }
                    ForEach(a.files,id:\.url) { file in
                        field(bytes(file.bytes),file.url.lastPathComponent)
                    }
                    Rule()
                    let date = e.info?.captureDate ?? a.date
                    field(e.info?.captureDate != nil ? "拍摄时间" : "文件修改时间",date.formatted(date:.numeric,time:.standard))
                    if let info = e.info {
                        if info.width > 0 { field("尺寸","\(info.width) × \(info.height)") }
                        if let camera = info.camera { field("相机",camera) }
                        if let lens = info.lens { field("镜头",lens) }
                        if let exposure = info.exposure { field("拍摄参数",exposure) }
                    }
                    if e.score >= 0 {
                        Rule()
                        HStack {
                            Text("AI 评分").font(.system(size:13,weight:.semibold))
                            Spacer()
                            Text("\(e.score) / 100").mono(13).foregroundStyle(Palette.gold)
                        }
                        if let v = e.analysis { field("本机分析  ·  \(v.score) 分",v.reasons.joined(separator:"  ·  ")) }
                        if let advice = e.advice { field(advice.provider,advice.reason) }
                        if let i = s.groupIndex[a.id] { field("相似照片","第 \(i+1) 组，共 \(s.groups[i].ids.count) 张") }
                        let names = s.people.filter { $0.members.contains(a.id) }.map { s.personName($0.id) }
                        if !names.isEmpty { field("画面中人物",names.joined(separator:"、")) }
                    }
                    if a.kind == .photo {
                        Button("外部模型评分…") { s.show(.external) }.buttonStyle(ActionStyle(fill:Palette.lifted))
                    }
                    field("所在目录",a.url.deletingLastPathComponent().path)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
            }
        }.background(Palette.side)
    }
}
