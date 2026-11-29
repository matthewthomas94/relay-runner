import Foundation
import os

/// RR-561: signpost intervals around the waits a user feels (launch, talking,
/// the chat, switching, connecting), so a speed pass can measure them on a
/// phone. They land in Instruments' Points of Interest track (Time Profiler
/// records it) under the app's subsystem, and carry names only, never text.
/// `ios/README.md`, "Measuring speed", lists them.
public enum RelayPerf {
    public static let signposter = OSSignposter(subsystem: "com.relayrunner.remote", category: .pointsOfInterest)

    public static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        signposter.beginInterval(name)
    }

    public static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    /// Times synchronous work.
    public static func measure<T>(_ name: StaticString, _ work: () throws -> T) rethrows -> T {
        try signposter.withIntervalSignpost(name, around: work)
    }

    /// An interval from now (or from `state`, begun earlier) until the main
    /// run loop has laid out and committed the frame the caller's change
    /// produces: what a tap costs on the main thread before anything moves.
    /// `then` runs as it ends.
    @MainActor
    public static func untilFrame(_ name: StaticString, from state: OSSignpostIntervalState? = nil,
                                  then: (() -> Void)? = nil) {
        let state = state ?? signposter.beginInterval(name)
        // After Core Animation's own commit observer (order 2 000 000).
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue,
                                                          false, CFIndex.max) { _, _ in
            signposter.endInterval(name, state)
            then?()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Milliseconds since this process was created, for the launch event.
    public static func millisecondsSinceProcessStart() -> Int {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0 else { return -1 }
        let started = info.kp_proc.p_starttime
        var now = timeval()
        gettimeofday(&now, nil)
        return (now.tv_sec - started.tv_sec) * 1000 + Int(now.tv_usec - started.tv_usec) / 1000
    }
}
