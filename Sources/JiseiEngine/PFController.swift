import Foundation

public enum PFError: Error, Equatable {
    case dryRunFailed(String), loadFailed(String), enableFailed(String), clearFailed(String), unreadableToken
}

/// Loads planner-built rules into one sub-anchor and enables pf by token (D2/D7).
/// Never runs `pfctl -d`, `-F states` or `-f /etc/pf.conf` (#90).
public struct PFController {
    public let anchor: String
    public let pfctl: String
    public let runner: ProcessRunner
    public let tokenFile: URL
    // Named so recovery globs on the token file ("jisei-test-pf-token.*") never match it.
    var rulesFile: URL { tokenFile.deletingLastPathComponent().appendingPathComponent("rules-" + tokenFile.lastPathComponent) }

    public init(anchor: String, pfctl: String = "/sbin/pfctl", runner: ProcessRunner, tokenFile: URL) {
        self.anchor = anchor
        self.pfctl = pfctl
        self.runner = runner
        self.tokenFile = tokenFile
    }

    private func pf(_ args: [String]) throws -> ProcessResult { try runner.run(pfctl, args, timeout: 15) }

    func storedToken() -> String? {
        guard let t = try? String(contentsOf: tokenFile, encoding: .utf8) else { return nil }
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return !s.isEmpty && s.allSatisfy(\.isNumber) ? s : nil
    }

    private func enabled() throws -> Bool { try pf(["-s", "info"]).stdout.contains("Status: Enabled") }

    /// Safe to call again with fresh rules (re-resolution, re-apply after `verify()` fails).
    public func apply(_ rules: String) throws {
        // pfctl cannot read stdin through ProcessRunner, so rules go through a 0600 file next to the token file.
        try Data(rules.utf8).write(to: rulesFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: rulesFile.path)
        let dry = try pf(["-n", "-a", anchor, "-f", rulesFile.path])
        guard dry.exitCode == 0 else { throw PFError.dryRunFailed(dry.stderr) }
        let load = try pf(["-a", anchor, "-f", rulesFile.path])
        guard load.exitCode == 0 else { throw PFError.loadFailed(load.stderr) }

        if storedToken() != nil, try enabled() { return }
        let e = try pf(["-E"])
        guard e.exitCode == 0, let token = Self.parseToken(e.stdout + "\n" + e.stderr) else {
            throw PFError.enableFailed(e.stderr)
        }
        try Data(token.utf8).write(to: tokenFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
    }

    public func clear() throws {
        let f = try pf(["-a", anchor, "-F", "all"])
        guard f.exitCode == 0 else { throw PFError.clearFailed(f.stderr) }
        if let t = storedToken() {
            let x = try pf(["-X", t])
            guard x.exitCode == 0 else { throw PFError.clearFailed(x.stderr) }
        }
        try? FileManager.default.removeItem(at: tokenFile)
        try? FileManager.default.removeItem(at: rulesFile)
    }

    /// #10: pf is enabled AND the anchor still holds as many rules as `rules` defines. Caller re-applies on false.
    public func verify(_ rules: String) throws -> Bool {
        guard try enabled() else { return false }
        let r = try pf(["-a", anchor, "-s", "rules"])
        guard r.exitCode == 0 else { return false }
        return Self.ruleCount(r.stdout) == Self.ruleCount(rules)
    }

    static func ruleCount(_ text: String) -> Int {
        text.split(separator: "\n").filter { $0.hasPrefix("block") || $0.hasPrefix("pass") }.count
    }

    static func parseToken(_ out: String) -> String? {
        for line in out.split(separator: "\n") where line.hasPrefix("Token : ") {
            let t = line.dropFirst("Token : ".count).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty, t.allSatisfy(\.isNumber) { return t }
        }
        return nil
    }
}
