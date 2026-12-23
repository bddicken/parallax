import ParallaxCore
import ParallaxRemote
import SwiftUI

struct ChatPanel: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var target: Platform?
    @AppStorage(ChatPanelText.key) private var textSize = ChatPanelText.standard

    private var broadcast: BroadcastModel { model.broadcast }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Chat") {
                ControlGroup {
                    Button { textSize = ChatPanelText.stepped(textSize, by: -1) } label: {
                        Image(systemName: "textformat.size.smaller")
                    }
                    .disabled(textSize <= ChatPanelText.range.lowerBound)
                    .help("Smaller chat text (⌘−)")
                    Button { textSize = ChatPanelText.stepped(textSize, by: 1) } label: {
                        Image(systemName: "textformat.size.larger")
                    }
                    .disabled(textSize >= ChatPanelText.range.upperBound)
                    .help("Bigger chat text (⌘+)")
                }
                .controlSize(.small)
                .fixedSize()
                PopOutChatMenu()
                Toggle(isOn: mockBinding) { Text("Mock") }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .tint(.orange)
                    .disabled(broadcast.service.mode == .server)
                    .help(broadcast.service.mode == .server
                          ? "Connected to a real server; mock chat is unavailable."
                          : "Fill chat with fake messages to try out chat, replies, and on-screen comments.")
                if broadcast.connectionError != nil {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.red).help(broadcast.connectionError ?? "")
                }
            }
            Divider()
            OnStreamBar()
            Divider()
            if broadcast.destinations.contains(where: { $0.platform == .x }) {
                XChatBar()
                Divider()
            }
            ScrollViewReader { proxy in
                List(broadcast.messages) { message in
                    ChatRow(message: message, isFeatured: message.id == broadcast.featuredMessageID && model.isOnScreen(.featuredChat), textSize: textSize) {
                        model.toggleFeatured(message.id)
                    }
                    .id(message.id)
                }
                .listStyle(.plain)
                .onChange(of: broadcast.messages.last?.id) { _, last in
                    if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
                }
                .overlay {
                    if broadcast.messages.isEmpty {
                        if broadcast.service.mode == .offline {
                            ContentUnavailableView {
                                Label("Chat not connected", systemImage: "bubble.left.and.bubble.right")
                            } description: {
                                Text("Chat from your connected platforms shows up here once parallax-server is set up in Settings › Server. Turn on Mock to try it with fake messages.")
                            }
                        } else {
                            ContentUnavailableView("No messages yet", systemImage: "bubble.left.and.bubble.right")
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Menu {
                    Button("All platforms") { target = nil }
                    ForEach(Platform.allCases.filter(\.supportsChat), id: \.self) { p in
                        Button(p.displayName) { target = p }
                    }
                } label: {
                    Text(target?.displayName ?? "All")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                TextField("Reply as yourself…", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button(action: send) { Image(systemName: "paperplane.fill") }
                    .buttonStyle(.borderless)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(10)
        }
    }

    private var mockBinding: Binding<Bool> {
        Binding(get: { broadcast.service.mode == .mock }, set: { on in
            model.profile.broadcast.useMockServer = on
            model.connectBroadcast()
        })
    }

    private func send() {
        let text = draft
        draft = ""
        Task { await broadcast.send(text, to: target.map { [$0] }) }
    }
}

/// Text size of the chat list in the window (not the on-stream feed, which
/// has its own). Kept per Mac rather than in the profile.
enum ChatPanelText {
    static let key = "chatPanelTextSize"
    /// The system's callout size, which chat used before it was adjustable.
    static let standard = 12.0
    static let range = 10.0...28.0

    static func stepped(_ size: Double, by steps: Double) -> Double {
        // Bigger steps once the text is big, so each press is noticeable.
        let step = size + min(steps, 0) >= 18 ? 2.0 : 1.0
        return min(max(size + steps * step, range.lowerBound), range.upperBound)
    }
}

/// View › Bigger / Smaller Chat Text.
struct ChatTextCommands: Commands {
    @AppStorage(ChatPanelText.key) private var textSize = ChatPanelText.standard

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Button("Bigger Chat Text") { textSize = ChatPanelText.stepped(textSize, by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(textSize >= ChatPanelText.range.upperBound)
            Button("Smaller Chat Text") { textSize = ChatPanelText.stepped(textSize, by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(textSize <= ChatPanelText.range.lowerBound)
            Button("Default Chat Text Size") { textSize = ChatPanelText.standard }
                .disabled(textSize == ChatPanelText.standard)
            Divider()
        }
    }
}

/// Opens each platform's own chat page in the browser the user picks.
private struct PopOutChatMenu: View {
    @Environment(AppModel.self) private var model

    private var broadcast: BroadcastModel { model.broadcast }

    var body: some View {
        Menu {
            Section("Open Chats In") {
                ForEach(BrowserWindows.browsers()) { browser in
                    Button {
                        Task {
                            await broadcast.refreshDestinations()
                            await BrowserWindows.open(broadcast.chatPages, in: browser)
                        }
                    } label: {
                        Label { Text(browser.isDefault ? "\(browser.name) (Default)" : browser.name) } icon: { Image(nsImage: browser.icon) }
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.forward.app")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(broadcast.chatPages.isEmpty)
        .help(broadcast.chatPages.isEmpty
              ? "Pop out each platform's chat in your browser. Twitch works once connected, YouTube once you go live there, and X once the server has X_USERNAME."
              : "Pop out each platform's chat in a browser you pick.")
    }
}

/// Whether X chat is coming in, and the button to turn it on. Twitch and
/// YouTube chat need neither: they come through the server.
private struct XChatBar: View {
    @Environment(AppModel.self) private var model

    private var broadcast: BroadcastModel { model.broadcast }

    var body: some View {
        HStack(spacing: 6) {
            PlatformBadge(platform: .x)
            Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if broadcast.xChatState == .off {
                Button("Read X Chat", action: broadcast.showXChat)
                    .buttonStyle(.borderedProminent)
                    .disabled(broadcast.xChatPage == nil)
                    .help(broadcast.xChatPage == nil
                          ? "Add your X username in Settings › Server first, so Parallax can find your chat."
                          : "Bring X comments into this chat. Opens X's chat page in a window; you can close it and chat keeps coming.")
            } else {
                Button(broadcast.xChatState == .signedOut ? "Sign In…" : "Show Window", action: broadcast.showXChat)
                    .help("Show the window Parallax reads X chat from.")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var status: String {
        switch broadcast.xChatState {
        case .off: broadcast.xChatPage == nil ? "No X username set" : "X chat is off"
        case .waiting: "Waiting for your X broadcast"
        case .signedOut: "Signed out of X"
        case .reading: "Reading X chat"
        }
    }
}

/// Puts chat on the stream in the live scene: the recent-messages feed and
/// the message you clicked, and emoji storms. Fine-tune by dragging in the
/// preview.
private struct OnStreamBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let feed = model.chatItem(.chatFeed)
        let placement = feed.flatMap { ChatPlacement(matching: $0.frame) }
        HStack(spacing: 6) {
            Text("On stream").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { toggles }.fixedSize()
                HStack(spacing: 6) { toggles }.labelStyle(.iconOnly)
            }
            Menu {
                Section("Place Chat") {
                    ForEach(ChatPlacement.allCases) { p in
                        Toggle(isOn: Binding(get: { placement == p }, set: { _ in model.placeChat(p) })) {
                            Label(p.title, systemImage: p.symbol)
                        }
                    }
                }
                Section("Text Size") {
                    ForEach(ChatTextSize.allCases) { size in
                        Toggle(size.title, isOn: Binding(get: { model.profile.chatTextSize == size }, set: { _ in setTextSize(size) }))
                    }
                }
                Divider()
                Button("Adjust in Preview") { model.selectedItemID = feed?.id }
                    .disabled(feed?.isVisible != true)
            } label: {
                Image(systemName: placement?.symbol ?? "rectangle.dashed")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Where chat sits on the stream and how big its text is. Or drag it in the preview.")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var toggles: some View {
        toggle(.chatFeed, "Chat", systemImage: "bubble.left.and.bubble.right.fill",
               help: "Show recent chat on the stream in this scene. Drag it in the preview to move it, or drag a corner to resize.")
        toggle(.featuredChat, "Featured", systemImage: "star.fill",
               help: "Show the message you click below, big, on the stream in this scene.")
        toggle(.emojiStorm, "Emoji", systemImage: "flame.fill",
               help: "When someone sends an emoji, fly a storm of it up the stream in this scene.")
    }

    private func setTextSize(_ size: ChatTextSize) {
        model.edit("Chat Text Size") { model.profile.chatTextSize = size }
    }

    private func toggle(_ kind: VideoSourceKind, _ title: String, systemImage: String, help: String) -> some View {
        Toggle(isOn: Binding(get: { model.isOnScreen(kind) }, set: { model.setOnScreen(kind, $0) })) {
            Label(title, systemImage: systemImage)
        }
        .toggleStyle(.button)
        .help(help)
    }
}

private struct ChatRow: View {
    let message: ChatMessage
    let isFeatured: Bool
    let textSize: Double
    let toggleFeatured: () -> Void
    @State private var hovering = false

    var body: some View {
        let scale = textSize / ChatPanelText.standard
        HStack(alignment: .top, spacing: 8) {
            ChatAvatar(author: message.author, platform: message.platform, scale: scale)
                .help("\(message.author.displayName) on \(message.platform.displayName)")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(message.author.displayName).font(.system(size: textSize, weight: .semibold))
                    Group {
                        if message.author.isOwner { Image(systemName: "person.crop.circle.badge.checkmark") }
                        if message.author.isModerator { Image(systemName: "shield.fill").foregroundStyle(.green) }
                    }
                    .font(.system(size: textSize - 2))
                }
                Text(message.text).font(.system(size: textSize))
            }
            Spacer(minLength: 0)
            Image(systemName: isFeatured ? "star.fill" : "star")
                .foregroundStyle(isFeatured ? .yellow : .secondary)
                .opacity(hovering || isFeatured ? 1 : 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggleFeatured)
        .help(isFeatured ? "Click to take it off the stream" : "Click to show it big on the stream")
        .accessibilityAction(named: isFeatured ? "Take off the stream" : "Show on the stream", toggleFeatured)
        .contextMenu {
            Button(isFeatured ? "Take Off the Stream" : "Show on the Stream", action: toggleFeatured)
            Button("Copy Message") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            }
        }
        .listRowBackground(isFeatured ? Color.yellow.opacity(0.12) : hovering ? Color.primary.opacity(0.05) : Color.clear)
        .onHover { hovering = $0 }
    }
}

/// The sender's profile picture with their platform's badge on the corner.
/// Falls back to their initial when there's no picture (or it won't load).
private struct ChatAvatar: View {
    let author: ChatAuthor
    let platform: Platform
    /// Grows with the chat text, so a name still lines up with its picture.
    var scale: Double = 1

    var body: some View {
        let size = (28 * scale).rounded()
        picture
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(alignment: .bottomTrailing) {
                PlatformBadge(platform: platform, font: .system(size: 8 * scale, weight: .bold))
                    .frame(width: 14 * scale, height: 14 * scale)
                    .background(Circle().fill(.background))
                    .offset(x: 4, y: 4)
            }
            .padding(.trailing, 4)
            .padding(.bottom, 4)
    }

    @ViewBuilder private var picture: some View {
        if let url = author.avatarURL.flatMap(URL.init(string:)) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    initial
                }
            }
        } else {
            initial
        }
    }

    private var initial: some View {
        Text(author.displayName.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: 13 * scale, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(platform.accent.color.opacity(0.8))
    }
}

/// SF Symbols has no X logo, so X gets a text glyph.
struct PlatformBadge: View {
    let platform: Platform
    var font: Font = .caption

    var body: some View {
        Group {
            if platform == .x {
                Text("𝕏").bold()
            } else {
                Image(systemName: platform.symbol)
            }
        }
        .font(font)
        .foregroundStyle(platform.accent.color)
        .frame(minWidth: 14)
    }
}
