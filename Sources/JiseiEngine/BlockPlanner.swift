import Foundation

public enum BlockMode { case blocklist, allowlist }

/// Named fields on purpose: legacy passed these positionally and swapped them (#86).
public struct PlanOptions: Equatable {
    public var allowLocalNetworks: Bool
    public var includeCommonSubdomains: Bool
    /// #17: hosts + 443/853 pf rules for well-known DoH resolvers and iCloud Private Relay. Blocklist mode only.
    public var blockEncryptedDNS: Bool
    /// #16: hosts lines for consumer VPN websites. Blocklist mode only.
    public var blockVPNSites: Bool
    public init(allowLocalNetworks: Bool, includeCommonSubdomains: Bool, blockEncryptedDNS: Bool = true, blockVPNSites: Bool = false) {
        self.allowLocalNetworks = allowLocalNetworks
        self.includeCommonSubdomains = includeCommonSubdomains
        self.blockEncryptedDNS = blockEncryptedDNS
        self.blockVPNSites = blockVPNSites
    }
}

public struct BlockPlan: Equatable {
    public var pfRules: String      // anchor-ready text, "\n"-terminated lines
    public var hostsLines: [String] // sorted, without trailing newline
    public init(pfRules: String, hostsLines: [String]) { self.pfRules = pfRules; self.hostsLines = hostsLines }
}

/// The only place pf and hosts text is produced. Inputs are parsed `BlockEntry` values and
/// resolver output re-validated through the same parser, never client strings.
public struct BlockPlanner {
    public let resolver: Resolver
    public init(resolver: Resolver) { self.resolver = resolver }

    // ponytail: wildcard prefixes are a fixed list; DNS cannot enumerate subdomains. Extend the list if a service leaks.
    static let wildcardPrefixes = ["www", "m", "mobile", "api", "cdn", "static", "app", "login"]
    static let commonPrefixes = ["www", "m"]
    static let localNetworks = ["127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
                                "169.254.0.0/16", "::1", "fe80::/10"]
    static let infraPorts = [53, 123, 67, 68, 5353]
    static let googleRegex = try! NSRegularExpression(
        pattern: "^([a-z0-9]+\\.)*(google|youtube|picasa|sketchup|blogger|blogspot)\\.([a-z]{1,3})(\\.[a-z]{1,3})?$")

