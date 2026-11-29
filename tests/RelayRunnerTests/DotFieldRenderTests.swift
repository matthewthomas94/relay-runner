import AppKit
import Metal
import QuartzCore
import XCTest
@testable import relay_runner

/// Films the dot fields off screen for visual QA. Set RELAY_DOTS_RENDER_DIR
/// to an output directory: each surface's frames land in a folder of PNGs,
/// drawn by Core Animation's own renderer from the live layer tree, so the
/// pattern and the dissolve in and out are the animations the app runs.
/// `costs.txt` records what a frame of each surface takes to draw, steady
/// and half dissolved.
final class DotFieldRenderTests: XCTestCase {
    private static let framesPerSecond = 30.0
    /// How long each surface is held between arriving and leaving.
    private static let hold: TimeInterval = 1.9

    func testRenderDotFields() throws {
        guard let directory = ProcessInfo.processInfo.environment["RELAY_DOTS_RENDER_DIR"] else {
            throw XCTSkip("Set RELAY_DOTS_RENDER_DIR to export the dot fields' frames")
        }
        let output = URL(fileURLWithPath: directory)
        var costs: [String] = []

        // A Settings sidebar row and a Workspace tab, hovered then left.
        let hovers: [(name: String, size: CGSize, radius: CGFloat)] = [
            ("settings-row-hover",
             CGSize(width: SettingsContentStyle.workspace.sidebarWidth - 20, height: ProgramBoardLayout.projectRowHeight),
             BoardDarkSurfaceStyle.nestedCardCornerRadius),
            ("workspace-tab-hover",
             CGSize(width: 84, height: WorkspaceNavigationStyle.controlHeight),
             WorkspaceNavigationStyle.cornerRadius),
        ]
        for hover in hovers {
            let view = FluxDotsView(cornerRadius: hover.radius, style: .standard)
            view.setVisible(false, animated: false)
            view.frame = CGRect(origin: .zero, size: hover.size)
            view.layoutSubtreeIfNeeded()
            let filmer = try LayerFilmer(layer: try XCTUnwrap(view.layer), size: hover.size, scale: 4, margin: 6)
            try filmer.film(to: output.appendingPathComponent(hover.name), fps: Self.framesPerSecond, steps: [
                (DotPresence.enterDuration + Self.hold, { view.setVisible(true) }),
                (DotPresence.exitDuration + 0.2, { view.setVisible(false) }),
            ])
            view.setVisible(true, animated: false)
            costs.append("\(hover.name): \(try filmer.steadyFrameCost())")
            view.dots.setPresence(0.5)
            costs.append("\(hover.name), half dissolved: \(try filmer.steadyFrameCost())")
            view.dots.setPresence(1)

            // The same field held still, as Reduce Motion shows it.
            DotGateShiftAnimation.run(on: view.dots.patternLayers, reduceMotion: true)
            try filmer.film(to: output.appendingPathComponent(hover.name + "-reduce-motion"), fps: 1, steps: [(1, {})])
        }

        // The Workspace's first-load skeleton, arriving then leaving.
        let size = CGSize(width: 1_180, height: 640)
        let loader = SkeletonLoaderView(layout: .board(columnTop: BoardSurfaceLayout.columnTopPadding - 34), label: "Loading")
        loader.frame = CGRect(origin: .zero, size: size)
        loader.setPresence(0)
        loader.layoutSubtreeIfNeeded()
        let filmer = try LayerFilmer(layer: try XCTUnwrap(loader.subviews.last?.layer), size: size, scale: 2, margin: 0)
        try filmer.film(to: output.appendingPathComponent("skeleton-loader"), fps: Self.framesPerSecond, steps: [
            (DotPresence.enterDuration + Self.hold, { loader.animatePresence(to: 1, duration: DotPresence.enterDuration) }),
            (DotPresence.exitDuration + 0.2, { loader.animatePresence(to: 0, duration: DotPresence.exitDuration) }),
        ])
        loader.setPresence(1)
        costs.append("skeleton-loader: \(try filmer.steadyFrameCost())")
        loader.setPresence(0.5)
        costs.append("skeleton-loader, half dissolved: \(try filmer.steadyFrameCost())")

        try costs.joined(separator: "\n").appending("\n")
            .write(to: output.appendingPathComponent("costs.txt"), atomically: true, encoding: .utf8)
    }
}

/// Draws a layer tree into a Metal texture with `CARenderer`, at the times
/// asked for, so running animations show as they would on screen.
private final class LayerFilmer {
    private let queue: MTLCommandQueue
    private let texture: MTLTexture
    private let renderer: CARenderer
    private let root = CALayer()

    init(layer: CALayer, size: CGSize, scale: CGFloat, margin: CGFloat) throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        queue = try XCTUnwrap(device.makeCommandQueue())
        let width = Int(((size.width + margin * 2) * scale).rounded(.up))
        let height = Int(((size.height + margin * 2) * scale).rounded(.up))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])

        root.frame = CGRect(x: 0, y: 0, width: width, height: height)
        root.backgroundColor = GraphicalTheme.neutral1NSColor.cgColor
        // Drawn larger than life, from the corner rather than the centre.
        let stage = CALayer()
        stage.anchorPoint = .zero
        stage.bounds = CGRect(x: 0, y: 0, width: size.width + margin * 2, height: size.height + margin * 2)
        stage.position = .zero
        stage.transform = CATransform3DMakeScale(scale, scale, 1)
        root.addSublayer(stage)
        layer.frame = CGRect(origin: CGPoint(x: margin, y: margin), size: size)
        stage.addSublayer(layer)
        renderer.layer = root
        renderer.bounds = root.frame
    }

    private func draw(at time: CFTimeInterval) {
        CATransaction.flush()
        renderer.beginFrame(atTime: time, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
    }

    /// Waits for the GPU to finish what the renderer queued.
    private func finish() throws {
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        buffer.commit()
        buffer.waitUntilCompleted()
    }

    /// Runs each step's change, then films in real time for its duration, so
    /// later steps start mid-animation exactly as a pointer leaving would.
    func film(to directory: URL, fps: Double, steps: [(duration: TimeInterval, change: () -> Void)]) throws {
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var index = 0
        for step in steps {
            step.change()
            let start = CACurrentMediaTime()
            for frame in 0..<Int((step.duration * fps).rounded()) {
                let time = start + Double(frame) / fps
                while CACurrentMediaTime() < time {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.002))
                }
                draw(at: time)
                try finish()
                try write(directory.appendingPathComponent(String(format: "frame-%03d.png", index)))
                index += 1
            }
        }
    }

    /// What one steady frame takes to draw, GPU included, averaged over a
    /// few hundred, with the layers that animate counted beside it.
    func steadyFrameCost() throws -> String {
        let frames = 600
        let start = CACurrentMediaTime()
        draw(at: start)
        try finish()
        let clock = CACurrentMediaTime()
        for frame in 1...frames {
            draw(at: start + Double(frame) / 60)
        }
        try finish()
        let milliseconds = (CACurrentMediaTime() - clock) / Double(frames) * 1_000
        var layers = 0, animated = 0
        func count(_ layer: CALayer) {
            layers += 1
            if !(layer.animationKeys() ?? []).isEmpty { animated += 1 }
            layer.sublayers?.forEach(count)
            if let mask = layer.mask { count(mask) }
        }
        count(root)
        return String(format: "%.3f ms a frame, %d layers, %d animating", milliseconds, layers, animated)
    }

    private func write(_ url: URL) throws {
        let bytesPerRow = texture.width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        texture.getBytes(&pixels, bytesPerRow: bytesPerRow,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        let data = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: url)
    }
}
