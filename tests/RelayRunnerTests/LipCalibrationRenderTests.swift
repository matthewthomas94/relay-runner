import AVFoundation
import RelayAgentOrb
import SwiftUI
import XCTest
@testable import relay_runner
@testable import TrueWhisper

/// RR-665: draws the calibration screen and its Settings row in every state,
/// for a look beside the approved Figma frames. Set
/// RELAY_LIP_CALIBRATION_RENDER_DIR to a folder for the pictures, and
/// RELAY_LIP_CALIBRATION_CLIP to a video of a face to film the person
/// following it as well. The binary is found as in `LipCalibrationTests`.
@MainActor
final class LipCalibrationRenderTests: XCTestCase {
    private var output: URL!

    override func setUp() async throws {
        guard let path = ProcessInfo.processInfo.environment["RELAY_LIP_CALIBRATION_RENDER_DIR"] else {
            throw XCTSkip("Set RELAY_LIP_CALIBRATION_RENDER_DIR to draw the lip calibration")
        }
        output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    /// relay-lipread's part of the protocol, as far as the screen needs it.
    private final class Service: LipReadingTransport {
        var onEvent: (([String: Any]) -> Void)?
        var onClose: (() -> Void)?
        private(set) var asked = 0
        func start() throws {}
        func send(request: [String: Any]) { asked = request["id"] as? Int ?? asked }
        func send(frame: SentenceFrame) {}
        func stop() {}
    }

    private final class NoCamera: SentenceFrameSource {
        var onFrame: ((SentenceFrame) -> Void)?
        var isRunning = false
        func start() throws {}
        func stop() {}
    }

    private func calibration() async throws -> LipCalibration {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bin = ProcessInfo.processInfo.environment["RELAY_RUST_BIN_DIR"] ?? repository.appendingPathComponent("rust/target/debug").path
        let suite = "rr665-render-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let calibration = LipCalibration(environment: .init(
            binary: URL(fileURLWithPath: bin).appendingPathComponent("relay-lipread"),
            variables: ["RELAY_LIPREAD_CALIBRATION_DIR": NSTemporaryDirectory() + suite],
            isModelInstalled: { false }, stopService: {}, defaults: defaults))
        await withCheckedContinuation { done in calibration.refresh { done.resume() } }
        try XCTSkipIf(calibration.sentences.isEmpty, "relay-lipread is not built in \(bin)")
        return calibration
    }

    private func window(_ view: some View, size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -5000, y: -5000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark))
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func settle(_ seconds: TimeInterval = 1) async throws { try await Task.sleep(for: .seconds(seconds)) }

    private func picture(of window: NSWindow) throws -> NSBitmapImageRep {
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func export(_ window: NSWindow, as name: String) throws {
        let png = try XCTUnwrap(picture(of: window).representation(using: .png, properties: [:]))
        try png.write(to: output.appendingPathComponent("\(name).png"))
    }

    // MARK: - The screen

    func testDrawsTheScreen() async throws {
        let calibration = try await calibration()
        var service = Service()
        let recorder = LipCalibrationRecorder(
            calibration: calibration, makeTransport: { service }, makeSource: { NoCamera() }, onFinish: {})
        let page = window(LipCalibrationSettingsPage(recorder: recorder, onClose: {})
            .background(Color(red: 0x0a / 255, green: 0x0c / 255, blue: 0x0e / 255)), size: CGSize(width: 650, height: 676))
        let screen = window(LipCalibrationScreen(
            recorder: recorder, footerPadding: EdgeInsets(top: 8, leading: 46, bottom: 36, trailing: 46), onFinishLater: {})
            .background(Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255)), size: CGSize(width: 1100, height: 700))
        defer { page.close(); screen.close() }
        func face() { service.onEvent?(["event": "face", "id": 0, "found": true, "x": 0.5, "y": 0.47, "turn": 0.0, "tilt": 0.0]) }
        func draw(_ name: String) throws {
            try export(page, as: "settings-\(name)")
            try export(screen, as: "screen-\(name)")
        }
        try await settle(0.3)
        let takes = calibration.sentences.prefix(11).enumerated().map { ["take": $0.offset + 1, "text": $0.element.plain] as [String: Any] }
        service.onEvent?(["event": "ready", "takes": takes])
        face()
        try await settle(2.5)
        try draw("placing")
        recorder.begin()
        try await settle()
        try draw("sentence")
        service.onEvent?(["event": "take", "id": service.asked, "usable": true, "take": 12])
        try await settle(0.3)
        for hint in ["no_face", "face_lost", "hardly_moved", "too_short", "too_long", "too_dark", "save_failed"] {
            service.onEvent?(["event": hint == "save_failed" ? "error" : "take", "id": service.asked, "usable": false,
                              "reason": hint, "code": hint])
            try await settle(0.8)
            try draw("hint-\(hint)")
        }
        service.onEvent?(["event": "face", "id": 0, "found": false])
        try await settle(2.5)
        try draw("no-face-dimmed")
        let failed = service
        service = Service()
        failed.onClose?()
        try await settle()
        try draw("stopped")
    }

    // MARK: - The row

    func testDrawsTheRowInEveryState() async throws {
        let helped = LipCalibration.Outcome(words: 60, standardErrors: 11, personalErrors: 5, isOn: true, helped: true)
        let useless = LipCalibration.Outcome(words: 60, standardErrors: 11, personalErrors: 10, isOn: false, helped: false)
        func row(_ state: LipCalibration.State, _ outcome: LipCalibration.Outcome? = nil, camera: PermissionStatus = .granted,
                 installed: Bool = true, downloading: Bool = false) -> LipCalibrationRowPresentation {
            .init(state: state, total: 28, outcome: outcome, camera: camera, isModelInstalled: installed, isModelDownloading: downloading)
        }
        let states: [(String, LipCalibrationRowPresentation?)] = [
            ("Not calibrated", row(.notCalibrated)),
            ("Stopped part way", row(.partlyRecorded(12))),
            ("Recorded, model still downloading", row(.waitingForModel, installed: false, downloading: true)),
            ("Recorded, model not chosen", row(.waitingForModel, installed: false)),
            ("Recorded, lip reading in use", row(.waitingForLipReading)),
            ("Training", row(.training)),
            ("Training failed", row(.trainingFailed)),
            ("It helped", row(.calibrated(helped), helped)),
            ("It didn't help", row(.calibrated(useless), useless)),
            ("Stopped part way, calibrating again", row(.partlyRecorded(12), helped)),
            ("Camera not asked yet", row(.notCalibrated, camera: .notDetermined)),
            ("Camera not allowed", row(.notCalibrated, camera: .denied)),
            ("Deleting", nil),
        ]
        let list = VStack(alignment: .leading, spacing: 20) {
            ForEach(states, id: \.0) { name, presentation in
                VStack(alignment: .leading, spacing: 8) {
                    Text(name).font(AppTypography.font(.caption)).foregroundStyle(SettingsSurfaceColor.mutedText)
                    LipCalibrationRow(presentation: presentation, progress: 0.42) { _ in }
                        .padding(.horizontal, 22).padding(.vertical, 4)
                        .background(GraphicalTheme.neutral2, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .padding(24).background(Color(red: 5 / 255, green: 6 / 255, blue: 7 / 255))
        let sheet = window(list, size: CGSize(width: 698, height: 1500))
        sheet.makeFirstResponder(nil)
        defer { sheet.close() }
        try await settle()
        try export(sheet, as: "row-states")
    }

    // MARK: - The film

    /// The person beside an agent's orb, both by the app's renderer at its 30
    /// frames a second, following the head in a real video as Vision and
    /// relay-lipread find it. At the end the face is lost.
    func testFilmsThePersonFollowingAClip() async throws {
        guard let clip = ProcessInfo.processInfo.environment["RELAY_LIP_CALIBRATION_CLIP"] else {
            throw XCTSkip("Set RELAY_LIP_CALIBRATION_CLIP to film the person")
        }
        let heads = try await heads(in: URL(fileURLWithPath: clip))
        let rate = ParticleFieldRenderer.orbFrameRate
        var behaviour = AgentPersonBehaviour()
        func field(_ size: CGSize) -> (ParticleFieldRenderer, NSView) {
            let renderer = ParticleFieldRenderer(coverage: .agentOrb), host = NSView(frame: CGRect(origin: .zero, size: size))
            host.wantsLayer = true
            renderer.attach(to: host)
            renderer.layoutInBounds(host.bounds, backingScale: 2)
            renderer.setIntensity(1)
            return (renderer, host)
        }
        let (person, personHost) = field(CGSize(width: AgentPersonBody.width, height: AgentPersonBody.height))
        person.personSource = { time in
            behaviour.head = heads.last { $0.time <= time }.flatMap { time > heads.last!.time + 0.1 ? nil : $0.head }
            behaviour.advance(to: time)
            return behaviour.pose
        }
        let (orb, orbHost) = field(CGSize(width: 247, height: 300))
        person.transition(to: .idle, now: 0)
        orb.transition(to: .idle, now: 0)
        defer {
            person.transition(to: nil)
            orb.transition(to: nil)
            _ = (personHost, orbHost)
        }

        let folder = output.appendingPathComponent("film")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let canvas = CGSize(width: 715, height: 332)
        // Nothing is awaited from here on, so that no timer draws in between.
        for frame in 0..<Int((heads.last!.time + 2.6) * rate) {
            let time = Double(frame) / rate
            let context = try XCTUnwrap(CGContext(
                data: nil, width: Int(canvas.width * 2), height: Int(canvas.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            context.setFillColor(red: 5 / 255, green: 6 / 255, blue: 7 / 255, alpha: 1)
            context.fill(CGRect(origin: .zero, size: canvas))
            for (renderer, rect) in [(person, CGRect(x: 16, y: 16, width: 420, height: 300)),
                                     (orb, CGRect(x: 452, y: 16, width: 247, height: 300))] {
                renderer.renderFrame(at: time)
                context.saveGState()
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil))
                context.clip()
                context.setFillColor(GraphicalTheme.neutral2NSColor.cgColor)
                context.fill(rect)
                context.draw(try XCTUnwrap(renderer.renderedParticleImage), in: rect)
                context.restoreGState()
            }
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: folder.appendingPathComponent(String(format: "%04d.png", frame)))
        }
    }

    private func heads(in clip: URL) async throws -> [(time: Double, head: AgentPersonBehaviour.Head?)] {
        let environment = try await calibration().environment
        let service = LipReadingProcess(command: "record", binary: environment.binary, environment: environment.variables)
        let lock = NSLock()
        var events: [[String: Any]] = []
        service.onEvent = { event in lock.withLock { events.append(event) } }
        try service.start()
        defer { service.stop() }
        func named(_ name: String) -> [[String: Any]] { lock.withLock { events.filter { $0["event"] as? String == name } } }
        while named("ready").isEmpty { try await settle(0.02) }

        let reader = try AVAssetReader(asset: AVURLAsset(url: clip))
        let track = try await reader.asset.loadTracks(withMediaType: .video).first
        let frames = AVAssetReaderTrackOutput(
            track: try XCTUnwrap(track), outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(frames)
        reader.startReading()
        var times: [Double] = []
        let processor = SentenceFrameProcessor {
            times.append($0.time)
            service.send(frame: $0)
        }
        while let sample = frames.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            processor.process(pixels, time: CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        for _ in 0..<500 where named("face").count < times.count { try await settle(0.02) }
        let faces = named("face")
        XCTAssertEqual(faces.count, times.count)
        return zip(times, faces).map { time, face in
            func value(_ name: String) -> Double? { (face[name] as? NSNumber)?.doubleValue }
            guard let x = value("x"), let y = value("y"), let turn = value("turn"), let tilt = value("tilt") else { return (time, nil) }
            return (time, .init(x: x, y: y, turn: turn, tilt: tilt))
        }
    }

    /// What a frame of the person takes, for the optimised build to be judged by.
    func testTheCostOfAFrame() {
        let grid = AgentPersonBody.grid(columns: 84, rows: 60, pitch: 5, originX: 3, originY: 3)
        let start = CACurrentMediaTime()
        for _ in 0..<60 {
            var dots: [AgentOrbDot] = []
            AgentPersonBody.render(AgentPersonPose(), grid: grid, into: &dots)
        }
        print("RR-665 person: \((CACurrentMediaTime() - start) / 60 * 1000) ms a frame")
    }
}
