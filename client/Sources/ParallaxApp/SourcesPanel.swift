import ParallaxCore
import ParallaxMedia
import SwiftUI

struct SourcesPanel: View {
    @Environment(AppModel.self) private var model
    @State private var showingAdd = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SidebarHeader {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Add a source to this scene")
                Button { if let id = model.selectedItemID { model.removeItem(id) } } label: { Image(systemName: "minus") }
                    .buttonStyle(.borderless)
                    .disabled(model.selectedItemID == nil)
                    .help("Remove the selected source from this scene")
            }
            let items = Array((model.programScene?.items ?? []).reversed())
            if items.isEmpty {
                ContentUnavailableView {
                    Label("No Sources", systemImage: "rectangle.on.rectangle.slash")
                } description: {
                    Text("Add a camera, screen, or overlay to this scene.")
                } actions: {
                    Button("Add Source") { showingAdd = true }
                }
                .frame(maxHeight: .infinity)
            } else {
                // Listed top-of-stack first, like layers in a design tool. Drag to reorder.
                List(selection: $model.selectedItemID) {
                    ForEach(items) { item in
                        SourceRow(item: item).tag(item.id)
                    }
                    .onMove { model.moveItemsInList(from: $0, to: $1) }
                }
                .listStyle(.sidebar)
                .onDeleteCommand {
                    if let id = model.selectedItemID { model.removeItem(id) }
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddSourceSheet().environment(model)
        }
    }
}

private struct SourceRow: View {
    @Environment(AppModel.self) private var model
    let item: SceneItem

    var body: some View {
        let source = model.profile.videoSource(item.sourceID)
        HStack(spacing: 8) {
            Image(systemName: source?.kind.symbol ?? "questionmark")
                .frame(width: 18)
                .foregroundStyle(.secondary)
            Text(source?.name ?? "Missing")
                .lineLimit(1)
                .foregroundStyle(item.isVisible ? .primary : .tertiary)
            if let error = model.sourceErrors[item.sourceID] {
                SourceWarning(message: error, permission: source?.kind.permission)
            }
            Spacer()
            if source?.isInRecording == false { StreamOnlyBadge() }
            Button {
                model.updateItem(item.id, undo: "Toggle Visibility") { $0.isVisible.toggle() }
            } label: {
                Image(systemName: item.isVisible ? "eye" : "eye.slash")
            }
            .buttonStyle(.borderless)
            .help(item.isVisible ? "Hide" : "Show")
        }
        .contextMenu {
            Button("Bring Forward") { model.moveItem(item.id, by: 1) }
            Button("Send Backward") { model.moveItem(item.id, by: -1) }
            if let source {
                Toggle("Include in Recording", isOn: Binding(get: { source.isInRecording },
                                                            set: { v in model.updateVideoSource(source.id) { $0.isInRecording = v } }))
            }
            Divider()
            Button("Remove", role: .destructive) { model.removeItem(item.id) }
        }
    }
}

/// Marks a source that's on the stream but left out of the local recording.
struct StreamOnlyBadge: View {
    var body: some View {
        Image(systemName: "antenna.radiowaves.left.and.right")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("Stream only: left out of the recording")
    }
}

extension VideoSourceKind {
    var symbol: String {
        switch self {
        case .camera: "video.fill"
        case .display: "display"
        case .window: "macwindow"
        case .image: "photo"
        case .color: "paintpalette.fill"
        case .chatFeed: "bubble.left.and.bubble.right.fill"
        case .featuredChat: "text.bubble.fill"
        case .countdown: "timer"
        case .startingSoon: "sparkles.tv"
        case .emojiStorm: "flame.fill"
        }
    }
}
