# Changelog

All notable changes to Jisei. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-11
First release.

### Added
- Root helper (`jiseid`) and CLI (`jisei`): blocklist and allowlist blocks enforced through `/etc/hosts` and a `pf`
  anchor under `com.apple/jisei`, installed with `sudo jisei install`, no Apple ID needed.
- Tamper repair while a block runs: hosts edits, anchor flushes and `pfctl -d` are undone within seconds; the helper
  survives `kill -9` and keeps the block.
- Encrypted-DNS blocking on by default (DoH hosts and resolver ports 443/853); VPN and proxy warnings.
- Profiles, bulk import with a report, `--until` times, a start preview, locked or gentle strictness, and schedules.
- Emergency exit after a one-hour wait and a typed sentence.
- SwiftUI app for macOS 26 with Liquid Glass: hold-to-start pill, tick-ruler duration control with presets, blocklist
  with multi-select, quick add and import, extend and add screens, and a running screen where the self-hold figure
  drains as the block runs.
- Thermal colour system: durations run cold blue → cyan → amber → orange → red on the ruler, presets and home wash;
  during a block the figure and wash cool toward blue as time runs out.
- Settings (⌘,) with a Dock icon picker: Automatic, Graphite, Dark, Tinted, Tinted Dark, Clear, Clear Dark.
- While a block runs, the app and menu-bar panel show the sites the helper is actually blocking.
- Menu-bar mark while a block runs, with a countdown and blocked-sites panel.
- Notifications when a block starts and ends, from a background agent, even with the app closed.
- Jisei brand: self-hold mark, Liquid Glass app icon, wordmark and brand guide.

### Fixed (from SelfControl)
- Schedules no longer skip one-minute blocks; stale firewall anchors are cleaned up; the block survives helper restarts.
