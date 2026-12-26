import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt

/// Holds or releases the idle-sleep assertion. Only for a user who set `keep_awake` (#18).
public protocol PowerAssertion: AnyObject, Sendable {
    var isHeld: Bool { get }
    func setHeld(_ held: Bool)
}

/// `kIOPMAssertionTypePreventUserIdleSystemSleep`, the same kind `caffeinate -i` takes. The
/// system drops it when this process exits, so a crash never leaves the machine awake.
public final class IOKitPowerAssertion: PowerAssertion, @unchecked Sendable {
    public static let name = "che-container-mcp: container job running"

    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var held = false

    public init() {}

    public var isHeld: Bool { lock.lock(); defer { lock.unlock() }; return held }

    public func setHeld(_ wanted: Bool) {
        lock.lock(); defer { lock.unlock() }
        if wanted && !held {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     Self.name as CFString, &id)
            if result == kIOReturnSuccess {
                assertionID = id
                held = true
            } else {
                FileHandle.standardError.write(Data("[che-container-mcp] could not take the sleep assertion (\(result))\n".utf8))
            }
        } else if !wanted && held {
            IOPMAssertionRelease(assertionID)
            held = false
        }
    }

    deinit { if held { IOPMAssertionRelease(assertionID) } }
}

/// How long the Mac has been asleep since it started, from the system's own clocks. Read when a job starts and again when
/// its end is seen, it says whether the Mac slept in between. Nothing has to run or watch meanwhile (#18).
public struct HostSleep: Codable, Equatable, Sendable {
    /// Which start of the system this belongs to.
    public var boot: String
    /// Seconds asleep since then.
    public var asleep: TimeInterval
    /// When the last sleep began. Not saved: only the moment of reading counts.
    public var lastSleptAt: Date?

    enum CodingKeys: String, CodingKey { case boot, asleep }

    public init(boot: String, asleep: TimeInterval, lastSleptAt: Date?) {
        self.boot = boot
        self.asleep = asleep
        self.lastSleptAt = lastSleptAt
    }

    public static func current() -> HostSleep {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        // One clock runs on while the Mac sleeps and the other one stops.
        let stopped = mach_absolute_time(), running = mach_continuous_time()
        let ticks = running > stopped ? running - stopped : 0
        var slept = timeval()
        var size = MemoryLayout<timeval>.size
        let known = sysctlbyname("kern.sleeptime", &slept, &size, nil, 0) == 0 && slept.tv_sec > 0
        return HostSleep(boot: bootSession(), asleep: Double(ticks) * Double(base.numer) / Double(base.denom) / 1e9,
                         lastSleptAt: known ? Date(timeIntervalSince1970: TimeInterval(slept.tv_sec)) : nil)
    }

    /// Not the time of the start: that one moves when the clock of the Mac is set.
    private static func bootSession() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}
