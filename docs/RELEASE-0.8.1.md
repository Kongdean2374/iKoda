# Koda 0.8.1 · Immersive Refinement

## Immersive Listening

On iPhone, open **Immersive Listening** from the Now Playing menu. Koda asks the active iOS scene for a supported landscape orientation and waits for a landscape viewport before presenting. If the request is refused or times out, Now Playing remains available. Both landscape directions are supported. iPad and Mac Catalyst adapt to the available window.

The header, content, and playback controls have separate layout space. Hidden controls leave the same space for lyrics, artwork, and visuals. Lyrics Theater prioritizes lyrics, Album Showcase balances artwork and lyrics, Audio Visualization reserves most of its content for audio, and Minimal Lyrics prioritizes a centered reading area. The settings center groups controls by their purpose and uses the current playback session for its side preview.

Lyrics can fit the available space, keep neighboring lines smaller, and display eligible Chinese lines in Traditional Chinese. The original version is retained. Converted words use their existing times only when text and token boundaries still correspond. Other Chinese preferences include original text and bilingual display.

## Audio visualization

The existing audio tap supplies a bounded buffer of decoded samples from the primary player item. A worker reuses its FFT configuration, window, bin mapping, and working buffers. The view independently renders the latest valid analysis with a display link. Attack and release are based on elapsed time. The symmetric view can show frequency energy or a PCM amplitude envelope. A waveform uses PCM history, and a circular spectrum draws the analyzed frequency bands.

Refresh preferences are automatic, 30, 60, 80, and 120 FPS. The display, low power, thermal protection, and reduced motion can lower the effective preference. Automatic uses 60 FPS in Balanced and up to 120 FPS in High Quality when supported. In the diagnostic page, callbacks, draw operations, and FFT updates are independently counted. They do not measure physical frames presented by the panel.

Sources without readable PCM continue playback. During crossfade the analysis still represents the primary item. Real AirPlay, Bluetooth, secure or external streams, actual ProMotion refresh, battery impact, and thermals require device testing.

## Library and settings

A preview video can coexist with the actual playlist identity in a title link. The catalog uses that identity, and recognizes explicitly typed podcast media as separate from the playlist directory. Unrecognized cards, incomplete pages, or unresolved cursors still prevent an authoritative replacement of saved data. The failure shown on the reported signed-in account still needs reproduction against that account.

Music track counts, podcast episode counts, and automatic playlist labels are localized for display. Playlist names and saved metadata are preserved. Profile fields decode individually, with existing refresh preferences and unaffected fields retained when a field is missing or invalid.

## Verification

The stacked pull request targets the 0.8.0 branch. The Build workflow runs Core, both iPhone simulator sizes, iOS arm64, universal Mac Catalyst, and unsigned IPA validation. The simulator results include landscape region geometry, translation and lock regression cases, and on-screen attachments. Actual results and the final artifact must be taken from the completed workflow for the selected commit.


### Checks and device limits

- Core coverage includes 907 declared tests, with 889 passing and 18 existing opt-in network or real-song tests skipped. It covers two-tone FFT configuration reuse, silence, refresh-rate policies, time-based smoothing, timing-safe Chinese glyph conversion, and safe cloud catalog parsing.
- The Build workflow checks iOS arm64 and both arm64 and x86_64 Mac Catalyst, and validates the App, Widget, locale resources, ProMotion declaration, and unsigned archive. The pull request records the selected build, SHA-256, and simulator results.
- Landscape screenshot attachments cover the settings and playback viewport from the real simulator. A real WAV with three controlled frequencies drives the fixture's audio processing tap when available.
- Device acceptance still includes landscape under system orientation lock, rotation during external routing or sleep, actual ProMotion panel behavior, power and thermal impact, and signed-in cloud playlists. The simulator does not measure those device behaviors.
