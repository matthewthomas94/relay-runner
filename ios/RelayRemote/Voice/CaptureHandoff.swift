import Foundation

/// RR-557: the microphone's buffers on their way from the input tap to the
/// speech analyzer. Armed, it holds what the tap hears until the analyzer is
/// attached, then hands those over oldest first, ahead of the live ones, so
/// words said while the app launches or the model loads are kept.
struct CaptureHandoff<Buffer> {
    enum Mode: Equatable {
        /// No utterance: buffers are dropped.
        case off
        /// Armed, the analyzer not ready: buffers are held.
        case holding
        /// Buffers go straight to the analyzer.
        case feeding
        /// The phone is speaking: buffers are dropped until `resume`.
        case paused
    }

    private(set) var mode = Mode.off
    private(set) var held: [Buffer] = []
    /// The most buffers held; later ones are dropped, keeping the first words.
    let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    /// Starts holding, unless already holding or feeding.
    mutating func arm() {
        guard mode == .off else { return }
        held = []
        mode = .holding
    }

    /// A buffer from the tap: returned when it goes to the analyzer now.
    mutating func receive(_ buffer: Buffer) -> Buffer? {
        switch mode {
        case .off, .paused:
            return nil
        case .holding:
            if held.count < limit { held.append(buffer) }
            return nil
        case .feeding:
            return buffer
        }
    }

    /// The analyzer is ready: everything held, oldest first. From now on each
    /// buffer goes straight to it.
    mutating func attach() -> [Buffer] {
        let flushed = held
        held = []
        mode = .feeding
        return flushed
    }

    mutating func pause() {
        if mode == .feeding { mode = .paused }
    }

    mutating func resume() {
        if mode == .paused { mode = .feeding }
    }

    /// The utterance is over: drop anything held.
    mutating func end() {
        held = []
        mode = .off
    }
}
