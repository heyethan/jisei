import Foundation
import JiseiShared

/// Flags shared by `start`, `profile save` and `schedule add`. Unset means "keep the profile's value".
public struct Flags {
    public var duration: Int?, until: String?, profile: String?, days: String?, at: String?, yes = false
    public var mode: Mode?, local: Bool?, subs: Bool?, encDNS: Bool?, vpn: Bool?, delay: Int?, strictness: Strictness?
    public var positionals: [String] = []

    public init(_ a: [String]) throws {
        var i = 0
        func value() throws -> String { i += 1; guard i < a.count else { throw CLIError("\(a[i - 1]) needs a value") }; return a[i] }
        func mins() throws -> Int {
            guard let m = Double(try value()), m > 0, m <= 24 * 60 else { throw CLIError("expected minutes between 1 and 1440") }
            guard m >= 1 else { throw CLIError("minimum is 1 minute (60 seconds)") }
            return Int((m * 60).rounded())
        }
        while i < a.count {
            switch a[i] {
            case "--duration": duration = try mins()
            case "--emergency-delay": delay = try mins()
            case "--until": until = try value()
            case "--profile": profile = try value()
            case "--days": days = try value()
            case "--at": at = try value()
            case "--strictness":
                guard let s = Strictness(rawValue: try value()) else { throw CLIError("--strictness is locked or gentle") }
                strictness = s
            case "--yes": yes = true
            case "--allowlist": mode = .allowlist
            case "--allow-local": local = true
            case "--common-subdomains": subs = true
            case "--no-encrypted-dns-block": encDNS = false
            case "--block-vpn-sites": vpn = true
            default:
                if a[i].hasPrefix("-") && a[i] != "-" { throw CLIError("unknown option \(a[i])") }
                positionals.append(a[i])
            }
            i += 1
        }
    }

    /// Flags on top of a profile's (or the default) mode and options.
    public func apply(to p: Profile) -> Profile {
        var p = p
        if let mode { p.mode = mode }
        if let local { p.options.allowLocalNetworks = local }
        if let subs { p.options.includeCommonSubdomains = subs }
        if let encDNS { p.options.blockEncryptedDNS = encDNS }
        if let vpn { p.options.blockVPNSites = vpn }
        if let delay { p.options.emergencyDelaySeconds = delay }
        if let strictness { p.options.strictness = strictness }
        return p
    }
}
