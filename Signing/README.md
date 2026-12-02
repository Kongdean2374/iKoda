# ChaiMusic signing

The Actions IPA is built for arm64 with signing disabled. An installer signs the app and its embedded Widget with the user's authorized signing identity. The target identifiers are `cc.chaihome.ChaiMusic` and `cc.chaihome.ChaiMusic.Widgets`. Some tools append an identifier suffix or disable unsupported extensions and capabilities.

Both targets point to [ChaiMusic.entitlements](ChaiMusic.entitlements). Enable `group.cc.chaihome.ChaiMusic` only with provisioning that authorizes this exact group for both targets. If your signer cannot provision this group, omit the group entitlement from both signed targets. The app continues to use its own container. The Widget uses Chai Midnight and the playback intents continue to run through the app when the Widget is available. About ChaiMusic shows whether the group container is available.

YouTube Music and Last.fm use new application-local Keychain service names. Their existing protected file fallback stays within the ChaiMusic sandbox. No shared Keychain group is required.
