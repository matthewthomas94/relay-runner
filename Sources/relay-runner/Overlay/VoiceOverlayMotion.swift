import Foundation
import QuartzCore

/// One presentation clock keeps the screen particles and pill moving together.
final class VoiceOverlayMotion {
    static let travelDuration = TranscriptionPill.MotionStyle.visibilityDuration
    /// The screen dots rise from the bottom edge and sink back into it, more
    /// slowly than the pill appears and leaves.
    static let fieldTravelDuration: TimeInterval = 0.5

    private(set) var overlayDeparture: CGFloat = 1
    private(set) var pillDeparture: CGFloat = 1
    var pillBlurRadius: CGFloat { pillDeparture * TranscriptionPill.MotionStyle.exitBlurRadius }
    private var overlayTravel = Travel(value: 1, duration: fieldTravelDuration)
    private var pillTravel = Travel(value: 1, duration: travelDuration)
    private var departingTheme: ParticleFieldRenderer.Theme?

    /// Called by the existing overlay display loop, including while idle.
    func update(
        theme: ParticleFieldRenderer.Theme?,
        showsPill: Bool? = nil,
        reduceMotion: Bool,
        now: TimeInterval = CACurrentMediaTime()
    ) -> ParticleFieldRenderer.Theme? {
        if let theme {
            departingTheme = theme
        }
        overlayTravel.move(to: theme == nil ? 1 : 0, immediately: reduceMotion, now: now)
        // Keep rendering the last theme until it has faded away.
        if theme == nil, overlayTravel.value == 1 { departingTheme = nil }
        // Pill-only notices still work when screen particles are disabled.
        pillTravel.move(to: (showsPill ?? (theme != nil)) ? 0 : 1,
                        immediately: reduceMotion, now: now)
        overlayDeparture = overlayTravel.value
        pillDeparture = pillTravel.value
        return departingTheme
    }

    /// The screen dots' travel at `now`, between overlay ticks; it changes nothing.
    func overlayDeparture(at now: TimeInterval) -> CGFloat {
        overlayTravel.value(at: now)
    }

    func reset() {
        overlayDeparture = 1
        pillDeparture = 1
        overlayTravel = Travel(value: 1, duration: Self.fieldTravelDuration)
        pillTravel = Travel(value: 1, duration: Self.travelDuration)
        departingTheme = nil
    }

    private struct Travel {
        private(set) var value: CGFloat
        private var startValue: CGFloat
        private var target: CGFloat
        private var startedAt: TimeInterval = 0
        private let duration: TimeInterval

        init(value: CGFloat, duration: TimeInterval) {
            self.value = value
            self.duration = duration
            startValue = value
            target = value
        }

        mutating func move(to destination: CGFloat, immediately: Bool, now: TimeInterval) {
            advance(now: now)
            if immediately {
                value = destination
                startValue = destination
                target = destination
            } else if destination != target {
                startValue = value
                startedAt = now
                target = destination
            }
        }

        func value(at now: TimeInterval) -> CGFloat {
            let distance = abs(target - startValue)
            guard distance > 0 else { return value }
            let t = max(0, min(1, (now - startedAt) / (duration * distance)))
            let eased = t * t * (3 - 2 * t)
            return startValue + (target - startValue) * eased
        }

        private mutating func advance(now: TimeInterval) {
            value = value(at: now)
        }
    }
}
