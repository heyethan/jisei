import Foundation

public enum BlockStatus: Equatable {
    case none
    case active(remaining: TimeInterval)
    case expired
    /// State files unreadable: caller keeps the block in force (fail-strict).
    case unreadable
}

/// Computes remaining block time from a `Clock` and a `StateStore`, checkpointing on every call.
///
/// Same boot: only monotonic elapsed time counts; wall-clock changes are ignored.
/// New boot: monotonic time is meaningless across boots, so the time between the last
/// checkpoint and now is unverifiable and is NOT credited. The block resumes with the
/// remaining time it had at the last checkpoint, i.e. any unexplained gap EXTENDS the block
/// by that gap (fail-strict). A long power-off therefore extends a block by its length.
/// A wall clock earlier than last-seen never shortens the block, and last-seen never moves back.
public struct TimerKeeper {
    let clock: Clock
    let store: StateStore

    public init(clock: Clock, store: StateStore) {
        self.clock = clock
        self.store = store
    }

    public func start(duration: TimeInterval, meta: Data? = nil) throws {
        try store.save(BlockState(endWall: clock.wall + duration, remaining: duration,
                                  lastSeenWall: clock.wall, lastMonotonic: clock.monotonic, bootID: clock.bootID, meta: meta))
    }

    public func status() throws -> BlockStatus {
        switch store.load() {
        case .none: return .none
        case .unreadable: return .unreadable
        case .state(let s):
            let remaining: TimeInterval
            if s.bootID == clock.bootID {
                remaining = s.remaining - max(0, clock.monotonic - s.lastMonotonic)
            } else {
                remaining = s.remaining
            }
            let left = max(0, remaining)
            let seen = max(s.lastSeenWall, clock.wall)
            try store.save(BlockState(endWall: seen + left, remaining: left, lastSeenWall: seen,
                                      lastMonotonic: clock.monotonic, bootID: clock.bootID, meta: s.meta))
            return left > 0 ? .active(remaining: left) : .expired
        }
    }
}
