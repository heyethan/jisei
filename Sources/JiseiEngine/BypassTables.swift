import Foundation

/// Built-in product data for #16/#17. Only items confirmed from a primary source are listed.
/// Partial by design: unlisted resolvers and VPNs still get through (docs/known-limits.md).
enum BypassTables {
    /// Hostnames pointed at 0.0.0.0 / :: during a blocklist block when `blockEncryptedDNS` is on.
    static let encryptedDNSHostnames: [String] = [
        // Apple: "prevent DNS resolution for" these to make Private Relay unavailable on a network.
        // https://developer.apple.com/support/prepare-your-network-for-icloud-private-relay/
        "mask.icloud.com", "mask-h2.icloud.com",
        // Mozilla canary domain: Firefox turns its default-on DoH off when this does not resolve.
        // https://support.mozilla.org/kb/canary-domain-use-application-dnsnet
        "use-application-dns.net",
        // Google Public DNS DoH endpoint. https://developers.google.com/speed/public-dns/docs/doh
        "dns.google",
        // Cloudflare DoH endpoint. https://developers.cloudflare.com/1.1.1.1/encryption/dns-over-https/make-api-requests/
        "cloudflare-dns.com", "one.one.one.one",
        // Quad9. https://docs.quad9.net/services/
        "dns.quad9.net",
        // AdGuard DNS. https://adguard-dns.io/en/public-dns.html
        "dns.adguard-dns.com",
        // Cisco OpenDNS / Umbrella DoH. https://umbrella.cisco.com/?p=60303
        "dns.opendns.com", "doh.opendns.com", "dns.umbrella.com", "doh.umbrella.com",
        // NextDNS left out: no primary-source page confirmed its hostname or fixed IPs.
    ]

    /// Resolver addresses blocked on tcp/udp 443 and 853 only (DoH, DoT, DoQ, HTTP/3). Never port 53.
    static let encryptedDNSAddresses: [String] = [
        // https://developers.google.com/speed/public-dns/docs/using
        "8.8.8.8", "8.8.4.4", "2001:4860:4860::8888", "2001:4860:4860::8844",
        // https://developers.cloudflare.com/1.1.1.1/ip-addresses/
        "1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001",
        // https://docs.quad9.net/services/
        "9.9.9.9", "149.112.112.112", "2620:fe::fe", "2620:fe::9",
        // https://adguard-dns.io/en/public-dns.html
        "94.140.14.14", "94.140.15.15", "2a10:50c0::ad1:ff", "2a10:50c0::ad2:ff",
        // https://umbrella.cisco.com/?p=60303 (anycast pairs, plus the legacy doh.* hostname addresses)
        "208.67.222.222", "208.67.220.220", "2620:119:35::35", "2620:119:53::53", "146.112.41.5", "146.112.41.2",
    ]
    static let encryptedDNSPorts = [443, 853]

    /// Website names of the main consumer VPNs, so signing up mid-block is harder. Hosts file only.
    /// Each domain is the provider's own site: nordvpn.com, expressvpn.com, protonvpn.com, surfshark.com, mullvad.net.
    static let vpnSiteHostnames: [String] = [
        "nordvpn.com", "www.nordvpn.com", "expressvpn.com", "www.expressvpn.com",
        "protonvpn.com", "www.protonvpn.com", "surfshark.com", "www.surfshark.com",
        "mullvad.net", "www.mullvad.net",
    ]
}