    // Legacy list (2021, with the `/240` typo fixed to /20) united with https://www.gstatic.com/ipranges/goog.json
    // as fetched 2026-12-10; exact duplicates removed (#88).
    static let googleCIDRs: [String] = [
        "104.154.0.0/15",
        "104.154.0.0/16",
        "104.196.0.0/14",
        "104.237.160.0/19",
        "107.167.160.0/19",
        "107.178.192.0/18",
        "108.170.192.0/18",
        "108.177.0.0/17",
        "108.59.80.0/20",
        "130.211.0.0/16",
        "136.107.0.0/16",
        "136.108.0.0/14",
        "136.112.0.0/12",
        "136.112.0.0/13",
        "136.120.0.0/22",
        "136.121.8.0/21",
        "136.124.0.0/15",
        "136.22.16.0/20",
        "136.22.160.0/20",
        "136.22.176.0/21",
        "136.22.184.0/23",
        "136.22.186.0/24",
        "136.22.2.0/23",
        "136.22.4.0/23",
        "136.22.8.0/21",
        "136.23.0.0/17",
        "136.64.0.0/11",
        "142.250.0.0/15",
        "146.148.0.0/17",
        "152.238.0.0/16",
        "152.239.128.0/17",
        "162.120.128.0/17",
        "162.216.148.0/22",
        "162.222.176.0/21",
        "172.102.8.0/21",
        "172.110.32.0/21",
        "172.217.0.0/16",
        "172.253.0.0/16",
        "173.194.0.0/16",
        "173.255.112.0/20",
        "177.176.0.0/16",
        "177.178.0.0/15",
        "177.208.0.0/15",
        "179.193.128.0/17",
        "179.199.0.0/17",
        "179.67.0.0/17",
        "179.69.128.0/17",
        "185.150.148.0/22",
        "186.242.0.0/17",
        "186.245.0.0/16",
        "187.126.128.0/17",
        "187.78.0.0/17",
        "187.79.0.0/17",
        "189.105.128.0/17",
        "189.106.0.0/15",
        "189.24.128.0/17",
        "189.48.0.0/16",
        "189.49.128.0/17",
        "189.70.0.0/15",
        "189.82.0.0/15",
        "191.0.128.0/17",
        "191.2.0.0/15",
        "191.212.0.0/15",
        "191.216.128.0/17",
        "191.218.0.0/17",
        "191.220.0.0/15",
        "191.40.128.0/17",
        "191.44.128.0/17",
        "191.45.128.0/17",
        "191.46.0.0/15",
        "192.104.160.0/23",
        "192.158.28.0/22",
        "192.178.0.0/15",
        "193.186.4.0/24",
        "199.192.112.0/22",
        "199.223.232.0/21",
        "199.36.154.0/23",
        "199.36.156.0/24",
        "200.226.0.0/16",
        "207.175.0.0/16",
        "207.223.160.0/20",
        "208.117.224.0/19",
        "208.65.152.0/22",
        "208.68.108.0/22",
        "208.81.188.0/22",
        "209.107.176.0/20",
        "209.85.128.0/17",
        "216.239.32.0/19",
        "216.252.220.0/22",
        "216.58.192.0/19",
        "216.73.80.0/20",
        "23.236.48.0/20",
        "23.251.128.0/19",
        "34.0.0.0/15",
        "34.128.0.0/10",
        "34.16.0.0/12",
        "34.2.0.0/16",
        "34.3.0.0/23",
        "34.3.16.0/20",
        "34.3.3.0/24",
        "34.3.32.0/19",
        "34.3.4.0/24",
        "34.3.64.0/18",
        "34.3.8.0/21",
        "34.32.0.0/11",
        "34.4.0.0/14",
        "34.64.0.0/10",
        "34.8.0.0/13",
        "35.184.0.0/13",
        "35.192.0.0/14",
        "35.196.0.0/15",
        "35.198.0.0/16",
        "35.199.0.0/17",
        "35.199.128.0/18",
        "35.200.0.0/13",
        "35.208.0.0/12",
        "35.224.0.0/12",
        "35.240.0.0/13",
        "35.252.0.0/14",
        "64.15.112.0/20",
        "64.233.160.0/19",
        "66.102.0.0/20",
        "66.249.64.0/19",
        "70.32.128.0/19",
        "72.14.192.0/18",
        "74.114.24.0/21",
        "74.125.0.0/16",
        "8.228.0.0/14",
        "8.232.0.0/14",
        "8.236.0.0/15",
        "8.34.208.0/20",
        "8.35.192.0/20",
        "8.8.4.0/24",
        "8.8.8.0/24",
        "2001:4860::/32",
        "2404:6800::/32",
        "2404:f340::/32",
        "2600:1900::/28",
        "2600:1900::/29",
        "2605:ef80::/32",
        "2606:40::/32",
        "2606:73c0::/32",
        "2607:1c0:241:40::/60",
        "2607:1c0:300::/40",
        "2607:f8b0::/32",
        "2620:11a:a000::/40",
        "2620:120:e000::/40",
        "2800:3f0::/32",
        "2a00:1450::/32",
        "2a03:ace0::/32",
        "2c0f:fb50::/32"
    ]

    // ponytail: facebook ranges are the legacy 2021 table; refresh from AS32934 when it drifts.
    static let facebookCIDRs = ["31.13.24.0/21", "31.13.64.0/18", "45.64.40.0/22", "66.220.144.0/20", "69.63.176.0/20",
                                "69.171.224.0/19", "74.119.76.0/22", "102.132.96.0/20", "103.4.96.0/22", "129.134.0.0/16",
                                "147.75.208.0/20", "157.240.0.0/16", "173.252.64.0/18", "179.60.192.0/22",
                                "185.60.216.0/22", "185.89.216.0/22", "199.201.64.0/22", "204.15.20.0/22"]

