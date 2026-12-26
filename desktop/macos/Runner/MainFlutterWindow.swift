import Cocoa
import WebKit
import FlutterMacOS

class MainFlutterWindow: NSWindow, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
  private var panel: NSWindow?
  private var visibleSite: Int?
  private var finish: FlutterResult?

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window === panel else { return }
    (window.contentView as? WKWebView)?.stopLoading()
    panel = nil
    visibleSite = nil
    finish?(nil)
    finish = nil
  }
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
    let target = webView === page ? site : (webView === panel?.contentView ? visibleSite : nil)
    let url = action.request.url
    let challenge = url?.scheme == "https" && url?.host == "challenges.cloudflare.com" &&
      url?.user == nil && url?.password == nil && (url?.port ?? 443) == 443
    let allowed = target != nil && action.targetFrame != nil &&
      (action.targetFrame?.isMainFrame == false || siteOf(url) == target || challenge)
    decisionHandler(allowed ? .allow : .cancel)
  }

  @available(macOS 12.0, *)
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
               initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
               decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }

  private func closePage() {
    page?.stopLoading()
    page?.navigationDelegate = nil
    page?.removeFromSuperview()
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
      guard let self = self else {
        result(FlutterError(code: "window_closed", message: "Window unavailable", details: nil))
        return
      }
      switch call.method {
      case "mediaCookies":
        guard let raw = call.arguments as? String, let url = URL(string: raw),
              url.scheme == "https", let host = url.host?.lowercased() else { result(nil); return }
        // WebKit provides no storage error argument. Treat a missing callback
        // separately from a successful empty list and ignore late replies.
        var reply: FlutterResult? = result
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
          reply?(FlutterError(code: "cookie_timeout", message: "Cookie store timeout", details: nil))
          reply = nil
        }
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
          guard let respond = reply else { return }
          reply = nil
          let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "/"
          let matching = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let scoped = domain.hasPrefix(".")
              ? host == String(domain.dropFirst()) || host.hasSuffix(domain)
              : host == domain
            let prefix = cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"
            return scoped && (cookie.expiresDate ?? .distantFuture) > Date()
              && (path == cookie.path || path.hasPrefix(prefix))
          }.sorted { $0.path.count > $1.path.count }
          respond(HTTPCookie.requestHeaderFields(with: matching)["Cookie"])
        }
      case "showSite":
        guard self.panel == nil, let args = call.arguments as? [String], args.count == 2,
              let url = URL(string: args[0]), let site = self.siteOf(url) else {
          result(FlutterError(code: "site", message: "Invalid or busy", details: nil))
          return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = WKWebView(frame: window.contentView!.bounds, configuration: WKWebViewConfiguration())
        self.panel = window
        self.visibleSite = site
        self.finish = result
        window.contentView = view
        window.title = args[1]
        window.delegate = self
        view.uiDelegate = self
        view.navigationDelegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        view.load(URLRequest(url: url))
      case "readSite":
        guard let script = call.arguments as? String, let view = self.panel?.contentView as? WKWebView else {
          result(nil)
          return
        }
        view.evaluateJavaScript(script) { value, _ in result(value as? String) }
      case "clearSite":
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                modifiedSince: .distantPast) { result(nil) }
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
        view.setFrameOrigin(NSPoint(x: -1200, y: 0))
        self.contentView?.addSubview(view, positioned: .below, relativeTo: nil)
        self.page = view
        self.site = site
        view.uiDelegate = self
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
