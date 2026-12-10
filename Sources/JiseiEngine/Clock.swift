import Foundation

/// Time source. Tamper tests use `FakeClock`; nothing ever changes the system clock.
public protocol Clock: AnyObject {
    /// Continuous monotonic seconds: keeps counting across sleep, resets at reboot.
    var monotonic: TimeInterval { get }
    /// Wall-clock time. The user can change this, so it is never trusted on its own.
    var wall: Date { get }
    /// Identifies the current boot (`kern.bootsessionuuid`).
    var bootID: String { get }
}

public final class SystemClock: Clock {
    public init() {}

    public var monotonic: TimeInterval {
        // CLOCK_MONOTONIC on macOS is mach_continuous_time (counts across sleep).
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
    }

    public var wall: Date { Date() }

    public var bootID: String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buf, &size, nil, 0) == 0 else { return "" }
        return String(cString: buf)
    }
}

/// Test clock. `advance` is normal passage of time (wall and monotonic together).
public final class FakeClock: Clock {
    public private(set) var monotonic: TimeInterval = 0
    public private(set) var wall: Date
    public private(set) var bootID: String

    public init(wall: Date = Date(timeIntervalSince1970: 1_800_000_000), bootID: String = "boot-1") {
        self.wall = wall
        self.bootID = bootID
    }

    public func advance(_ seconds: TimeInterval) { monotonic += seconds; wall += seconds }
    /// Machine asleep: the continuous clock and wall both keep counting.
    public func sleep(_ seconds: TimeInterval) { advance(seconds) }
    /// User sets the clock; monotonic is unaffected. Negative = backwards.
    public func jumpWall(by seconds: TimeInterval) { wall += seconds }
    /// Power off for `offFor` seconds, then boot: new boot id, monotonic restarts.
    public func reboot(offFor: TimeInterval = 0, newBootID: String? = nil) {
        wall += offFor
        monotonic = 0
        bootID = newBootID ?? UUID().uuidString
    }
}
