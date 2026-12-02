import AppKit
import Darwin

// Usage: bench old|new [seconds] [cycles]
// Shows the perimeter glow on every screen, toggling it on/off `cycles`
// times over `seconds`, and reports main-thread CPU time and entry cost.
let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "new"
let seconds = args.count > 2 ? Double(args[2])! : 10
let cycles = args.count > 3 ? Int(args[3])! : 3

func mainThreadCPU() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            thread_info(mach_thread_self(), thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
        + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

final class Host {
    let panel: NSPanel
    let setActive: (Bool) -> Void
    init(screen: NSScreen, mode: String) {
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.setFrame(screen.frame, display: false)
        panel.contentView = view
        panel.title = "RR-610 bench \(mode)"
        if mode == "old" {
            let f = OldPerimeterParticleField(theme: .stt)
            f.setBackingScale(screen.backingScaleFactor)
            f.attach(to: view)
            setActive = { f.setActive($0, pulsing: false) }
        } else if mode == "none" {
            setActive = { _ in }
        } else {
            let f = PerimeterParticleField(theme: .stt)
            f.setBackingScale(screen.backingScaleFactor)
            f.attach(to: view)
            setActive = { f.setActive($0, pulsing: false) }
        }
        panel.orderFrontRegardless()
    }
}

var hosts: [Host] = []
var backdrops: [NSPanel] = []
if mode == "demo" {
    // Black backdrop under the glow so a recording shows only the glow,
    // never the user's windows. Entry at 2s, exit at 9s, quit at 11s.
    for screen in NSScreen.screens {
        let b = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        b.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        b.backgroundColor = .black
        b.isOpaque = true
        b.ignoresMouseEvents = true
        b.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        b.setFrame(screen.frame, display: true)
        b.orderFrontRegardless()
        backdrops.append(b)
    }
    for screen in NSScreen.screens { hosts.append(Host(screen: screen, mode: "new")) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { hosts.forEach { $0.setActive(true) } }
    DispatchQueue.main.asyncAfter(deadline: .now() + 9) { hosts.forEach { $0.setActive(false) } }
    DispatchQueue.main.asyncAfter(deadline: .now() + 11) { exit(0) }
    app.run()
}
let setupStart = CACurrentMediaTime()
for screen in NSScreen.screens { hosts.append(Host(screen: screen, mode: mode)) }
let setupMs = (CACurrentMediaTime() - setupStart) * 1000

var entryMs: [Double] = []
var maxGapMs = 0.0
var lastTick = CACurrentMediaTime()
// 120 Hz probe on the main run loop: the largest gap between ticks is the
// longest main-thread stall the glow caused (a hitch candidate).
let probe = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
    let now = CACurrentMediaTime()
    maxGapMs = max(maxGapMs, (now - lastTick) * 1000)
    lastTick = now
}

DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
    RunLoop.main.add(probe, forMode: .common)
    lastTick = CACurrentMediaTime()
    let cpu0 = mainThreadCPU()
    let wall0 = CACurrentMediaTime()
    let period = seconds / Double(cycles)
    for i in 0..<cycles {
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * period) {
            let t = CACurrentMediaTime()
            hosts.forEach { $0.setActive(true) }
            entryMs.append((CACurrentMediaTime() - t) * 1000)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * period + period * 0.85) {
            hosts.forEach { $0.setActive(false) }
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.5) {
        let cpu = mainThreadCPU() - cpu0
        let wall = CACurrentMediaTime() - wall0
        let visible = seconds * 0.85
        print(String(format: "mode=%@ screens=%d setup_ms=%.1f entry_ms=%@ main_cpu_s=%.3f wall_s=%.2f main_cpu_pct=%.1f main_ms_per_visible_s=%.1f max_runloop_gap_ms=%.1f",
                     mode, hosts.count, setupMs,
                     entryMs.map { String(format: "%.1f", $0) }.joined(separator: ","),
                     cpu, wall, cpu / wall * 100, cpu / visible * 1000, maxGapMs))
        exit(0)
    }
}
app.run()
