import AppKit
import OSLog
import WebKit

private let log = Logger(subsystem: "com.bddicken.parallax", category: "x-live-studio")

/// X's Live Studio in a Parallax window. X's Livestream API is
/// approval-only, so to start and end an X broadcast Parallax clicks through
/// Live Studio for you (see `XLiveStudioScript`); if that fails, you finish
/// here by hand. Shares cookies with the X Chat window, so signing in to X in
/// either one signs in both.
final class XLiveStudio: NSObject {
    // x.com/i/live-studio only frames this page, which scripts can't reach into.
    static let home = URL(string: "https://studio.x.com/live")!
    private static let subtitle = "Where your X broadcast starts"

    private var window: NSWindow?
    private var webView: WKWebView?
    private var popups: [WKWebView: NSWindow] = [:]
    /// The load of Live Studio that hasn't brought up its page yet.
    private var pendingLoad: WKNavigation?
    /// When Live Studio was last loaded for a script that hasn't run yet.
    private var preparedAt: ContinuousClock.Instant?
    /// The page of the broadcast Go Live started (studio.x.com/live/<id>),
    /// which is where it's ended.
    private var livePage: URL?

    /// Shows the window, loading Live Studio unless it's already open.
    func show() {
        let webView = webView ?? makeWebView()
        let window = window ?? makeWindow(webView)
        if webView.url == nil { loadHome(webView) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Loads Live Studio ahead of `goLive`, while the stream starts up, so
    /// it's ready by the time X has video.
    func prepare() {
        let webView = webView ?? makeWebView()
        let window = window ?? makeWindow(webView)
        window.makeKeyAndOrderFront(nil)
        window.subtitle = "Getting ready to start your X broadcast…"
        loadHome(webView)
        preparedAt = .now
    }

    /// Starts an X broadcast from your source with `title` and the JPEG
    /// `thumbnail`, showing how it went under the window title. Returns what
    /// went wrong, if anything. A `dryRun` does everything but click Go Live.
    func goLive(title: String, thumbnail: Data?, thumbnailProblem: String?, dryRun: Bool = false) async -> String? {
        let webView = webView ?? makeWebView()
        let window = window ?? makeWindow(webView)
        window.makeKeyAndOrderFront(nil)
        window.subtitle = "Starting your X broadcast…"
        // Use the page `prepare` loaded, if it's still as it came up.
        let prepared = preparedAt.map { $0.duration(to: .now) < .seconds(60) } ?? false
        preparedAt = nil
        livePage = nil
        let arguments: [String: Any] = ["title": title, "thumbnail": thumbnail?.base64EncodedString() ?? "", "dryRun": dryRun]
        if !prepared { loadHome(webView) }
        var (problem, clickedAnything, _) = await run(XLiveStudioScript.goLive, arguments, in: webView)
        // Live Studio sometimes comes up blank. Nothing was clicked, so it's
        // safe to reload and start over once.
        if problem != nil, !clickedAnything, isOnLiveStudio(webView) {
            log.notice("nothing clicked; reloading Live Studio and trying again")
            loadHome(webView)
            (problem, _, _) = await run(XLiveStudioScript.goLive, arguments, in: webView)
        }
        log.notice("\(dryRun ? "dry run" : "go live", privacy: .public) at \(webView.url?.absoluteString ?? "-", privacy: .public): \(problem ?? "ok", privacy: .public)")
        if !isOnLiveStudio(webView) {
            window.subtitle = "Sign in to X here, then start your broadcast from Live Studio."
            return "You're not signed in to X in the X Live Studio window."
        } else if let problem {
            window.subtitle = "\(problem) Finish here by hand."
            return problem
        } else if dryRun {
            window.subtitle = "Dry run: everything but Go Live is done."
        } else {
            window.subtitle = ["Clicked Go Live.", thumbnailProblem].compactMap(\.self).joined(separator: " ")
            Task { [weak self, weak webView] in
                // X moves the window to the new broadcast's own page.
                for _ in 0..<300 where self?.livePage == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                    self?.livePage = webView.flatMap { self?.broadcastPage($0) }
                }
                log.notice("live at \(self?.livePage?.absoluteString ?? "no page of its own", privacy: .public)")
            }
            Task { [weak webView] in
                try? await Task.sleep(for: .seconds(15))
                let requests = try? await webView?.callAsyncJavaScript(XLiveStudioScript.requestsSinceGoLive, contentWorld: .page)
                for request in requests as? [String] ?? [] { log.notice("after Go Live: \(request, privacy: .public)") }
            }
        }
        return nil
    }

    /// Ends the X broadcast in Live Studio, showing how it went under the
    /// window title. Returns what went wrong, if anything.
    ///
    /// The window may have been anywhere since Go Live, so this goes to the
    /// broadcast's own page instead of counting on it. A `dryRun` goes
    /// there and finds End livestream without clicking it.
    func endBroadcast(dryRun: Bool = false) async -> String? {
        let webView = webView ?? makeWebView()
        let window = window ?? makeWindow(webView)
        window.makeKeyAndOrderFront(nil)
        window.subtitle = "Ending your X broadcast…"
        preparedAt = nil
        var problem: String? = "Couldn't find the End livestream button in Live Studio."
        // False once an attempt clicked something or got through: nothing more to try.
        var looking = true
        func tryEnd(seconds: Int) async {
            let (result, clickedAnything, _) = await run(XLiveStudioScript.endBroadcast, ["seconds": seconds, "dryRun": dryRun], in: webView)
            problem = result
            // A dry run's only step is finding the button.
            looking = result != nil && !clickedAnything
        }
        // End livestream is on the broadcast's own page.
        if let page = broadcastPage(webView), livePage == nil || page.path() == livePage?.path() {
            await tryEnd(seconds: 5)
        }
        if looking, let livePage {
            pendingLoad = webView.load(URLRequest(url: livePage))
            await tryEnd(seconds: 15)
        }
        // Not there either, or Parallax has restarted since Go Live: find
        // the broadcast under Live Now in Live Studio's list.
        if looking {
            loadHome(webView)
            let found = await run(XLiveStudioScript.findBroadcast, ["section": "live now", "seconds": 20], in: webView)
            if let page = (found.result["href"] as? String).flatMap(URL.init(string:)), page.host() == Self.home.host() {
                pendingLoad = webView.load(URLRequest(url: page))
                await tryEnd(seconds: 15)
            } else if found.problem == nil {
                problem = "Live Studio shows no livestream as live. X may have ended it already."
            }
        }
        if problem == nil, !dryRun { livePage = nil }
        log.notice("end at \(webView.url?.absoluteString ?? "-", privacy: .public): \(problem ?? "ok", privacy: .public)")
        if !isOnLiveStudio(webView) {
            window.subtitle = "Sign in to X here, then end your broadcast from Live Studio."
            return "You're not signed in to X in the X Live Studio window."
        } else if let problem {
            window.subtitle = "\(problem) End it here by hand."
            return problem
        }
        window.subtitle = dryRun ? "Dry run: found End livestream." : "Ended your X broadcast."
        return nil
    }

    #if DEBUG
    /// Logs what's on a Live Studio page, to map one that isn't automated yet.
    func inspect(_ url: URL) async {
        let webView = webView ?? makeWebView()
        (window ?? makeWindow(webView)).makeKeyAndOrderFront(nil)
        pendingLoad = webView.load(URLRequest(url: url))
        _ = await run(XLiveStudioScript.inspect, ["seconds": 10], in: webView)
        // On the list, also find the newest past broadcast the way End finds the live one.
        if webView.url?.path() == Self.home.path() {
            _ = await run(XLiveStudioScript.findBroadcast, ["section": "past", "seconds": 5], in: webView)
        }
        log.notice("inspected \(webView.url?.absoluteString ?? "-", privacy: .public)")
    }
    #endif

    /// The broadcast page the window is on (studio.x.com/live/<id>), if any.
    private func broadcastPage(_ webView: WKWebView) -> URL? {
        guard isOnLiveStudio(webView), let url = webView.url else { return nil }
        let parts = url.path().split(separator: "/")
        return parts.count == 2 && parts[1] != "sources" ? url : nil
    }

    private func isOnLiveStudio(_ webView: WKWebView) -> Bool {
        guard let url = webView.url else { return false }
        return url.host() == Self.home.host() && url.path().hasPrefix(Self.home.path())
    }

    private func loadHome(_ webView: WKWebView) {
        pendingLoad = webView.load(URLRequest(url: Self.home))
    }

    /// Runs `script` once the page from the last `loadHome` is up. It needn't
    /// have finished loading: the script waits for what it needs.
    /// `clickedAnything` is false only when the script ran and found nothing
    /// to click; after an exception it's unknown, so it's true.
    /// `result` is everything the script returned.
    private func run(_ script: String, _ arguments: [String: Any], in webView: WKWebView) async
        -> (problem: String?, clickedAnything: Bool, result: [String: Any]) {
        let start = ContinuousClock.now
        for _ in 0..<600 where pendingLoad != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        log.notice("page up after \(start.duration(to: .now), privacy: .public)")
        do {
            let result = try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page) as? [String: Any]
            let steps = result?["steps"] as? [String] ?? []
            for step in steps { log.notice("step: \(step, privacy: .public)") }
            for control in result?["controls"] as? [String] ?? [] { log.notice("control: \(control, privacy: .public)") }
            log.notice("script done after \(start.duration(to: .now), privacy: .public)")
            return (result?["problem"] as? String, !steps.isEmpty, result ?? [:])
        } catch {
            let info = (error as NSError).userInfo
            log.error("script threw: \(String(describing: info), privacy: .public)")
            return ("Live Studio script failed: \(info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)", true, [:])
        }
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // Identify as Safari, which X supports; a bare WKWebView names no browser.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        // WebKit otherwise pauses pages you can't see, and Live Studio stays
        // blank while you're in another app.
        config.preferences.inactiveSchedulingPolicy = .none
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        #if DEBUG
        webView.isInspectable = true
        #endif
        self.webView = webView
        return webView
    }

