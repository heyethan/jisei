# Jisei

Jisei is a free, open-source site blocker for Mac. Pick the sites, set a timer, hold to start. Once a block starts it
can't be cancelled from the app until the timer ends. Jisei is a fork of [SelfControl](https://github.com/SelfControlApp/selfcontrol)
rebuilt in Swift for macOS 26, with a Liquid Glass app, a menu-bar countdown and notifications.

The name comes from the Japanese 自制, self-control.

## Why
SelfControl is the strongest free blocker on the Mac, but its app and helper date from an older macOS. Jisei keeps the
same enforcement (a root helper writing `/etc/hosts` and a `pf` firewall anchor) and fixes the gaps found in an audit of
the original: tamper repair within seconds, a block that survives `kill -9` and helper restarts, encrypted-DNS blocking,
schedules, profiles and a calmer interface.

## What it does
- Blocklist or allowlist ("allow only these") of sites, with wildcard domains.
- Hold-to-start: a block begins only after a deliberate two-second hold.
- Timer presets and a tick ruler from 1 minute to 24 hours; extend a running block, never shorten it.
- Emergency exit with a one-hour wait and a typed sentence.
- Repairs edits to `/etc/hosts`, flushed firewall rules and `pfctl -d` while a block runs.
- Menu-bar mark while a block runs, with a countdown panel.
- Notifications when a block starts and ends, even with the window closed.
- Command line: `jisei status | start | extend | profile | schedule | emergency`.

No account, no telemetry. Everything stays on your Mac.

## Install (release zip)
1. Download `Jisei-<version>.zip` from [Releases](https://github.com/heyethan/jisei/releases) and unzip it.
2. Move `Jisei.app` to Applications. The app is not notarized (no paid Apple developer account), so the first time,
   right-click it and choose Open.
3. Install the helper once, from the unzipped folder: `sudo ./jisei install`
4. Open Jisei, add sites, hold to start.

Remove everything with `sudo ./jisei uninstall` (refused while a block is running), then delete the app.

## Build from source
Requires macOS 15 or newer, Xcode 26 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
```
swift build -c release                      # jisei (CLI) and jiseid (helper)
sudo .build/release/jisei install           # install the helper
xcodegen && xcodebuild -scheme Jisei -configuration Release -derivedDataPath .build/xcode build
open .build/xcode/Build/Products/Release/Jisei.app
```

## Tests
```
swift test                                  # unit tests, including real `pfctl -n` syntax checks
swift build --build-tests && sudo env JISEI_ROOT_TESTS=1 xcrun xctest \
  -XCTest JiseiEngineTests.RootIntegrationTests .build/debug/JiseiEngineTests.xctest   # root integration tests
```

## Configuration
No secrets or API keys. Settings live on your Mac: profiles in `~/Library/Application Support/Jisei/profiles`, block
state in the helper's root-owned state directory, the notification agent in
`~/Library/LaunchAgents/com.ethankd.jisei.agent.plist`.

## Release
`Tools/release.sh <version>` builds the app and the CLI in Release, zips them, tags `v<version>` and publishes a GitHub
release marked latest, with the matching `CHANGELOG.md` section as notes.

## Layout
- `Apps/Jisei/` SwiftUI app (plus `Jisei.icon`, the Liquid Glass app icon)
- `Sources/` Swift package: `JiseiShared` (protocol, paths), `JiseiEngine` (planner, `pf` and hosts controllers, timers),
  `JiseiDaemonCore` (helper), `JiseiClient`, `jisei` (CLI), `jiseid` (helper)
- `Tests/` unit and root integration tests
- `Tools/` leak guard, release script, git hooks
- `docs/` known limits, design spikes
- `legacy/` the original SelfControl tree, kept for reference

## Known limits
A block is hard to cancel, not impossible. A VPN, another device, or an administrator who edits system files can get
around it. See [docs/known-limits.md](docs/known-limits.md).

## Maintainer
Ethan Kiran Dsouza ([@heyethan](https://github.com/heyethan)).

## License
GPL-3.0, as required for a SelfControl fork. See `COPYING` and `NOTICE.md`.
