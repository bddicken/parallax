import AppKit
import OSLog
import ParallaxCore
import ParallaxRemote
import WebKit

private let log = Logger(subsystem: "com.bddicken.parallax", category: "linkedin-live-studio")

/// LinkedIn's Live Studio in a Parallax window. LinkedIn's live API is for
/// approved partners only, so Parallax does what you would on its pages (see
/// `LinkedInLiveStudioScript`): schedules the stream, gets its Stream URL
/// and Stream Key for the server, clicks Go live, and ends it. If a step
/// fails, you finish here by hand. Shares cookies with Parallax's other
/// browser windows, so you sign in to LinkedIn here once.
final class LinkedInLiveStudio: NSObject {
    static let home = URL(string: "https://www.linkedin.com/video/golive/manage/")!
    private static let scheduleForm = URL(string: "https://www.linkedin.com/video/golive/later/")!
    /// Where a stream's page moves once it's live. End stream is only there.
    private static let livePath = "/video/golive/now/streaming/"
    private static let subtitle = "Where your LinkedIn stream starts"
    private static let notSignedIn = "You're not signed in to LinkedIn in the LinkedIn Live Studio window."

    /// What a new stream's post says.
    struct Details {
        var title: String
        /// LinkedIn requires text; the title stands in for none.
        var post: String
        var thumbnail: Data?
        var region: String
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Ways to try `prepare` on LinkedIn's pages without publishing a
    /// stream or making it a key.
    enum DryRun {
        /// Find the stream coming up in the next two days, and stop short of Get URL.
        case upcomingStream
        /// Fill in the schedule form, and stop short of Schedule stream.
        case scheduleForm
    }

    private var window: NSWindow?
    private var webView: WKWebView?
    private var popups: [WKWebView: NSWindow] = [:]
    /// The page load that hasn't come up yet.
    private var pendingLoad: WKNavigation?
    /// The live page Go live moved to, to get back to if the window leaves it.
    private var livePage: URL?
    /// That stream's event page, which has its video, post and comments.
    private(set) var eventPage: URL?

