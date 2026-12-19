import UIKit
import WebKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window:UIWindow?
    func application(_ application:UIApplication, didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        let root = UIWindow(frame:UIScreen.main.bounds)
        root.rootViewController = MobileController()
        root.makeKeyAndVisible()
        window = root
        return true
    }
}

/// Exposes only a write-only, bounded, temporary export. The page cannot ask for a native file path.
private final class SaveHandler:NSObject,WKScriptMessageHandlerWithReply {
    weak var controller:MobileController?
    private var output:FileHandle?
    private var file:URL?
    private var sharing = false
    private let limit = 512 * 1024 * 1024
    private var total = 0

    private func clear() {
        try? output?.close()
        output = nil
        if let file { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
        file = nil; total = 0
    }
    deinit { clear() }

    func userContentController(_ userContentController:WKUserContentController, didReceive message:WKScriptMessage,
                               replyHandler reply:@escaping (Any?,String?) -> Void) {
        guard let screen = controller, message.frameInfo.isMainFrame, message.webView?.url == screen.start,
              let packet = message.body as? [String:String], let op = packet["op"], let body = packet["body"],
              !sharing else { reply(nil,"暂时不能保存，请稍后再试");return }
        do {
            switch op {
            case "begin":
                clear()
                let ext = (body as NSString).pathExtension.lowercased()
                guard ["jpg","jpeg","json","zip","txt","csv"].contains(ext),body.utf8.count <= 240,
                      !body.hasPrefix("."), body == (body as NSString).lastPathComponent,
                      body.rangeOfCharacter(from:CharacterSet.controlCharacters.union(.init(charactersIn:"/\\"))) == nil else {
                    reply(nil,"文件名不可用");return
                }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Luma-"+UUID().uuidString,isDirectory:true)
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let url = folder.appendingPathComponent(body)
                file = url
                try Data().write(to:url,options:.withoutOverwriting)
                output = try FileHandle(forWritingTo:url)
                reply(true,nil)
            case "chunk":
                guard let output, body.utf8.count <= 360000, let bytes = Data(base64Encoded:body),
                      total + bytes.count <= limit else {
                    clear();reply(nil,"文件过大或内容无效，请分批导出");return
                }
                try output.write(contentsOf:bytes)
                total += bytes.count
                reply(true,nil)
            case "finish":
                guard let url = file, output != nil, total > 0 else { clear();reply(nil,"没有可保存的内容");return }
                try output?.close()
                output = nil
                #if targetEnvironment(simulator)
                if CommandLine.arguments.contains("--acceptance") {
                    guard try Data(contentsOf:url) == Data("LumaTest".utf8) else { clear();reply(nil,"Invalid test data");return }
                    clear(); reply(true,nil); return
                }
                #endif
                sharing = true
                let share = UIActivityViewController(activityItems:[url],applicationActivities:nil)
                if let pop = share.popoverPresentationController {
                    pop.sourceView = screen.view
                    pop.sourceRect = CGRect(x:screen.view.bounds.midX,y:screen.view.bounds.maxY-12,width:1,height:1)
                    pop.permittedArrowDirections = []
                }
                share.completionWithItemsHandler = { [weak self] _,success,_,error in
                    self?.sharing = false; self?.clear()
                    if let error { reply(nil,error.localizedDescription) }
                    else { reply(success,nil) }
                }
                screen.present(share,animated:true)
            case "abort": clear();reply(true,nil)
            default: reply(nil,"未知的保存请求")
            }
        } catch { clear(); reply(nil,"无法生成文件，请检查可用空间") }
    }
}

final class MobileController:UIViewController, WKNavigationDelegate, WKUIDelegate {
    let start = Bundle.main.url(forResource:"index",withExtension:"html",subdirectory:"web")
    private let handler = SaveHandler()
    private var site:WKWebView!
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red:0.08,green:0.085,blue:0.09,alpha:1)
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addScriptMessageHandler(handler,contentWorld:.page,name:"luma")
        handler.controller = self
        site = WKWebView(frame:.zero,configuration:config)
        site.navigationDelegate = self
        site.uiDelegate = self
        site.scrollView.contentInsetAdjustmentBehavior = .never
        site.scrollView.bounces = false
        site.isOpaque = false
        site.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(site)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            site.leadingAnchor.constraint(equalTo:safe.leadingAnchor),site.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            site.topAnchor.constraint(equalTo:safe.topAnchor),site.bottomAnchor.constraint(equalTo:safe.bottomAnchor)
        ])
        if let start { site.loadFileURL(start,allowingReadAccessTo:start.deletingLastPathComponent()) }
    }
    func webView(_ webView:WKWebView,decidePolicyFor navigationAction:WKNavigationAction,
                 decisionHandler:@escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url == start ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
        if let start { webView.loadFileURL(start,allowingReadAccessTo:start.deletingLastPathComponent()) }
    }
    #if targetEnvironment(simulator)
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        guard CommandLine.arguments.contains("--acceptance") else { return }
        let script = """
        if (window.lumaNative !== "ios" || window.LUMA_LOOKS.length !== 16 ||
            !document.querySelector("#homeHead")?.children.length || !document.querySelector("#nav")?.children.length) {
            throw Error("Missing UI");
        }
        return await window.lumaSave(new Blob(["LumaTest"]), "Test.txt");
        """
        webView.callAsyncJavaScript(script,arguments:[:],in:nil,in:.page) { value in
            switch value {
            case .success(let valid):
                if valid as? Bool == true {
                    try? Data("OK".utf8).write(to:URL.documentsDirectory.appendingPathComponent("QA.ok"))
                }
            case .failure(let err): print("Acceptance failure",err)
            }
        }
    }
    #endif
}
