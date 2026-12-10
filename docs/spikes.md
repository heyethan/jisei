# Step 0 spikes

| Spike | Date | Result | Notes |
|---|---|---|---|
| S9 build chain | 2026-12-10 | PASS | SwiftPM: separate ObjC target (`publicHeadersPath: include`) imported by a Swift target builds and tests on Swift 6.4.2. Needs `swift-tools-version:6.0` for `.macOS(.v15)`; `swiftLanguageModes: [.v5]`. XcodeGen 2.x: app + `tool` target embedded via `copy: {destination: executables}` lands at `Contents/MacOS/<daemon>`; a post-build script copies the launchd plist to `Contents/Library/LaunchDaemons/`. Built ad-hoc (`CODE_SIGN_IDENTITY: "-"`). |
| S1 free-cert SMAppService daemon | 2026-12-10 | DROPPED | Owner decision: no Apple ID. Install via `sudo jisei install` + `/Library/LaunchDaemons` plist; IPC via root-owned Unix socket with peer-credential check. |
| S2 pf anchor strategy | | PENDING | Blocked on G1 (uninstall SelfControl) and cached sudo. |
