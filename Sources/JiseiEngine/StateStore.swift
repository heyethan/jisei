import Foundation

public struct BlockState: Codable, Equatable {
    public var endWall: Date
    public var remaining: TimeInterval
    public var lastSeenWall: Date
    public var lastMonotonic: TimeInterval
    public var bootID: String
    /// Opaque daemon payload (entries, mode, options) so a reboot can re-plan; TimerKeeper carries it through.
    public var meta: Data?

    public init(endWall: Date, remaining: TimeInterval, lastSeenWall: Date, lastMonotonic: TimeInterval, bootID: String, meta: Data? = nil) {
        self.endWall = endWall
        self.remaining = remaining
        self.lastSeenWall = lastSeenWall
        self.lastMonotonic = lastMonotonic
        self.bootID = bootID
        self.meta = meta
    }
}

public enum LoadResult: Equatable {
    case state(BlockState)
    /// No copy exists on disk: no block was ever started.
    case none
    /// At least one copy exists but none decodes. Fail-strict: the caller must treat
    /// this as "a block may be active" and must not clear it; it is not the same as `.none`.
    case unreadable
}

/// Two copies of the block state, each written atomically. In production the paths are root-owned.
public struct StateStore {
    public let paths: [URL]

    public init(paths: [URL]) { self.paths = paths }

    public func save(_ state: BlockState) throws {
        let data = try JSONEncoder().encode(state)
        for p in paths { try data.write(to: p, options: .atomic) }
    }

    /// One bad/missing copy: use the other. Both valid but different (crash between the
    /// two writes): use the one seen most recently.
    public func load() -> LoadResult {
        var anyPresent = false
        var valid: [BlockState] = []
        for p in paths {
            guard let data = try? Data(contentsOf: p) else { continue }
            anyPresent = true
            if let s = try? JSONDecoder().decode(BlockState.self, from: data) { valid.append(s) }
        }
        if let best = valid.max(by: { $0.lastSeenWall < $1.lastSeenWall }) { return .state(best) }
        return anyPresent ? .unreadable : .none
    }
}
