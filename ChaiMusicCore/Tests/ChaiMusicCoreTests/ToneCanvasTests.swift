import Foundation
import Testing
@testable import ChaiMusicCore

struct ToneCanvasTests {
    @Test func neutralAndDisabledAreExact() {
        var base = SoundSettings()
        #expect(TonePoint().applying(to: base, preset: .rock) == base)
        #expect(TonePoint(brightness: .nan, focus: .infinity) == TonePoint())
        base.enabled = false
        #expect(TonePoint(brightness: -1, focus: 1).applying(to: base, preset: .jazz) == base)
    }

    @Test func relativeCurveHonorsPresetAndProtection() {
        var base = SoundSettings()
        base.outputLimit = 0.42
        base.preampDB = -2
        base.bassBoostDB = 3
        let voice = TonePoint(focus: 1).applying(to: base, preset: .rock)
        #expect(voice.gains[6] == EqualizerPreset.rock.gains[6] + 2.5)
        #expect(voice.gains[1] == EqualizerPreset.rock.gains[1] - 3)
        #expect(voice.outputLimit == base.outputLimit)
        #expect(voice.preampDB == base.preampDB)
        #expect(voice.bassBoostDB == base.bassBoostDB)
        #expect(voice.enhancement == base.enhancement)
        base.customEnabled = true
        base.gains = Array(repeating: 11.5, count: 10)
        let bright = TonePoint(brightness: 2).applying(to: base, preset: .rock)
        #expect(bright.gains[8] == 12)
        #expect(bright.gains[2] == 9.5)
    }

    @MainActor @Test func previewIsTransientAndRejectsStaleDismissal() throws {
        let domain = "chaimusic.tone.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let player = Player(music: YouTubeMusic(defaultsSuite: domain), defaults: defaults)
        let first = UUID(), second = UUID()
        let initial = player.soundSettings
        let engine = player.engineIdentifier
        player.previewTone(TonePoint(focus: 1), owner: first)
        player.previewTone(TonePoint(focus: -1), owner: second)
        player.endTonePreview(owner: first)
        #expect(player.activeEqualizerSettings.gains[1] == 3)
        #expect(player.soundSettings == initial)
        #expect(SoundSettingsStore.load(defaults: defaults) == initial)
        player.endTonePreview(owner: second)
        #expect(player.activeEqualizerSettings == initial)
        player.previewTone(TonePoint(brightness: 1), owner: first)
        player.receiveAudioOutputRoute(.init(outputs: [.init(kind: .bluetooth, name: "Test", identifier: "test")]))
        #expect(player.activeEqualizerSettings == initial)
        #expect(player.engineIdentifier == engine)
        #expect(!player.wantsToPlay)
    }
}
