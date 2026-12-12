import Foundation

/// L5: the encrypted-DNS servers the OS itself is configured to use (managed DNSSettings profiles).
/// Blocking these kills all name resolution, so the planner leaves them out of the encrypted-DNS block.
/// NEDNSSettings (app-installed DNS proxies) are not read: they live in the NetworkExtension database, not a plist we can parse safely.
public struct SystemDNS: Equatable {
    public var addresses: [String] = [], hostnames: [String] = []
    public init(addresses: [String] = [], hostnames: [String] = []) { self.addresses = addresses; self.hostnames = hostnames }
    public var isEmpty: Bool { addresses.isEmpty && hostnames.isEmpty }

    public static let managedDir = "/Library/Managed Preferences"
    static let file = "com.apple.dnsSettings.managed.plist"

    /// Reads `<dir>/<file>` and `<dir>/<user>/<file>`. Unreadable or malformed files are skipped.
    public static func encryptedServers(in dir: String = managedDir) -> SystemDNS {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: dir)
        let subs = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        var out = SystemDNS()
        for url in [base.appendingPathComponent(file)] + subs.map({ base.appendingPathComponent($0).appendingPathComponent(file) }) {
            guard let d = try? Data(contentsOf: url) else { continue }
            let s = parse(d)
            out.addresses += s.addresses.filter { !out.addresses.contains($0) }
            out.hostnames += s.hostnames.filter { !out.hostnames.contains($0) }
        }
        return out
    }

    /// DNSSettings { DNSProtocol HTTPS|TLS, ServerAddresses [...], ServerURL / ServerName }. Everything is re-validated.
    static func parse(_ data: Data) -> SystemDNS {
        guard let top = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let d = top["DNSSettings"] as? [String: Any], ["HTTPS", "TLS"].contains(d["DNSProtocol"] as? String) else { return SystemDNS() }
        var out = SystemDNS()
        for a in d["ServerAddresses"] as? [String] ?? [] {
            if let e = try? BlockEntry.parse(a), e.prefix == nil, e.port == nil {
                switch e.target { case .ipv4(let x), .ipv6(let x): if !out.addresses.contains(x) { out.addresses.append(x) }; default: break }
            }
        }
        let names = [(d["ServerURL"] as? String).flatMap { URLComponents(string: $0)?.host }, d["ServerName"] as? String]
        for n in names.compactMap({ $0?.lowercased() }) where BlockEntry.isValidHostname(n) && !out.hostnames.contains(n) { out.hostnames.append(n) }
        return out
    }
}
