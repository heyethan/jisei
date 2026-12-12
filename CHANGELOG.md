# Changelog

All notable changes to Jisei. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.1] - 2026-12-12

### Fixed
- Blocks with thousands of IP entries failed to start (pfctl timed out); rules now use pf tables, so a 10,000-entry
  block loads in about a second.
- The helper re-applied pf rules on every tick because its self-check miscounted rules pfctl had optimised, and because
  re-resolving blocked domains picked up Jisei's own `0.0.0.0` / `::` hosts lines. The check now compares pf tables,
  and logs why when something really differs.
- With a system encrypted-DNS profile (for example Cloudflare 1.1.1.1), a block cut off all name resolution and macOS
  stayed unable to resolve names afterwards. Those servers are now left unblocked (with a warning), and the DNS
  service is restarted when a block ends.
- Any local user could crash the helper by hanging up before its reply (SIGPIPE); a slow client could lock out all
  others, including emergency exit.
- A hosts file with a non-UTF-8 byte, a stray `# BEGIN JISEI` line or Windows line endings could lose user lines or
  leave the block behind; a file without a final newline now round-trips byte for byte.
- `status` failed for very large blocks; a stale pf token after a reboot made clean-up retry forever; `jisei install`
  could fail when reinstalling.
- `--days` accepted typos (`mon-fri` meant Monday only); sub-minute durations, signed schedule times and IPv6 zone IDs
  were accepted; `--until` could end a second early; `example.com.` was rejected; a Notepad byte-order mark dropped the
  first imported entry; profile names differing only in case overwrote each other; blank names were accepted.
- Blocking `notfacebook.com` also blocked Facebook (subdomain matching had no label boundary); allowing
  `google.com:443` allowed every port.
- App: warnings on the running screen were cut off; large site counts broke the "+N" badge; Hold to Start was hard to
  read in dark mode; low-contrast helper text; long entries wrapped across many lines; punycode and IP entries had
  meaningless letters; the blocklist layout jumped when search appeared.

### Changed
- Very wide ranges (`0.0.0.0/0`, `::/0`, IPv4 shorter than /8, IPv6 shorter than /16) in a blocklist now come with a
  warning before the block starts.
- The CLI says the helper "did not answer in time" instead of suggesting a reinstall when it is just busy.
- Seeded stress and edge-case tests across the engine, protocol, sockets, daemon and CLI.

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
