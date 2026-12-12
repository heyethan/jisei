# Known limits

A Jisei block is hard to cancel, not impossible. Like SelfControl, it works on the Mac it runs on and covers what it can see.

## What it blocks
- **By address (pf):** while a block runs, Jisei resolves each blocked name to IP addresses and makes the packet filter reject traffic to them.
- **By name (hosts):** blocked names also go into `/etc/hosts` pointing at nothing.
- **Encrypted DNS (on by default for blocklist blocks):** the hosts file also covers iCloud Private Relay's opt-out names, Firefox's DoH canary name, and the DoH hostnames of Google, Cloudflare, Quad9, AdGuard and OpenDNS. pf rejects tcp/udp ports 443 and 853 to those resolvers' addresses. Port 53 is never touched, so normal DNS keeps working. Turn it off with `--no-encrypted-dns-block`. Servers named by a system encrypted-DNS profile (`/Library/Managed Preferences/com.apple.dnsSettings.managed.plist`, also per user) are left unblocked, and the preview and status say so; app-installed DNS settings (NEDNSSettings) are not read.
- **VPN websites (opt in):** `--block-vpn-sites` hosts-blocks the websites of a few big VPN providers, so signing up mid-block is harder.

## What can still get around it
- **A VPN or proxy that is already connected.** Its traffic leaves inside a tunnel, so pf never sees the destination. Jisei checks every 15 seconds and `jisei status` warns when it sees a connected VPN, a tunnel default route, or a system proxy. It does not disconnect anything.
- **Other devices.** Your phone, tablet and other computers are not covered.
- **Virtual machines** that use their own network stack.
- **DoH or DoT to a resolver that is not on the list.** The list is short and fixed (NextDNS and others are not on it), and a new resolver will not be on it.
- **An administrator.** Anyone with sudo can stop the daemon and edit pf and hosts. Jisei re-applies its rules every 15 seconds and refuses to stop early through its own commands, but root can always win.
- **Shared addresses.** A blocked site on a shared CDN address can leave other sites on that address blocked too. A site that moves to a new address mid-block stays reachable until the next re-check (every 15 seconds) finds it, and a name that cannot be looked up is not blocked by address.
- **Names Jisei does not know.** A site reachable under a hostname you did not list is not blocked by name. Wildcard entries cover a fixed set of common prefixes, not every subdomain.

In allowlist mode everything not listed is blocked, so most of the above (DoH, VPN sign-ups) cannot be reached in the first place, but an already-connected tunnel can still carry traffic.
