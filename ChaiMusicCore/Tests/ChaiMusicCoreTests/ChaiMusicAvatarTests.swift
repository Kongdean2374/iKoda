import Foundation
import Testing
@testable import ChaiMusicCore

struct ChaiMusicAvatarTests {
    // Golden values: a profile's default avatar must not change between
    // launches, builds or platforms, so these are fixed, not recomputed.
    @Test func seededAvatarsAreFixed() {
        #expect(ChaiMusicAvatar.seeded("chaimusic") == ChaiMusicAvatar(shape: 6, color: 9, eyes: 0, mouth: 1, extra: 5, blush: false))
        #expect(ChaiMusicAvatar.seeded("8d1f2c4e-0b7a-4c55-9e36-5f0a2b1c9d77")
            == ChaiMusicAvatar(shape: 1, color: 9, eyes: 0, mouth: 0, extra: 2, blush: true))
        #expect(ChaiMusicAvatar.seeded("Ivor") == ChaiMusicAvatar(shape: 5, color: 4, eyes: 3, mouth: 1, extra: 5, blush: true))
        #expect(ChaiMusicAvatar.seeded("") == ChaiMusicAvatar(shape: 0, color: 10, eyes: 5, mouth: 4, extra: 5, blush: true))
    }

    @Test func sameSeedSameAvatar() {
        #expect(ChaiMusicAvatar.seeded("profile-1") == ChaiMusicAvatar.seeded("profile-1"))
    }

    @Test func differentSeedsDiffer() {
        let avatars = Set((0..<50).map { ChaiMusicAvatar.seeded("profile-\($0)") })
        // Fifty ids land on (nearly) fifty different faces, not one.
        #expect(avatars.count > 40)
        #expect(ChaiMusicAvatar.seeded("a") != ChaiMusicAvatar.seeded("b"))
    }

    @Test func randomStaysInRange() {
        var generator = SplitMix64(state: 42)
        for _ in 0..<500 {
            let avatar = ChaiMusicAvatar.random(using: &generator)
            #expect((0..<ChaiMusicAvatar.shapes).contains(avatar.shape))
            #expect((0..<ChaiMusicAvatar.colors).contains(avatar.color))
            #expect((0..<ChaiMusicAvatar.eyeStyles).contains(avatar.eyes))
            #expect((0..<ChaiMusicAvatar.mouths).contains(avatar.mouth))
            #expect((0..<ChaiMusicAvatar.extras).contains(avatar.extra))
        }
    }

    @Test func indicesPastTheEndWrap() {
        let avatar = ChaiMusicAvatar(shape: 10, color: 13, eyes: -1, mouth: 6, extra: 7, blush: false)
        #expect(avatar.shapeIndex == 1)
        #expect(avatar.colorIndex == 1)
        #expect(avatar.eyesIndex == 5)
        #expect(avatar.mouthIndex == 0)
        #expect(avatar.extraIndex == 1)
        #expect(avatar.colorway == ChaiMusicAvatar.colorways[1])
    }

    @Test func colorwaysMatchAndroid() {
        #expect(ChaiMusicAvatar.colors == 12)
        let peach = ChaiMusicAvatar.colorways[0]
        #expect(peach.fill == ChaiMusicAvatar.RGB(0xFFD8C2))
        #expect(abs(peach.fill.red - 1) < 0.0001)
        #expect(abs(peach.fill.blue - 194.0 / 255) < 0.0001)
        #expect(ChaiMusicAvatar.colorways[11].name == "Night")
    }

    @Test func roundTrips() throws {
        let avatar = ChaiMusicAvatar(shape: 3, color: 7, eyes: 2, mouth: 5, extra: 4, blush: true)
        let data = try JSONEncoder().encode(avatar)
        #expect(try JSONDecoder().decode(ChaiMusicAvatar.self, from: data) == avatar)
    }

    @Test func decodesPartialJSON() throws {
        let old = Data(#"{"shape": 2, "color": 5}"#.utf8)
        let avatar = try JSONDecoder().decode(ChaiMusicAvatar.self, from: old)
        #expect(avatar == ChaiMusicAvatar(shape: 2, color: 5, eyes: 0, mouth: 0, extra: 0, blush: false))
        #expect(try JSONDecoder().decode(ChaiMusicAvatar.self, from: Data("{}".utf8)) == ChaiMusicAvatar())
    }

    @Test func decodesUnknownKeysAndFutureIndices() throws {
        let newer = Data(#"{"shape": 14, "color": 30, "eyes": 1, "mouth": 2, "extra": 9, "blush": true, "hat": 3}"#.utf8)
        let avatar = try JSONDecoder().decode(ChaiMusicAvatar.self, from: newer)
        #expect(avatar.shape == 14)
        #expect(avatar.shapeIndex == 5)
        #expect(avatar.colorIndex == 6)
    }
}
