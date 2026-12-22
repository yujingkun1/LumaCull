import SwiftUI
import AppKit

@MainActor
enum CopyFolder {
    static func choose(prompt:String, initial:URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = "选择或新建目标文件夹。保留原始文件名与子目录，不覆盖已有文件。"
        if let initial { panel.directoryURL = initial }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct PickCopySheet: View {
    @ObservedObject var s:Studio
    @ViewState private var snapshot:PickCopyPlan?
    @ViewState private var destination:URL?
    @ViewState private var error = ""

    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            if let plan = snapshot {
                Picker("复制范围",selection:Binding(get:{ plan.filtered },set:{ refresh($0) })) {
                    Text("全部已保留  ·  \(plan.total)").tag(false)
                    Text("当前筛选内  ·  \(plan.visible)").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                HStack(spacing:14) {
                    Label("\(plan.photos) 张照片",systemImage:"photo")
                    Label("\(plan.videos) 段视频",systemImage:"video")
                    Spacer()
                    Text("\(plan.files) 个原文件  ·  \(bytes(plan.size))")
                        .fontWeight(.semibold).foregroundStyle(Palette.gold)
                }.font(.system(size:12.5)).monospacedDigit()
                if !plan.items.isEmpty {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:9) {
                            ForEach(plan.items) { asset in
                                HStack(spacing:10) {
                                    Thumb(asset:asset).frame(width:48,height:36).clipShape(RoundedRectangle(cornerRadius:4))
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(asset.files.map(\.url.lastPathComponent).joined(separator:"  +  "))
                                            .lineLimit(1).truncationMode(.middle)
                                        Text(asset.url.deletingLastPathComponent().path)
                                            .font(.caption).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.head)
                                    }
                                    Spacer()
                                    Text(bytes(asset.bytes)).mono()
                                }.font(.system(size:12))
                            }
                        }.padding(10)
                    }.frame(height:min(147,CGFloat(plan.items.count)*45+12)).onPanel(Palette.base)
                } else {
                    Text("这个范围内没有已保留的素材。").foregroundStyle(Palette.muted)
                }
                Text((plan.pairs == 0 ? "" : "\(plan.pairs) 组 RAW 配对会一起复制。") + "保留原片和子目录，遇到同名文件跳过整组。")
                    .font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
                HStack(spacing:9) {
                    Image(systemName:"folder").foregroundStyle(Palette.gold)
                    Text(destination?.path ?? "选择目标文件夹").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(destination == nil ? Palette.muted : Palette.ink)
                        .help(destination?.path ?? "可在选择窗口新建文件夹")
                    Spacer()
                    Button(destination == nil ? "选择文件夹…" : "更改…") {
                        if let url = CopyFolder.choose(prompt:"选择文件夹",initial:destination) {
                            destination = url
                            error = ""
                        }
                    }.buttonStyle(ActionStyle(fill:Palette.lifted))
                }.padding(.horizontal,12).frame(height:47).onPanel(Palette.base)
                Toggle("为已评星的 RAW 副本生成星级 XMP（\(plan.ratings.count) 个）",isOn:s.binding(\.includeXMP))
                    .toggleStyle(.checkbox).font(.system(size:12)).disabled(plan.ratings.isEmpty)
                if !error.isEmpty { Text(error).font(.caption).foregroundStyle(Palette.red) }
                HStack {
                    Button("刷新名单") { refresh(plan.filtered) }.buttonStyle(ActionStyle(ink:Palette.muted,horizontal:0))
                    Spacer()
                    Button("取消") { s.dismiss() }.buttonStyle(ActionStyle(fill:Palette.lifted))
                    Button("复制 \(plan.items.count) 项") {
                        guard let destination else { return }
                        if let reason = s.confirmPickCopy(plan,to:destination) {
                            refresh(plan.filtered)
                            error = reason
                        }
                    }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base))
                        .disabled(destination == nil || plan.items.isEmpty || s.blocked)
                }
            }
        }.onAppear { refresh(false) }
    }

    private func refresh(_ filtered:Bool) {
        snapshot = s.pickCopyPlan(filtered:filtered)
        error = ""
    }
}
