import AppKit
import OSLog
import ParallaxRemote
import WebKit

private let log = Logger(subsystem: "com.bddicken.parallax", category: "linkedin-chat")

/// Reads a LinkedIn stream's comments off its event page, since LinkedIn's
/// API is for approved partners only. The page runs in a web view in its own
/// window (signed in through the LinkedIn Live Studio window, whose cookies
/// it shares). A script in the page reports each new comment, which shows up
/// in Parallax's chat. Sending types into the page's comment box and clicks
/// Comment.
///
/// Whether the page shows new comments by itself while live hasn't been
/// seen, so the page is reloaded after two minutes without one.
final class LinkedInChatReader: NSObject {
    /// Called with each new comment.
    var onMessage: ((ChatMessage) -> Void)?
    /// Whether the stream is live, which is when a quiet page is worth reloading.
    var isLive: (() -> Bool)?

    private var window: NSWindow?
    private var webView: WKWebView?
    private var url: URL?
    /// Whether the event's comments are on the page.
    private(set) var isReading = false
    private var urlObservation: NSKeyValueObservation?
    private var reloadTask: Task<Void, Never>?
    /// Comments already passed on.
    private var seen = Set<String>()
    /// How many times the event page has loaded. On the first, the comments
    /// already there are from before you opened chat, so they're skipped.
    private var loads = 0
    private var lastComment = ContinuousClock.now

    /// Shows the chat window, loading `url` unless it's already open.
    func show(_ url: URL) {
        start(url)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Reads comments from `url` without showing the window, unless it's already open.
    func start(_ url: URL) {
        let webView = webView ?? makeWebView()
        if window == nil { _ = makeWindow(webView) }
        if self.url != url {
            self.url = url
            seen = []
            loads = 0
            load()
        }
        if reloadTask == nil {
            reloadTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    self?.reloadIfQuiet()
                }
            }
        }
    }

    /// Posts `text` as a comment on the stream, as you.
    func send(_ text: String) async throws {
        guard let webView, isReading else {
            throw XChatError("To send to LinkedIn, open LinkedIn chat in Parallax (Chat › pop-out menu) once the stream is scheduled.")
        }
        let result = try await webView.callAsyncJavaScript(LinkedInChatScript.send, arguments: ["text": text], contentWorld: .page)
        if let problem = result as? String { throw XChatError(problem) }
        lastComment = .now
    }

    private func load() {
        guard let url, let webView else { return }
        isReading = false
        loads += 1
        lastComment = .now
        webView.load(URLRequest(url: url))
        updateSubtitle()
    }

    /// Leaves the page alone while you're signing in or looking elsewhere on LinkedIn.
    private func reloadIfQuiet() {
        guard isLive?() == true, isOnEventPage, lastComment.duration(to: .now) > .seconds(120) else { return }
        log.info("no comments for two minutes; reloading")
        load()
    }

    private var isOnEventPage: Bool {
        guard let url, let current = webView?.url else { return false }
        return current.path().hasPrefix(url.path())
    }

    private func updateSubtitle() {
        window?.subtitle = isReading ? "Reading comments"
            : isOnEventPage || webView?.url == nil ? "Waiting for the stream's page"
            : "Sign in to LinkedIn, then come back to the stream"
    }

    private func makeWebView() -> WKWebView {
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: LinkedInChatScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.add(WeakHandler(self), name: LinkedInChatScript.handlerName)
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.websiteDataStore = .default()
        // WebKit otherwise pauses pages you can't see, so chat would stop
        // while the window is closed or covered.
        config.preferences.inactiveSchedulingPolicy = .none
        // The page also plays the stream. Without a click it stays silent,
        // so your own stream doesn't play back into it.
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Identify as Safari; a bare WKWebView names no browser.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        let webView = WKWebView(frame: .zero, configuration: config)
        urlObservation = webView.observe(\.url) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateSubtitle() }
        }
        #if DEBUG
        webView.isInspectable = true
        #endif
        self.webView = webView
        return webView
    }

    private func makeWindow(_ webView: WKWebView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "LinkedIn Chat"
        window.contentView = webView
        // Closing only hides it, so comments keep coming in.
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("LinkedInChat")
        if window.frame.origin == .zero { window.center() }
        self.window = window
        return window
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard let data = try? JSONSerialization.data(withJSONObject: message.body),
              let report = try? JSONDecoder().decode(LinkedInChatScript.Report.self, from: data) else { return }
        if let page = report.page { log.info("page: \(page, privacy: .public)") }
        if let ready = report.ready, ready != isReading {
            isReading = ready
            log.info("comments \(ready ? "found" : "gone", privacy: .public) at \(self.webView?.url?.absoluteString ?? "-", privacy: .public)")
            updateSubtitle()
        }
        guard let comment = report.comment, seen.insert(comment.id).inserted else { return }
        lastComment = .now
        log.info("comment \(comment.id, privacy: .public)\(comment.initial ? " (already there)" : "", privacy: .public)")
        if comment.initial, loads <= 1 { return }
        onMessage?(comment.message)
    }
}

/// `WKUserContentController` keeps its handlers alive, so it gets this
/// instead of the reader itself.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var reader: LinkedInChatReader?
    init(_ reader: LinkedInChatReader) { self.reader = reader }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        reader?.receive(message)
    }
}
