import Foundation

public enum Mode: String, Codable { case blocklist, allowlist }

/// locked: emergency exit after the default 1 h delay. gentle: 2 min. Same phrase either way.
public enum Strictness: String, Codable { case locked, gentle }

/// Names of profiles and schedules.
public func isValidName(_ s: String) -> Bool {
    (1...64).contains(s.count) && s.first != " " && s.last != " " && s.utf8.allSatisfy { ($0 | 0x20 >= 97 && $0 | 0x20 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 32 || $0 == 95 || $0 == 45 }
}

/// A recurring block. `weekdays` use Foundation numbering (1 = Sunday ... 7 = Saturday); `start` is local "HH:MM", 24 h.
public struct Schedule: Codable, Equatable {
    public var name: String, weekdays: [Int], start: String, durationSeconds: Int
    public var entries: [String], mode: Mode, options: Options
    public init(name: String, weekdays: [Int], start: String, durationSeconds: Int, entries: [String], mode: Mode, options: Options) {
        self.name = name; self.weekdays = weekdays; self.start = start; self.durationSeconds = durationSeconds
        self.entries = entries; self.mode = mode; self.options = options
    }
}

public struct Options: Codable, Equatable {
    public var strictness: Strictness
    public var allowLocalNetworks: Bool
    public var includeCommonSubdomains: Bool
    /// Seconds the emergency exit must wait; fixed at block start. nil = daemon default (1 h).
    public var emergencyDelaySeconds: Int?
    /// Default on: block well-known DoH resolvers and iCloud Private Relay (blocklist mode).
    public var blockEncryptedDNS: Bool
    /// Default off: hosts-block the main consumer VPN websites (blocklist mode).
    public var blockVPNSites: Bool
    public init(allowLocalNetworks: Bool = false, includeCommonSubdomains: Bool = false, emergencyDelaySeconds: Int? = nil,
                blockEncryptedDNS: Bool = true, blockVPNSites: Bool = false, strictness: Strictness = .locked) {
        self.strictness = strictness
        self.blockEncryptedDNS = blockEncryptedDNS
        self.blockVPNSites = blockVPNSites
        self.allowLocalNetworks = allowLocalNetworks
        self.includeCommonSubdomains = includeCommonSubdomains
        self.emergencyDelaySeconds = emergencyDelaySeconds
    }
    enum K: String, CodingKey { case allowLocalNetworks, includeCommonSubdomains, emergencyDelaySeconds, blockEncryptedDNS, blockVPNSites, strictness }
    public init(from d: Decoder) throws {
        try rejectUnknownFields(d, allowed: Set(["allowLocalNetworks", "includeCommonSubdomains", "emergencyDelaySeconds", "blockEncryptedDNS", "blockVPNSites", "strictness"]))
        let c = try d.container(keyedBy: K.self)
        allowLocalNetworks = try c.decode(Bool.self, forKey: .allowLocalNetworks)
        includeCommonSubdomains = try c.decode(Bool.self, forKey: .includeCommonSubdomains)
        emergencyDelaySeconds = try c.decodeIfPresent(Int.self, forKey: .emergencyDelaySeconds)
        // absent in state written before P1.7
        blockEncryptedDNS = try c.decodeIfPresent(Bool.self, forKey: .blockEncryptedDNS) ?? true
        blockVPNSites = try c.decodeIfPresent(Bool.self, forKey: .blockVPNSites) ?? false
        strictness = try c.decodeIfPresent(Strictness.self, forKey: .strictness) ?? .locked
    }
}

/// There is deliberately no shorten / stop / remove request.
public enum Request: Codable, Equatable {
    case status
    case startBlock(entries: [String], mode: Mode, options: Options, durationSeconds: Int)
    /// Validates and plans exactly like startBlock, applies nothing.
    case previewBlock(entries: [String], mode: Mode, options: Options, durationSeconds: Int)
    case extendBlock(seconds: Int)
    case addSchedule(Schedule)
    case listSchedules
    case removeSchedule(name: String)
    case addEntries([String])
    case requestEmergencyExit
    case confirmEmergencyExit(phrase: String)

    enum K: String, CodingKey { case op, entries, mode, options, durationSeconds, seconds, phrase, name }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        let op = try c.decode(String.self, forKey: .op)
        func only(_ keys: String...) throws { try rejectUnknownFields(d, allowed: Set(keys + ["op"])) }
        switch op {
        case "status": try only(); self = .status
        case "startBlock":
            try only("entries", "mode", "options", "durationSeconds")
            self = .startBlock(entries: try c.decode([String].self, forKey: .entries), mode: try c.decode(Mode.self, forKey: .mode),
                               options: try c.decode(Options.self, forKey: .options), durationSeconds: try c.decode(Int.self, forKey: .durationSeconds))
        case "previewBlock":
            try only("entries", "mode", "options", "durationSeconds")
            self = .previewBlock(entries: try c.decode([String].self, forKey: .entries), mode: try c.decode(Mode.self, forKey: .mode),
                                 options: try c.decode(Options.self, forKey: .options), durationSeconds: try c.decode(Int.self, forKey: .durationSeconds))
        case "addSchedule":
            try only("name", "weekdays", "start", "durationSeconds", "entries", "mode", "options")
            self = .addSchedule(try Schedule(from: d))
        case "listSchedules": try only(); self = .listSchedules
        case "removeSchedule": try only("name"); self = .removeSchedule(name: try c.decode(String.self, forKey: .name))
        case "extendBlock": try only("seconds"); self = .extendBlock(seconds: try c.decode(Int.self, forKey: .seconds))
        case "addEntries": try only("entries"); self = .addEntries(try c.decode([String].self, forKey: .entries))
        case "requestEmergencyExit": try only(); self = .requestEmergencyExit
        case "confirmEmergencyExit": try only("phrase"); self = .confirmEmergencyExit(phrase: try c.decode(String.self, forKey: .phrase))
        default: throw DecodingError.dataCorruptedError(forKey: .op, in: c, debugDescription: "unknown op")
        }
    }

    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        switch self {
        case .status: try c.encode("status", forKey: .op)
        case .startBlock(let entries, let mode, let options, let dur):
            try c.encode("startBlock", forKey: .op); try c.encode(entries, forKey: .entries); try c.encode(mode, forKey: .mode)
            try c.encode(options, forKey: .options); try c.encode(dur, forKey: .durationSeconds)
        case .previewBlock(let entries, let mode, let options, let dur):
            try c.encode("previewBlock", forKey: .op); try c.encode(entries, forKey: .entries); try c.encode(mode, forKey: .mode)
            try c.encode(options, forKey: .options); try c.encode(dur, forKey: .durationSeconds)
        case .addSchedule(let s): try c.encode("addSchedule", forKey: .op); try s.encode(to: e)
        case .listSchedules: try c.encode("listSchedules", forKey: .op)
        case .removeSchedule(let n): try c.encode("removeSchedule", forKey: .op); try c.encode(n, forKey: .name)
        case .extendBlock(let s): try c.encode("extendBlock", forKey: .op); try c.encode(s, forKey: .seconds)
        case .addEntries(let en): try c.encode("addEntries", forKey: .op); try c.encode(en, forKey: .entries)
        case .requestEmergencyExit: try c.encode("requestEmergencyExit", forKey: .op)
        case .confirmEmergencyExit(let p): try c.encode("confirmEmergencyExit", forKey: .op); try c.encode(p, forKey: .phrase)
        }
    }
}

