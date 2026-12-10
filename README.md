# Jisei

Jisei is a free, open-source blocker for Mac. You pick a list of sites, set a timer, and start a block.
Once it starts, it can't be undone until the timer ends. It is a fork of [SelfControl](https://github.com/SelfControlApp/selfcontrol).

Status: early development. Nothing here is released yet.

## Principles
- Free and open source (GPL-3.0). No account, no telemetry, all data stays on your Mac.
- Same strength as SelfControl, with its known bugs fixed.

## Known limits
A block is hard to cancel, not impossible. A VPN, another device, or an administrator who edits system files can get around it. See [docs/known-limits.md](docs/known-limits.md) for what Jisei covers and what it does not.

## Build from source
Requires macOS 15 or newer and Xcode. Downloads of this app are not notarized by Apple (no paid developer account), so macOS will warn before first launch.
```
swift test
```

## Layout
`legacy/` is the original SelfControl tree, being replaced. `Sources/` and `Tests/` hold the new Swift code.

## License
GPL-3.0, see `COPYING` and `NOTICE.md`.
