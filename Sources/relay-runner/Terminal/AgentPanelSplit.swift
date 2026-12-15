import SwiftUI

/// RR-632: how an agent's panel is arranged (Figma "Agents · Chat", frames B,
/// 11 and 12): Chat puts the chat beside the live terminal, Terminal shows the
/// terminal alone, and a panel too narrow for both shows the chat alone.
enum AgentPanelLayout {
    enum Arrangement: Equatable {
        /// The chat on the left, the terminal's output on the right.
        case split
        /// The chat across the panel; the terminal waits, mounted, behind it.
        case chatOnly
        /// The terminal across the panel, its own input included.
        case terminalOnly

        var showsChat: Bool { self != .terminalOnly }
        var showsTerminal: Bool { self != .chatOnly }
        /// Only the split hides the terminal's prompt, rules and status line.
        var hidesTerminalInput: Bool { self == .split }
    }

    /// Below this panel width a chat column and a terminal beside it are not
    /// both usable, so Chat shows the chat alone.
    static let splitMinWidth: CGFloat = 1100
    /// The chat pane's share of the panel: 940 of 1496 points in frame B.
    static let chatFraction: CGFloat = 940 / 1496
    /// The divider's distance from the panel's top and bottom, and the
    /// terminal pane's from the divider and the panel's right edge.
    static let inset: CGFloat = 24
    /// "Terminal · <agent> · live" and the gap under it.
    static let headerHeight: CGFloat = 32
    static let dividerColor = Color.white.opacity(0.08)

    static func arrangement(mode: WorkspaceTerminalMode, width: CGFloat) -> Arrangement {
        switch mode {
        case .terminal: return .terminalOnly
        case .chat: return width >= splitMinWidth ? .split : .chatOnly
        }
    }

    static func chatWidth(panelWidth: CGFloat) -> CGFloat {
        (panelWidth * chatFraction).rounded()
    }

    /// Where the terminal's host sits in the panel. The host pads its grid by
    /// `EmbeddedTerminalHostNSView.terminalInset`, so the padding here puts the
    /// grid's text `inset` from the divider and under the header.
    static func terminalPadding(_ arrangement: Arrangement, panelWidth: CGFloat) -> EdgeInsets {
        guard arrangement == .split else { return EdgeInsets() }
        let grid = EmbeddedTerminalHostNSView.terminalInset
        return EdgeInsets(
            top: inset + headerHeight - grid.top,
            leading: chatWidth(panelWidth: panelWidth) + 1 + inset - grid.left,
            bottom: inset - grid.bottom,
            trailing: inset - grid.right
        )
    }
}

/// RR-632: one agent's panel. The terminal is the same live view in every
/// arrangement and keeps its place in the hierarchy, so switching never
/// remounts it; only its frame changes, and without animation, because each
/// animated frame would resize the PTY.
///
/// Switching GUI and TUI is one surface swap (user, 2026-12-15: the parts
/// moved separately, the terminal jumping while the chat faded): the whole
/// panel leaves on the exit curve, the terminal takes its new frame while
/// nothing shows, and after the replacement beat the new arrangement enters.
struct AgentPanelSplit<Chat: View, Terminal: View>: View {
    let mode: WorkspaceTerminalMode
    let agentName: String
    @ViewBuilder let chat: () -> Chat
    /// The terminal, told whether it shows output only.
    @ViewBuilder let terminal: (_ hidesInput: Bool) -> Terminal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mode on screen; it follows `mode` once the panel has left.
    @State private var shownMode: WorkspaceTerminalMode?
    @State private var isHidden = false
    /// Bumped by each switch, so a quick second switch cancels the first's steps.
    @State private var swap = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let arrangement = AgentPanelLayout.arrangement(mode: shownMode ?? mode, width: width)
            ZStack(alignment: .topLeading) {
                terminal(arrangement.hidesTerminalInput)
                    .padding(AgentPanelLayout.terminalPadding(arrangement, panelWidth: width))
                    .frame(width: width, height: proxy.size.height)
                    .transaction { $0.animation = nil }
                    // An AppKit view takes opacity but not blur or scale.
                    .opacity(arrangement.showsTerminal && !isHidden ? 1 : 0)
                    .allowsHitTesting(arrangement.showsTerminal)
                    .accessibilityHidden(!arrangement.showsTerminal)
                if arrangement.showsChat {
                    HStack(spacing: 0) {
                        chat()
                            .frame(width: arrangement == .split ? AgentPanelLayout.chatWidth(panelWidth: width) : width)
                        if arrangement == .split {
                            Rectangle()
                                .fill(AgentPanelLayout.dividerColor)
                                .frame(width: 1)
                                .padding(.vertical, AgentPanelLayout.inset)
                                .accessibilityHidden(true)
                            header
                                .padding(.leading, AgentPanelLayout.inset)
                                .padding(.top, AgentPanelLayout.inset)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: width, height: proxy.size.height, alignment: .leading)
                    .modifier(RelayMotionEffect(style: .surface, hidden: isHidden))
                }
            }
        }
        .onChange(of: mode) { old, new in switchMode(from: old, to: new) }
    }

    private func switchMode(from old: WorkspaceTerminalMode, to new: WorkspaceTerminalMode) {
        swap += 1
        let current = swap
        guard !reduceMotion else {
            shownMode = new
            return
        }
        // Leave as the arrangement that was showing.
        if shownMode == nil { shownMode = old }
        withAnimation(RelayMotion.exit) { isHidden = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + RelayMotion.exitDuration) {
            guard current == swap else { return }
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { shownMode = new }
            // The beat lets the CLI redraw for its new size before it shows.
            DispatchQueue.main.asyncAfter(deadline: .now() + RelayMotion.replacementGap) {
                guard current == swap else { return }
                withAnimation(RelayMotion.enter) { isHidden = false }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Terminal")
                .foregroundStyle(ProgramBoardStyle.primaryText)
            Text("· \(agentName) · live")
                .foregroundStyle(ProgramBoardStyle.mutedText)
        }
        .font(AppTypography.font(.metadata))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Terminal, \(agentName), live")
    }
}