public struct Response: Codable, Equatable {
    public var ok: Bool
    public var error: String?
    /// "none" or "active"
    public var state: String
    public var remainingSeconds: Double?
    public var mode: Mode?
    public var entryCount: Int?
    /// The active block's entries as the daemon holds them (status only); nil from older daemons or when idle.
    public var entries: [String]?
    /// nil = no emergency exit requested; 0 = can be confirmed now.
    public var emergencyReadyInSeconds: Double?
    /// Bypass warnings (VPN, proxy) seen during the block. Empty when none.
    public var warnings: [String]
    /// Real end of the block (or of the previewed block), Unix seconds.
    public var endsAt: Double?
    public var strictness: Strictness?
    /// Preview only.
    public var pfRuleCount: Int?
    public var hostsLineCount: Int?
    public var schedules: [Schedule]

    public init(ok: Bool, error: String? = nil, state: String = "none", remainingSeconds: Double? = nil,
                mode: Mode? = nil, entryCount: Int? = nil, emergencyReadyInSeconds: Double? = nil, warnings: [String] = [],
                endsAt: Double? = nil, strictness: Strictness? = nil, pfRuleCount: Int? = nil, hostsLineCount: Int? = nil, schedules: [Schedule] = [], entries: [String]? = nil) {
        self.entries = entries
        self.endsAt = endsAt; self.strictness = strictness; self.pfRuleCount = pfRuleCount; self.hostsLineCount = hostsLineCount; self.schedules = schedules
        self.warnings = warnings
        self.ok = ok; self.error = error; self.state = state; self.remainingSeconds = remainingSeconds
        self.mode = mode; self.entryCount = entryCount; self.emergencyReadyInSeconds = emergencyReadyInSeconds
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        state = try c.decode(String.self, forKey: .state)
        remainingSeconds = try c.decodeIfPresent(Double.self, forKey: .remainingSeconds)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode)
        entryCount = try c.decodeIfPresent(Int.self, forKey: .entryCount)
        entries = try c.decodeIfPresent([String].self, forKey: .entries)
        emergencyReadyInSeconds = try c.decodeIfPresent(Double.self, forKey: .emergencyReadyInSeconds)
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []   // older daemon
        endsAt = try c.decodeIfPresent(Double.self, forKey: .endsAt)
        strictness = try c.decodeIfPresent(Strictness.self, forKey: .strictness)
        pfRuleCount = try c.decodeIfPresent(Int.self, forKey: .pfRuleCount)
        hostsLineCount = try c.decodeIfPresent(Int.self, forKey: .hostsLineCount)
        schedules = try c.decodeIfPresent([Schedule].self, forKey: .schedules) ?? []
    }
    public static func fail(_ message: String) -> Response { Response(ok: false, error: message) }
}

public enum Constants {
    /// Typed in full by the user to leave a block early, after the delay (#46).
    public static let emergencyPhrase = "I am ending this block early and I accept that"
}

struct AnyKey: CodingKey {
    var stringValue: String; var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Codable ignores unknown keys by default; the daemon input contract (D5) does not.
func rejectUnknownFields(_ d: Decoder, allowed: Set<String>) throws {
    let c = try d.container(keyedBy: AnyKey.self)
    if let bad = c.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
        throw DecodingError.dataCorruptedError(forKey: bad, in: c, debugDescription: "unknown field")
    }
}