    private func makeWindow(_ webView: WKWebView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "X Live Studio"
        window.subtitle = Self.subtitle
        window.contentView = webView
        // Closing only hides it, so it reopens where you left it.
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("XLiveStudio")
        if window.frame.origin == .zero { window.center() }
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = navigationButtons()
        window.addTitlebarAccessoryViewController(accessory)
        self.window = window
        return window
    }

    private func navigationButtons() -> NSView {
        let buttons: [(String, String, Selector)] = [
            ("chevron.backward", "Back", #selector(goBack)),
            ("chevron.forward", "Forward", #selector(goForward)),
            ("arrow.clockwise", "Reload", #selector(reload)),
            ("house", "Live Studio", #selector(goHome)),
        ]
        let stack = NSStackView(views: buttons.map { symbol, help, action in
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help)!,
                                  target: self, action: action)
            button.bezelStyle = .accessoryBarAction
            button.isBordered = false
            button.toolTip = help
            return button
        })
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 10)
        return stack
    }

    @objc private func goBack() { webView?.goBack() }
    @objc private func goForward() { webView?.goForward() }
    @objc private func reload() { webView?.reload() }
    @objc private func goHome() {
        window?.subtitle = Self.subtitle
        webView?.load(URLRequest(url: Self.home))
    }
}

extension XLiveStudio: WKUIDelegate {
    /// Links that open a new window (e.g. a sign-in popup) get a small window of their own.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.uiDelegate = self
        let size = NSSize(width: windowFeatures.width?.doubleValue ?? 520, height: windowFeatures.height?.doubleValue ?? 680)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = popup
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        popups[popup] = window
        return popup
    }

    func webViewDidClose(_ webView: WKWebView) {
        popups.removeValue(forKey: webView)?.close()
    }
}

extension XLiveStudio: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === pendingLoad { pendingLoad = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if navigation === pendingLoad { pendingLoad = nil }
    }
}
