import ParallaxCore
import SwiftUI

/// The effects board: a button for each effect, and how they play.
struct EffectsPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SidebarHeader {
                Button("Stop", systemImage: "stop.fill") { model.stopEffects() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(model.playingEffects.isEmpty)
                    .help("Stop every effect (⌃⌥0)")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                        ForEach(StreamEffect.allCases) { EffectButton(effect: $0) }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Sounds", isOn: $model.profile.effects.soundsOn)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        slider("Volume", value: $model.profile.effects.volume, in: 0...1)
                            .disabled(!model.profile.effects.soundsOn)
                        slider("Strength", value: $model.profile.effects.strength, in: EffectsSettings.strengths)
                            .help("How hard the picture moves")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Freeze frame caption").font(.caption).foregroundStyle(.secondary)
                            TextField("Freeze frame caption", text: $model.profile.effects.freezeCaption, prompt: Text("None"))
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .labelsHidden()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 50, alignment: .leading)
            Slider(value: value, in: range).controlSize(.small)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.caption).monospacedDigit().frame(width: 38, alignment: .trailing)
        }
    }
}

private struct EffectButton: View {
    @Environment(AppModel.self) private var model
    let effect: StreamEffect

    var body: some View {
        let isPlaying = model.playingEffects.contains(effect)
        Button { model.trigger(effect) } label: {
            VStack(spacing: 5) {
                Image(systemName: effect.symbol).font(.title2).frame(height: 24)
                Text(effect.title).font(.callout).lineLimit(1)
                Text(model.effectHotKeys.contains(effect) ? "⌃⌥\(effect.digit)" : " ")
                    .font(.caption2).foregroundStyle(isPlaying ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .foregroundStyle(isPlaying ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background(isPlaying ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary.opacity(0.6)),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(effect.seconds == nil ? "Stays on until you click it again" : "Click to play")
        .accessibilityAddTraits(isPlaying ? .isSelected : [])
    }
}

extension StreamEffect {
    /// Its hotkey, with ⌃⌥.
    var digit: Int { Self.allCases.firstIndex(of: self)! + 1 }

    var symbol: String {
        switch self {
        case .shake: "iphone.radiowaves.left.and.right"
        case .punchIn: "plus.magnifyingglass"
        case .dramatic: "theatermasks.fill"
        case .glitch: "tv.badge.wifi"
        case .freezeFrame: "camera.fill"
        case .confetti: "party.popper.fill"
        }
    }
}

struct EffectCommands: Commands {
    let model: AppModel

    var body: some Commands {
        // The hotkeys are global, so they're named here, not registered again.
        CommandMenu("Effects") {
            ForEach(StreamEffect.allCases) { effect in
                Button(model.effectHotKeys.contains(effect) ? "\(effect.title)  (⌃⌥\(effect.digit))" : effect.title) { model.trigger(effect) }
            }
            Divider()
            Button("Stop Effects  (⌃⌥0)") { model.stopEffects() }
                .disabled(model.playingEffects.isEmpty)
        }
    }
}
