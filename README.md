<p align="center">
  <img src="ChaiMusic/Assets.xcassets/AppIcon.appiconset/ChaiMusic-standard.png" width="112" alt="ChaiMusic app icon">
</p>

# ChaiMusic

**Music, beyond listening.**

ChaiMusic is a personal-use SwiftUI music and video player for iOS 26 or later and Mac Catalyst. It includes account-scoped YouTube Music libraries, large shuffled playlists with persistent playback sessions, offline audio, native Apple lyric translation, a vertical transcript, four immersive layouts and six live PCM visualizations.

## Installation

Download the designated **ChaiMusic-1.0.0.ipa** from the [version PR's GitHub Actions run](https://github.com/Kongdean2374/iKoda/actions). The iOS artifact is unsigned and requires an installer and your own Apple signing identity. When updating an existing ChaiMusic installation, keep its signing identity and bundle identifier. Legacy Koda can coexist when the installer uses distinct identifiers. Widget theme sharing requires the same authorized group for the app and extension. Playback controls have a fallback when group access is unavailable. [Signing details](Signing/README.md)

The repository is public and retains the historical path [Kongdean2374/iKoda](https://github.com/Kongdean2374/iKoda). Source, CI logs and artifacts can be accessible to others. ChaiMusic uses Actions artifacts for this personal-use build.

## Build and source

- Xcode project and scheme are both `ChaiMusic`. The reusable Swift package is `ChaiMusicCore`.
- Run `swift test --package-path ChaiMusicCore` with the Apple SDK, and `python3 -m unittest discover -s scripts/tests` for the packaging tools.
- The [GitHub Actions workflow](.github/workflows/build.yml) builds the unsigned arm64 IPA and universal Mac Catalyst app and verifies the bundled resources. The App Store is outside the distribution scope.
- See the [1.0.0 Audio Engine Pro notes](docs/RELEASE-1.0.0.md), the [0.9.1 release notes](docs/RELEASE-0.9.1.md) and the [0.9.0 acceptance record](docs/RELEASE-0.9.0.md). The vector icon masters are in [docs/brand](docs/brand).

## License and attribution

ChaiMusic is a modified derivative of [iKoda](https://github.com/Ivorisnoob/iKoda), by Ivorisnoob and its contributors, with additional development and design by Chai. Original copyright notices and history are retained under [GPL-3.0](LICENSE). The original iKoda icon was credited to [sameerasw](https://github.com/sameerasw).

The GitHub Actions workflow identifies its source commit and contains the corresponding build instructions. SwiftPM uses the local ChaiMusicCore package. YouTube Music, LRCLIB, YouLyPlus and BetterLyrics are external services. ChaiMusic is an unofficial client with no affiliation to YouTube or Google.
