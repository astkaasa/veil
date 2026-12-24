import Cocoa
import WebKit
import FlutterMacOS

class MainFlutterWindow: NSWindow, WKNavigationDelegate {
  private var page: WKWebView?
  private var site: Int?

  private func siteOf(_ url: URL?) -> Int? {
    guard let url = url, url.scheme == "https", url.user == nil, url.password == nil,
          (url.port ?? 443) == 443, let host = url.host?.lowercased() else { return nil }
    let name = "." + host
    if name.hasSuffix(".pornhub.com") { return 0 }
    if [".missav.ws", ".missav.ai", ".missav.com"].contains(where: { name.hasSuffix($0) }) { return 1 }
    return nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    let allowed = webView === page && action.targetFrame != nil &&
      (action.targetFrame?.isMainFrame == false || siteOf(action.request.url) == site)
    decisionHandler(allowed ? .allow : .cancel)
  }

  private func closePage() {
    page?.stopLoading()
    page?.navigationDelegate = nil
    page = nil
    site = nil
  }

  override func awakeFromNib() {
    let controller = FlutterViewController()
    let windowFrame = self.frame
    contentViewController = controller
    setFrame(windowFrame, display: true)
    RegisterGeneratedPlugins(registry: controller)
    let channel = FlutterMethodChannel(name: "veil/desktop", binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "openPage":
        guard let raw = call.arguments as? String, let url = URL(string: raw),
              let site = self.siteOf(url) else {
          result(FlutterError(code: "url", message: "Unsupported site", details: nil))
          return
        }
        self.closePage()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 720), configuration: config)
        self.page = view
        self.site = site
        view.navigationDelegate = self
        view.load(URLRequest(url: url))
        result(nil)
      case "readPage":
        guard let script = call.arguments as? String, let view = self.page else { result(nil); return }
        view.evaluateJavaScript(script) { value, _ in result(value as? String) }
      case "closePage":
        self.closePage()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    super.awakeFromNib()
  }
}