    /// Shows the window, loading Manage streams unless something's open.
    func show() {
        let (webView, window) = open()
        if webView.url == nil { load(Self.home) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Returns where to send video for your LinkedIn stream: the one coming
    /// up in the next few hours, or else one it schedules from `details`
    /// for the next quarter hour. A `dryRun` returns nil.
    func prepare(_ details: Details, dryRun: DryRun? = nil) async throws -> LinkedInIngest? {
        let (_, window) = open()
        window.makeKeyAndOrderFront(nil)
        window.subtitle = "Getting your LinkedIn stream ready…"
        do {
            let ingest = try await findOrSchedule(details, dryRun: dryRun)
            window.subtitle = dryRun != nil ? "Dry run: everything but Schedule stream, Get URL and Go live is done."
                : "Got your stream's URL and key. Go live turns on once LinkedIn has your video."
            return ingest
        } catch {
            window.subtitle = "\(error.localizedDescription) Finish here by hand."
            throw error
        }
    }

    private func findOrSchedule(_ details: Details, dryRun: DryRun?) async throws -> LinkedInIngest? {
        // A dry run looks further ahead, to try tomorrow's stream today.
        var id = dryRun == .scheduleForm ? nil : try await findStream(titled: details.title, hoursAhead: dryRun == nil ? 3 : 48)
        if id == nil {
            guard !details.title.isEmpty else {
                throw Failure(errorDescription: "LinkedIn needs a title for the stream. Fill in Title in the Go Live window.")
            }
            let slot = LinkedInSchedule.nextSlot()
            load(Self.scheduleForm)
            try await run(LinkedInLiveStudioScript.schedule, [
                "title": String(details.title.prefix(75)), "text": details.post.isEmpty ? details.title : details.post,
                "thumbnail": details.thumbnail?.base64EncodedString() ?? "", "date": slot.date, "time": slot.time, "dryRun": dryRun != nil,
            ])
            if dryRun != nil { return nil }
            // LinkedIn goes to Manage streams once it has the stream. The new
            // one can take a few reloads to show up there.
            guard await waitForPage("/video/golive/manage", seconds: 30) else {
                throw Failure(errorDescription: "LinkedIn didn't say the stream was scheduled. Check Manage streams before trying again, so it isn't scheduled twice.")
            }
            for _ in 0..<5 where id == nil {
                try? await Task.sleep(for: .seconds(2))
                id = try await findStream(titled: details.title, hoursAhead: 3)
            }
            guard id != nil else {
                throw Failure(errorDescription: "The stream was scheduled, but it isn't in Manage streams yet. Click Prepare to go live there.")
            }
        }
        guard let id else { return nil }
        livePage = nil
        load(Self.settings(of: id))
        let result = try await run(LinkedInLiveStudioScript.getIngest, ["region": details.region, "dryRun": dryRun != nil])
        guard let url = result["url"] as? String, let key = result["key"] as? String, !url.isEmpty, !key.isEmpty else {
            if dryRun != nil { return nil }
            throw Failure(errorDescription: "LinkedIn didn't give a stream URL and key.")
        }
        return LinkedInIngest(rtmpURL: url, streamKey: key)
    }

    /// The id of the upcoming stream to use, from a fresh Manage streams.
    private func findStream(titled title: String, hoursAhead: Int) async throws -> String? {
        load(Self.home)
        let result = try await run(LinkedInLiveStudioScript.findStream, ["title": title, "hoursAhead": hoursAhead])
        if let stream = result["stream"] as? [String: Any] {
            eventPage = (stream["eventID"] as? String).flatMap { URL(string: "https://www.linkedin.com/events/\($0)/") }
            return stream["id"] as? String
        }
        // Without ids in the page, the script clicked through to the stream's settings.
        guard result["clickedPrepare"] as? Bool == true, await waitForPage("/video/golive/prepare/", seconds: 15) else { return nil }
        return webView?.url?.path().split(separator: ":").last.map { $0.trimmingCharacters(in: ["/"]) }
    }

    /// Clicks Go live on the stream `prepare` left open, once LinkedIn has
    /// video (so call it after the server starts sending). Returns what went
    /// wrong, if anything. A `dryRun` only looks for the button.
    func goLive(dryRun: Bool = false) async -> String? {
        let (_, window) = open()
        window.makeKeyAndOrderFront(nil)
        guard isOn("/video/golive/prepare/") else {
            window.subtitle = "Open your stream from Manage streams, then click Go live."
            return "The LinkedIn Live Studio window isn't on your stream's page."
        }
        window.subtitle = "Waiting for LinkedIn to get your video…"
        do {
            // LinkedIn's preview lasts 10 minutes; video should show well within two.
            let result = try await run(LinkedInLiveStudioScript.goLive, ["dryRun": dryRun, "seconds": 120])
            livePage = (result["live"] as? String).flatMap { URL(string: $0) }
            window.subtitle = dryRun ? "Dry run: found Go live." : "You're live on LinkedIn."
            return nil
        } catch {
            window.subtitle = "\(error.localizedDescription) Finish here by hand."
            return error.localizedDescription
        }
    }

    /// Ends the stream on its live page: End stream, then Yes. Returns
    /// what went wrong, if anything.
    ///
    /// The window may have been anywhere since Go live, so this goes to the
    /// stream's live page instead of counting on it: the page Go live moved
    /// to, or failing that the one behind Return to live in Manage streams.
    ///
    /// A `dryRun` goes to the page and finds End stream without clicking it.
    func endLive(dryRun: Bool = false) async -> String? {
        let (webView, window) = open()
        window.makeKeyAndOrderFront(nil)
        window.subtitle = "Ending your LinkedIn stream…"
        /// Whether the page it's on was one to end the stream on.
        func tryEnd(seconds: Int, trustEnded: Bool) async throws -> Bool {
            let result = try await run(LinkedInLiveStudioScript.endLive, ["seconds": seconds, "trustEnded": trustEnded, "dryRun": dryRun])
            return result["missing"] as? Bool != true
        }
        do {
            var ended = false
            // Still on the live page, as far as Parallax can tell?
            if isOn(Self.livePath), livePage == nil || webView.url?.path() == livePage?.path() {
                ended = try await tryEnd(seconds: 5, trustEnded: livePage != nil)
            }
            if !ended, let livePage {
                load(livePage)
                ended = try await tryEnd(seconds: 20, trustEnded: true)
            }
            // Not there either, or Parallax has restarted since Go live.
            if !ended {
                load(Self.home)
                try await run(LinkedInLiveStudioScript.returnToLive, [:])
                ended = try await tryEnd(seconds: 20, trustEnded: true)
            }
            guard ended else { throw Failure(errorDescription: "Couldn't find the End stream button on LinkedIn.") }
            if !dryRun { livePage = nil }
            window.subtitle = dryRun ? "Dry run: found the stream's live page." : "Ended your LinkedIn stream."
            return nil
        } catch {
            window.subtitle = "\(error.localizedDescription) End it here by hand."
            return error.localizedDescription
        }
    }

    #if DEBUG
    /// Logs what's on a Live Studio page, to map one that isn't automated yet.
    func inspect(_ url: URL) async {
        let (_, window) = open()
        window.makeKeyAndOrderFront(nil)
        load(url)
        _ = try? await run(LinkedInLiveStudioScript.inspect, ["seconds": 8])
    }
    #endif

    private static func settings(of streamID: String) -> URL {
        URL(string: "https://www.linkedin.com/video/golive/prepare/urn:li:fsd_scheduledLiveVideo:\(streamID)/")!
    }

    /// Whether the window is on a Live Studio page whose path starts with `path`.
    private func isOn(_ path: String) -> Bool {
        guard let url = webView?.url, let host = url.host() else { return false }
        return (host == "linkedin.com" || host.hasSuffix(".linkedin.com")) && url.path().hasPrefix(path)
    }

    /// Waits for LinkedIn to move to a page under `path` on its own.
    private func waitForPage(_ path: String, seconds: Int) async -> Bool {
        for _ in 0..<seconds * 10 where !isOn(path) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isOn(path)
    }

    private func load(_ url: URL) {
        pendingLoad = webView?.load(URLRequest(url: url))
    }

    /// Runs `script` once the page from the last `load` is up (it needn't
    /// have finished loading: the script waits for what it needs), logging
    /// what it did. Throws what went wrong.
    @discardableResult
    private func run(_ script: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        guard let webView else { throw Failure(errorDescription: "The LinkedIn Live Studio window isn't open.") }
        let start = ContinuousClock.now
        for _ in 0..<600 where pendingLoad != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // LinkedIn sends you to its sign-in page from any Live Studio page.
        guard isOn("/video/golive/") else {
            log.notice("not on Live Studio: \(webView.url?.absoluteString ?? "-", privacy: .public)")
            throw Failure(errorDescription: Self.notSignedIn)
        }
        let result: [String: Any]
        do {
            result = try await webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page) as? [String: Any] ?? [:]
        } catch {
            let info = (error as NSError).userInfo
            log.error("script threw: \(String(describing: info), privacy: .public)")
            throw Failure(errorDescription: "LinkedIn script failed: \(info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)")
        }
        for step in result["steps"] as? [String] ?? [] { log.notice("step: \(step, privacy: .public)") }
        for control in result["controls"] as? [String] ?? [] { log.notice("control: \(control, privacy: .public)") }
        log.notice("script done after \(start.duration(to: .now), privacy: .public) at \(webView.url?.absoluteString ?? "-", privacy: .public)")
        if let problem = result["problem"] as? String {
            log.error("problem: \(problem, privacy: .public)")
            throw Failure(errorDescription: problem)
        }
        return result
    }

    private func open() -> (WKWebView, NSWindow) {
        let webView = webView ?? makeWebView()
        return (webView, window ?? makeWindow(webView))
    }

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // Identify as Safari; a bare WKWebView names no browser.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        // WebKit otherwise pauses pages you can't see, and the scripts' waits with them.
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
        window.title = "LinkedIn Live Studio"
        window.subtitle = Self.subtitle
        window.contentView = webView
        // Closing only hides it, so it reopens where you left it.
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("LinkedInLiveStudio")
        if window.frame.origin == .zero { window.center() }
        let buttons: [(String, String, Selector)] = [
            ("chevron.backward", "Back", #selector(goBack)),
            ("arrow.clockwise", "Reload", #selector(reload)),
            ("house", "Manage streams", #selector(goHome)),
        ]
        let stack = NSStackView(views: buttons.map { symbol, help, action in
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help)!, target: self, action: action)
            button.bezelStyle = .accessoryBarAction
            button.isBordered = false
            button.toolTip = help
            return button
        })
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 10)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = stack
        window.addTitlebarAccessoryViewController(accessory)
        self.window = window
        return window
    }

    @objc private func goBack() { webView?.goBack() }
    @objc private func reload() { webView?.reload() }
    @objc private func goHome() {
        window?.subtitle = Self.subtitle
        webView?.load(URLRequest(url: Self.home))
    }
}

extension LinkedInLiveStudio: WKUIDelegate {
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

extension LinkedInLiveStudio: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if navigation === pendingLoad { pendingLoad = nil }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if navigation === pendingLoad { pendingLoad = nil }
    }
}
