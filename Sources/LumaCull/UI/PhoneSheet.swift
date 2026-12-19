import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct PhoneSheet:View {
    @ObservedObject var s:Studio
    @ViewState private var proposal:PhoneSelection?
    @ViewState private var reading = false
    @ViewState private var session:UUID?
    @ViewState private var revision = 0
    @ViewState private var options = PhoneAddress.choices()
    @ViewState private var address = ""
    @ViewState private var host:PhoneHost?
    @ViewState private var link = ""
    @ViewState private var issue = ""
    @ViewState private var copied = false
    @ViewState private var deadline:Date?
    @ViewState private var timer:Task<Void,Never>?
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("把手机和电脑连到同一个可信 Wi-Fi。打开入口后，用手机相机扫码，直接在手机上选片、调色和导出。")
                .fixedSize(horizontal:false,vertical:true).lineSpacing(4)
            if host == nil {
                HStack {
                    if options.isEmpty {
                        Text("没有找到局域网，请连接 Wi-Fi 或网线。").foregroundStyle(Palette.muted)
                    } else {
                        Picker("本机地址",selection:$address) {
                            ForEach(options) { option in Text("\(option.ip)   ·   \(option.device)").tag(option.ip) }
                        }.frame(maxWidth:265)
                    }
                    Glyph("arrow.clockwise","刷新网络") { refresh() }
                    Spacer()
                    Button("开启手机入口") { begin() }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base))
                        .disabled(address.isEmpty)
                }
            } else if link.isEmpty {
                ProgressView("正在准备二维码…").controlSize(.small)
            } else {
                HStack(spacing:19) {
                    if let image = Self.code(link) {
                        Image(decorative:image,scale:1).resizable().interpolation(.none).frame(width:166,height:166)
                            .padding(17).background(.white,in:RoundedRectangle(cornerRadius:14))
                            .accessibilityLabel("手机选片二维码")
                    }
                    VStack(alignment:.leading,spacing:10) {
                        Text("手机浏览器打开").font(.headline)
                        Text(link).mono(11).lineLimit(4).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        Button(copied ? "地址已复制" : "复制地址") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link,forType:.string)
                            copied = true
                        }.buttonStyle(ActionStyle(fill:Palette.lifted))
                        if let deadline {
                            Text("将在 \(deadline.formatted(date:.omitted,time:.shortened)) 停止")
                                .font(.caption).foregroundStyle(Palette.muted)
                        }
                        Button("停止入口") { stop() }.buttonStyle(ActionStyle(ink:Palette.red,horizontal:0))
                    }
                }
            }
            if s.root != nil {
                Rule()
                if let plan = proposal {
                    VStack(alignment:.leading,spacing:8) {
                        Text("将更新 \(plan.changes.count) 条素材 · 新增保留 \(plan.picks) · 提高星级 \(plan.ranked)").font(.headline)
                        Text("匹配 \(plan.matches) 条，跳过 \(plan.skipped) 项。跳过同名同大小的多份文件、未匹配、标记冲突与待删素材。可用 ⌘ Z 撤销。")
                            .font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal:false,vertical:true)
                        HStack {
                            Button("取消") { proposal = nil }.buttonStyle(ActionStyle(fill:Palette.lifted))
                            Spacer()
                            Button("确认导入") {
                                guard session == s.session,revision == s.marksVersion,!s.blocked else {
                                    proposal = nil; issue = "选片结果已变动，请重新载入手机清单";return
                                }
                                let previous = s.setMarks(plan.changes)
                                s.undoMarks.append(previous); s.redoMarks.removeAll()
                                if s.undoMarks.count > 150 { s.undoMarks.removeFirst() }
                                s.dismiss()
                                s.toast("已导入 \(previous.count) 条选片记录，⌘ Z 可撤销")
                            }.buttonStyle(ActionStyle(fill:Palette.gold,ink:Palette.base)).disabled(plan.changes.isEmpty)
                        }
                    }
                } else {
                    HStack {
                        Button("导入手机选片清单…") { loadSelection() }
                            .buttonStyle(ActionStyle(fill:Palette.lifted)).disabled(reading)
                        if reading { ProgressView().controlSize(.small) }
                        Spacer()
                        Text("仅带回保留与更高的星级").font(.caption).foregroundStyle(Palette.muted)
                    }
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(Palette.red).font(.caption).lineLimit(4) }
            Rule()
            Text("仅通过局域网 HTTP 提供手机界面，照片和预设留在各自设备。入口 30 分钟后自动停止，关闭本窗口也会停止。请先完成导出再刷新手机页面。")
                .font(.system(size:12)).lineSpacing(4).foregroundStyle(Palette.muted)
        }.onAppear { refresh() }.onDisappear { stop() }
    }
    private func loadSelection() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowedContentTypes = [.plainText]
        picker.prompt = "复核手机清单"
        guard picker.runModal() == .OK,let url = picker.url else { return }
        reading = true; issue = ""; session = s.session; revision = s.marksVersion
        let assets = s.assets, entries = s.entries
        Task { @MainActor in
            do {
                proposal = try await Task.detached(priority:.userInitiated) {
                    try PhoneSelection(PhoneSelection.read(url),assets:assets,entries:entries)
                }.value
            } catch { issue = error.localizedDescription }
            reading = false
        }
    }
    private func refresh() {
        options = PhoneAddress.choices()
        address = options.first?.ip ?? ""
        issue = ""
    }
    private func stop() {
        timer?.cancel(); timer = nil
        host?.stop()
        host = nil; deadline = nil
        link = ""; copied = false
    }
    private func begin() {
        guard options.contains(where:{ $0.ip == address }) else { return }
        stop()
        issue = ""
        do {
            let server = try PhoneHost(ip:address)
            host = server
            server.start { [weak server] state in
                Task { @MainActor in
                    guard let server, host === server else { return }
                    switch state {
                    case .success(let url): link = url
                    case .failure(let error):
                        stop(); issue = "开启失败，请检查本地网络权限或端口 49382 是否已占用。\(error.localizedDescription)"
                    }
                }
            }
            deadline = Date().addingTimeInterval(1800)
            timer = Task { @MainActor in
                try? await Task.sleep(for:.seconds(1800))
                if !Task.isCancelled { stop(); issue = "本次入口已过期，可重新开启。" }
            }
        } catch { issue = error.localizedDescription }
    }
    nonisolated static func code(_ text:String) -> CGImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(text.utf8); code.correctionLevel = "M"
        guard let output = code.outputImage else { return nil }
        return CIContext().createCGImage(output,from:output.extent)
    }
}
