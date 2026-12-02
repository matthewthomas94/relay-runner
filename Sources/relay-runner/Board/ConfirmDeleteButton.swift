import SwiftUI

/// RR-593: the arming rule behind every destructive Delete. The first press
/// arms and deletes nothing; only a second press within `armedDuration`
/// performs. A press after the window lapses arms again.
struct TwoStepConfirmation: Equatable {
    /// How long the armed "Confirm?" waits for the second press.
    static let armedDuration: TimeInterval = 4

    private(set) var armedAt: Date?

    var isArmed: Bool { armedAt != nil }

    /// Whether this press should perform the action.
    mutating func press(at now: Date = Date()) -> Bool {
        if let armedAt, now.timeIntervalSince(armedAt) < Self.armedDuration {
            self.armedAt = nil
            return true
        }
        armedAt = now
        return false
    }

    /// Disarms once the window has lapsed.
    mutating func expire(at now: Date = Date()) {
        if let armedAt, now.timeIntervalSince(armedAt) >= Self.armedDuration {
            self.armedAt = nil
        }
    }

    mutating func disarm() {
        armedAt = nil
    }
}

/// The one Delete button for tickets and notes. The first press swaps its
/// label to "Confirm?"; the second deletes. It falls back to "Delete" after
/// `TwoStepConfirmation.armedDuration`, or when the pointer leaves, keyboard
/// focus moves, the window stops being active or the surface closes.
struct ConfirmDeleteButton: View {
    static let title = "Delete"
    static let confirmTitle = "Confirm?"

    let disabled: Bool
    let help: String
    let action: () -> Void

    @State private var confirmation = TwoStepConfirmation()
    @Environment(\.controlActiveState) private var controlActiveState

    private var label: String { confirmation.isArmed ? Self.confirmTitle : Self.title }

    var body: some View {
        SharedActionButtonChrome(
            prominence: .danger,
            isEnabled: !disabled,
            accessibilityLabel: confirmation.isArmed ? "Confirm delete" : Self.title,
            helpText: confirmation.isArmed ? "Press again to delete" : help,
            palette: .settingsDanger,
            action: press,
            onFocusChange: { focused in
                if !focused { confirmation.disarm() }
            },
            label: {
                HStack(alignment: .center, spacing: 6) {
                    LucideImage(.trash, size: AppTypography.definition(for: .action).size)
                    // Both labels reserve the width, so arming never shifts
                    // the buttons beside it.
                    ZStack(alignment: .leading) {
                        Text(Self.title).hidden()
                        Text(Self.confirmTitle).hidden()
                        RelaySwap(label, style: .text, alignment: .leading) { label in
                            Text(label)
                        }
                    }
                    .font(AppTypography.font(.action))
                    .lineLimit(1)
                }
            }
        )
        .programButtonCursor(enabled: !disabled)
        .onHover { inside in
            if !inside { confirmation.disarm() }
        }
        .onChange(of: disabled) { _, isDisabled in
            if isDisabled { confirmation.disarm() }
        }
        .onChange(of: controlActiveState) { _, state in
            if state != .key, state != .active { confirmation.disarm() }
        }
        .onDisappear { confirmation.disarm() }
        .task(id: confirmation.armedAt) {
            guard confirmation.isArmed else { return }
            try? await Task.sleep(for: .seconds(TwoStepConfirmation.armedDuration))
            guard !Task.isCancelled else { return }
            confirmation.disarm()
        }
    }

    private func press() {
        guard !disabled else { return }
        if confirmation.press() {
            action()
        }
    }
}