    static func isGoogle(_ host: String) -> Bool {
        googleRegex.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil
    }

    /// Hostnames (no port semantics) that an entry stands for, in a stable order.
    func hostnames(for e: BlockEntry, options: PlanOptions) -> [String] {
        switch e.target {
        case .wildcard(let base): return [base] + Self.wildcardPrefixes.map { "\($0).\(base)" }
        case .host(let h):
            var out = [h]
            guard options.includeCommonSubdomains else { return out }
            if h.hasPrefix("www.") { out.append(String(h.dropFirst(4))) }
            else { out += Self.commonPrefixes.map { "\($0).\(h)" } }
            if h.hasSuffix("twitter.com") { out.append("api.twitter.com") }
            if h.hasSuffix("netflix.com") { out += ["assets.nflxext.com", "codex.nflxext.com", "nflxext.com"] }
            return out
        default: return []
        }
    }

    /// Re-run with a fresh Resolver to pick up changed IPs (#15); the caller re-applies the result.
    public func plan(entries: [BlockEntry], mode: BlockMode, options: PlanOptions) -> BlockPlan {
        var targets: [String] = []   // "addr[/n]" + optional " port p" strings, ordered, deduped below
        var hosts = Set<String>()
        func add(_ addr: String, _ prefix: Int?, _ port: Int?) {
            var t = addr
            if let p = prefix { t += "/\(p)" }
            if let p = port { t += " port \(p)" }
            targets.append(t)
        }
        for e in entries {
            switch e.target {
            case .any: add("any", nil, e.port)
            case .ipv4(let a), .ipv6(let a): add(a, e.prefix, e.port)
            case .host, .wildcard:
                let names = hostnames(for: e, options: options)
                for n in names {
                    if Self.isGoogle(n) {
                        // allowlist: pass Google's published ranges; blocklist: hosts-level only (legacy)
                        if mode == .allowlist { Self.googleCIDRs.forEach { add($0, nil, nil) } }
                    } else {
                        for ip in resolver.resolve(n) {
                            if let r = try? BlockEntry.parse(ip) {
                                switch r.target { case .ipv4(let a), .ipv6(let a): add(a, nil, e.port); default: break }
                            }
                        }
                    }
                    if mode == .blocklist, e.port == nil { hosts.insert(n) }
                }
                if options.includeCommonSubdomains, case .host(let h) = e.target, h.hasSuffix("facebook.com") {
                    Self.facebookCIDRs.forEach { add($0, nil, nil) }
                }
            }
        }

        if mode == .blocklist {
            if options.blockEncryptedDNS {
                hosts.formUnion(BypassTables.encryptedDNSHostnames)
                for ip in BypassTables.encryptedDNSAddresses { for p in BypassTables.encryptedDNSPorts { add(ip, nil, p) } }
            }
            if options.blockVPNSites { hosts.formUnion(BypassTables.vpnSiteHostnames) }
        }

        var lines: [String] = ["# jisei ruleset"]
        let verb = mode == .allowlist ? "pass" : "block return"
        if mode == .allowlist {
            lines += ["block return out proto tcp from any to any", "block return out proto udp from any to any"]
        }
        var seen = Set<String>()
        for t in targets where seen.insert(t).inserted {
            for proto in ["tcp", "udp"] { lines.append("\(verb) out proto \(proto) from any to \(t)") }
        }
        if mode == .allowlist {
            if options.allowLocalNetworks {
                for n in Self.localNetworks { for proto in ["tcp", "udp"] { lines.append("pass out proto \(proto) from any to \(n)") } }
            }
            for p in Self.infraPorts { for proto in ["udp", "tcp"] { lines.append("pass out proto \(proto) from any to any port \(p)") } }
        }
        let hostsLines = hosts.sorted().flatMap { ["0.0.0.0\t\($0)", "::\t\($0)"] }
        return BlockPlan(pfRules: lines.joined(separator: "\n") + "\n", hostsLines: hostsLines)
    }
}
