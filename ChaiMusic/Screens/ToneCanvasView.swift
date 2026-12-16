import ChaiMusicCore
import SwiftUI

struct ToneCanvasView: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var point = TonePoint()
    @State private var original = false
    @State private var owner = UUID()

    private var candidate: SoundSettings {
        point.applying(to: player.soundSettings, preset: player.equalizer)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Audio Comparison", selection: $original) {
                    Text("Current EQ").tag(true)
                    Text("Preview EQ").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("tone.compare")
                ToneSurface(point: $point)
                    .opacity(original ? 0.62 : 1)
                HStack {
                    Text("10-Band Equalizer").font(.subheadline.weight(.medium))
                    Spacer()
                    Button("Reset") { reset() }.disabled(point == TonePoint())
                        .accessibilityIdentifier("tone.reset")
                }
                EQCurve(values: (original ? player.soundSettings : candidate).effectiveGains(preset: player.equalizer))
                    .frame(height: 82)
                if player.soundProcessingAvailable == false {
                    Label("Sound effects are unavailable for the current audio. Your ChaiMusic output limit still applies.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                }
                Text("Drag to listen. Apply saves the curve as your custom EQ. Going back keeps your previous settings.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Tone Canvas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    player.soundSettings = candidate
                    dismiss()
                }
                .disabled(original || candidate == player.soundSettings || !player.soundSettings.enabled)
                .accessibilityIdentifier("tone.apply")
            }
        }
        .onChange(of: point) {
            original = false
            listen()
        }
        .onChange(of: original) { listen() }
        .onChange(of: player.audioOutputRoute) { reset() }
        .onChange(of: player.soundSettings) { reset() }
        .onChange(of: player.equalizer) { reset() }
        .onChange(of: phase) {
            if phase == .active { listen() }
            else { player.endTonePreview(owner: owner) }
        }
        .onDisappear { player.endTonePreview(owner: owner) }
    }

    private func listen() {
        guard phase == .active, !original else {
            player.endTonePreview(owner: owner)
            return
        }
        player.previewTone(point, owner: owner)
    }

    private func reset() {
        player.endTonePreview(owner: owner)
        point = TonePoint()
        original = false
    }
}

private struct ToneSurface: View {
    @Binding var point: TonePoint
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        if typeSize.isAccessibilitySize || voiceOver {
            VStack(spacing: 16) {
                Slider(value: Binding(get: { point.brightness }, set: {
                    point = TonePoint(brightness: $0, focus: point.focus)
                }), in: -1...1, step: 0.05) {
                    Text("Warm to Bright")
                } minimumValueLabel: { Text("Warm") } maximumValueLabel: { Text("Bright") }
                Slider(value: Binding(get: { point.focus }, set: {
                    point = TonePoint(brightness: point.brightness, focus: $0)
                }), in: -1...1, step: 0.05) {
                    Text("Bass to Vocals")
                } minimumValueLabel: { Text("Bass") } maximumValueLabel: { Text("Vocals") }
            }
        } else {
            VStack(spacing: 8) {
                Text("Vocals")
                GeometryReader { proxy in
                    let w = max(1, proxy.size.width - 40)
                    let h = max(1, proxy.size.height - 40)
                    ZStack {
                        LinearGradient(colors: [Color(red: 0.65, green: 0.26, blue: 0.15),
                                                Color(red: 0.34, green: 0.19, blue: 0.53),
                                                Color(red: 0.06, green: 0.39, blue: 0.54)],
                                       startPoint: .leading, endPoint: .trailing)
                        LinearGradient(colors: [.white.opacity(0.18), .clear, .black.opacity(0.42)],
                                       startPoint: .top, endPoint: .bottom)
                        Canvas { context, size in
                            var grid = Path()
                            for i in 0...8 {
                                let x = 20 + w * CGFloat(i) / 8
                                let y = 20 + h * CGFloat(i) / 8
                                grid.move(to: CGPoint(x: x, y: 20))
                                grid.addLine(to: CGPoint(x: x, y: 20 + h))
                                grid.move(to: CGPoint(x: 20, y: y))
                                grid.addLine(to: CGPoint(x: 20 + w, y: y))
                            }
                            context.stroke(grid, with: .color(.white.opacity(0.18)), lineWidth: 0.75)
                        }
                        Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.5).frame(width: 10, height: 10)
                        Circle().fill(.white).frame(width: 24, height: 24)
                            .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                            .overlay { Circle().stroke(.white.opacity(0.45)).padding(-6) }
                            .position(x: 20 + w * CGFloat(point.brightness + 1) / 2,
                                      y: 20 + h * CGFloat(1 - point.focus) / 2)
                    }
                    .clipShape(.rect(cornerRadius: 22, style: .continuous))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                        let x = Float((event.location.x - 20) / w * 2 - 1)
                        let y = Float(1 - (event.location.y - 20) / h * 2)
                        point = TonePoint(brightness: abs(x) < 0.04 ? 0 : x,
                                          focus: abs(y) < 0.04 ? 0 : y)
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tone Canvas")
                    .accessibilityIdentifier("tone.surface")
                }
                .frame(height: 230)
                HStack {
                    Text("Warm")
                    Spacer()
                    Text("Bass")
                    Spacer()
                    Text("Bright")
                }
            }
            .font(.subheadline.weight(.medium))
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}
