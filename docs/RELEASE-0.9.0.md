# ChaiMusic 0.9.0 · Project Rebirth

ChaiMusic has a new app identity, original C-and-wave icon, four built-in themes, a custom accent, and a separate installation container. First launch starts with fresh settings, offline files and account state. Chai Flow preserves the existing once-through behavior. The historical repository path and Fork relationship remain in place.

The baseline is [Koda 0.8.4 PR #20](https://github.com/Kongdean2374/iKoda/pull/20), commit [d85b65c](https://github.com/Kongdean2374/iKoda/commit/d85b65c2a8b74f073f8466d076b362afc3db9822), Build 19804. Its [62-item acceptance record](RELEASE-0.8.4.md) and [successful CI](https://github.com/Kongdean2374/iKoda/actions/runs/46702667494) remain part of the evidence. See the stacked PR for 0.9.0 results and the designated artifact.

## 0.9.0 acceptance checklist

| ID | Implementation and evidence |
| --- | --- |
| 01 | Same public fork, Actions artifact delivery. |
| 02 | Retained GPL, attribution in README and packaged license in About. |
| 03 | Account and playback remain local. Widget group carries one theme identifier. |
| 04 | App, Widget and UI test Bundle IDs checked by `audit-brand.py`. |
| 05 | Shared capability in `Signing`, namespaced Keychain services, new URL scheme and no-group fallback. Device provisioning requires verification. |
| 06 | ChaiMusic Xcode project, schemes, modules, resource bundle, source paths and test targets. |
| 07 | Chai Flow, English and Traditional Chinese catalogs, onboarding and system text. |
| 08 | Independent app container. Queue, library, downloads and settings retain their storage lifecycle inside the new app. |
| 09 | Original 1024 px icon and vector masters under `docs/brand`. |
| 10 | Standard, dark and tinted catalog variants and Mac icon assets. Device rendering is subject to the OS and signer. |
| 11 | ChaiMusic mark in Home, onboarding and About. Native launch behavior. |
| 12 | Shared `ChaiBrand` tokens, root tint and appearance-aware controls. |
| 13 | Chai Midnight, Original, Ocean, Pure Black, custom accent, system appearance and optional album colours. |
| 14 | Updated interface, Widget, Siri and Catalyst branding with existing features retained. |
| 15 | Brand palette in Now Playing and immersive visuals. Per-layout settings and DSP stay independent of theme selection. |
| 16 | Appearance and About views, live preview, reset, version and full GPL text. |
| 17 | Quick Play and Control Center remain. Signed group access is a device acceptance item. |
| 18 | Extends the complete 0.8.4 branch and retains earlier Core and UI regressions. |
| 19 | Existing playback, account, lyrics and sync engines are retained. External integration support still depends on service availability. |
| 20 | Brand changes use persisted preferences and existing rendering. Physical refresh rate and energy remain device acceptance items. |
| 21 | Renamed workflow project, scheme, package, test and packaging references. |
| 22 | 0.9.0 with unique CI build strictly above the verified 0.8.4 build. |
| 23 | Artifact includes the unsigned IPA and corresponding source information. |
| 24 | Static identity, entitlement, URL scheme, icon, GPL and residual-name audit in CI. |
| 25 | Use clean simulator runs and existing queue, account and resume regression fixtures. Real YouTube Music accounts require a device. |
| 26 | XCTest opens the theme picker, verifies persistence and reset, opens About and inspects packaged license. Cloud diagnostics use the existing actual click-through scenario. |
| 27 | Core, two iPhone sizes, immersive report, unsigned iOS Release and universal Catalyst workflow. |
| 28 | Current README, original icon vectors and historical release notes retained. |

## Playback fixes after device feedback

- Tapping a track in a playlist with shuffle enabled starts a new cycle at the chosen track. The rest of the complete playlist follows in shuffled order. Turning on shuffle immediately after a sequential selection also makes the bypassed tracks eligible, while preserving the current occurrence and position.
- The player retries a stall when the current item unexpectedly pauses before its end while the listener still wants playback. It holds the same occurrence and position and uses the existing bounded retry policy. Local PCM files can recover offline. Settings for manual pause, interruptions and the sleep timer still apply.
- The audio information screen records buffering timeouts, unexpected pauses and media-service resets. The AutoMix log uses recoverable file operations and rotates during playback.
- A Core test covers track 522 in a 526-track playlist in both shuffle modes and verifies that the captured order and 525 upcoming tracks survive a cold restore. The local audio integration test forces AVFoundation to pause and checks recovery without network.
- A device report from Build 20201 recorded a process kill after 48 CPU seconds in 49 wall-clock seconds while ChaiMusic was in the background. Symbolication against the matching binary placed all 17 samples in the lyrics lifecycle observer. Near the end of a repeated queue, its simulated lookahead could run a full Smart Shuffle repeatedly. Lyrics now read the pending occurrences and any cycle already planned by playback. Translation output no longer resubmits preparation inputs.
- The background regression uses an offline PCM track at position 522 in a 526-track Smart Shuffle session. It keeps Settings in the foreground for more than three minutes and checks that ChaiMusic stays alive, advances the actual AVPlayer clock and keeps lyric preparation bounded. Simulator results do not measure the physical device's CPU budget.

## Compatibility and limits

The cloud playlist catalog ignores shelf-shaped metadata nested inside its playlist cards. A malformed sibling shelf or an unknown response envelope still preserves the last complete catalog. New catalog diagnostics record the affected page and bounded schema key names without capturing response values, credentials, or continuation tokens. The exact response shape from the reported signed-in account has not been retrieved.

`koda-backup` and `koda-ios-library` are interchange format identifiers. Android import and source credits keep the upstream project name. Upstream LRCLIB / Last.fm request identification strings and the existing Discord application identifier preserve service compatibility. The repository and historical documentation retain their name. The App Group only publishes a preset identifier, never account state. See [signing instructions](../Signing/README.md).
