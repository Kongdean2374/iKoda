import SwiftUI
import UIKit

struct ChaiAppearanceView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            ChaiAppearanceSections(settings: app.settings)
        }
        .navigationTitle("Appearance & Themes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ChaiAppearanceSections: View {
    @Bindable var settings: AppSettings

    private var customAccent: Binding<Color> {
        Binding(get: { ChaiBrand.color(settings.brandAccent) }, set: { color in
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return }
            func component(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
            settings.brandAccent = component(red) << 16 | component(green) << 8 | component(blue)
        })
    }

    var body: some View {
        Section("Appearance & Themes") {
            Picker("Colour Theme", selection: $settings.brand) {
                ForEach(ChaiBrand.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("appearance.brand")

            Picker("System Appearance", selection: $settings.theme) {
                ForEach(AppSettings.Theme.allCases) { Text($0.title).tag($0) }
            }

            if settings.brand == .custom {
                ColorPicker("Accent Colour", selection: customAccent, supportsOpacity: false)
                    .accessibilityIdentifier("appearance.accent")
            }

            Toggle("Use Album Colours in Player", isOn: $settings.usesAlbumColours)
                .accessibilityIdentifier("appearance.albumColours")

            Button("Reset Appearance") {
                settings.brand = .midnight
                settings.brandAccent = ChaiBrand.midnight.primary
                settings.theme = .system
                settings.usesAlbumColours = false
            }
            .accessibilityIdentifier("appearance.reset")
        }

        Section("Theme Preview") {
            let palette = settings.playbackPalette(album: .fallback)
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(settings.brand.title).font(.headline)
                } icon: {
                    Image(systemName: "waveform")
                        .foregroundStyle(palette.accent)
                }
                Text("Music, beyond listening.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.82))
                Capsule()
                    .fill(palette.accent)
                    .frame(width: 86, height: 3)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [palette.mesh[0], palette.mesh[1]],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("appearance.preview")
        }
    }
}

struct ChaiWordmark: View {
    var iconSize: CGFloat = 40

    var body: some View {
        HStack(spacing: 11) {
            Image("ChaiMusicIcon")
                .resizable()
                .interpolation(.high)
                .frame(width: iconSize, height: iconSize)
                .clipShape(RoundedRectangle(cornerRadius: iconSize * 0.23))
                .accessibilityHidden(true)
            Text(verbatim: "ChaiMusic")
                .font(.title2.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChaiAboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return [info?["CFBundleShortVersionString"] as? String, info?["CFBundleVersion"] as? String]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    ChaiWordmark(iconSize: 56)
                    Text("Music, beyond listening.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .accessibilityIdentifier("about.brand")
                LabeledContent("Version & Build", value: version)
                LabeledContent("Developer", value: "Chai")
                Text("Personal-use build")
                    .foregroundStyle(.secondary)
            }

            Section("Open Source") {
                Text("ChaiMusic is a modified derivative of iKoda by Ivorisnoob and contributors, with additional development and design by Chai.")
                NavigationLink("GNU General Public License v3") { ChaiLicenseView() }
                    .accessibilityIdentifier("about.license")
                if let url = URL(string: "https://github.com/Kongdean2374/iKoda") {
                    Link("ChaiMusic Source Code", destination: url)
                }
                if let url = URL(string: "https://github.com/Ivorisnoob/iKoda") {
                    Link("Original iKoda Project", destination: url)
                }
                Text("ChaiMusic is an unofficial client and has no affiliation with YouTube or Google.")
                    .foregroundStyle(.secondary)
                Text("Lyrics are provided by YouLyPlus, BetterLyrics and LRCLIB. The original iKoda icon was credited to sameerasw.")
                    .foregroundStyle(.secondary)
            }

            Section("Widget Sharing") {
                Text(ChaiWidgetAppearance.isAvailable
                     ? "The Widget can read the shared theme."
                     : "The Widget uses Chai Midnight when the shared container is unavailable.")
                    .accessibilityIdentifier("about.widgetSharing")
            }
        }
        .navigationTitle("About ChaiMusic")
    }
}

private struct ChaiLicenseView: View {
    private var license: String {
        guard let url = Bundle.main.url(forResource: "GPL-3.0", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return String(localized: "The license is available in the source repository.")
        }
        return text
    }

    var body: some View {
        ScrollView {
            Text(verbatim: license)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .accessibilityIdentifier("about.license.text")
        }
        .navigationTitle("GNU General Public License v3")
    }
}
