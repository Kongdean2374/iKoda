# ChaiMusic 0.9.1

- Cloud playlist catalog parsing treats shelf-shaped metadata inside a playlist card as part of that card. Independent malformed shelves and unknown envelopes stay partial, and preserve the last complete catalog.
- Cloud Playlist Diagnostics reports the page number and bounded schema key names when the container is missing or malformed. Reports omit response values, credentials, and continuation tokens. The exact response shape from the reported signed-in account remains unverified.
- The background CPU fix from Build 20801 carries forward. Lyrics read the player's existing pending songs and prepared cycle so a lookahead does not create another shuffle. [Background playback regression](https://github.com/Kongdean2374/iKoda/actions/runs/47447620823/artifacts/15900634402)

App and Widget both report version 0.9.1. The unsigned iOS package is named `ChaiMusic-0.9.1.ipa`. Build verification and the designated artifact are recorded on the stacked pull request. [PR #21](https://github.com/Kongdean2374/iKoda/pull/21)
