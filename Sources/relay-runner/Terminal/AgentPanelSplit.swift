import AppKit
import SwiftUI

/// How an agent's panel is arranged. RR-632 put the chat beside the live
/// terminal. Since 2026-12-15 (user) the browser is on the right, behind a
/// divider the person drags, and the left is the chat, or the terminal when
/// Settings > Interface asks for it. The terminal comes to the right only
/// while the agent waits on something only it can answer.
enum AgentPanelLayout {
    enum Arrangement: Equatable {
        /// The chat on the left; on the right the browser, or the terminal
        /// while the agent waits on it.
        case split(WorkspaceTerminalMode)
        /// The terminal on the left, the browser on the right.
        case terminalBeside
        /// The chat across the panel, too narrow for a second pane.
        case chatOnly
        /// The terminal across the panel: with no session its empty state and
        /// Start control, or the terminal setting in a narrow panel.
        case terminalOnly

        var showsChat: Bool {
            switch self {
            case .split, .chatOnly: return true
            case .terminalBeside, .terminalOnly: return false
            }
        }
        var showsTerminal: Bool {
            self == .terminalOnly || self == .terminalBeside || self == .split(.terminal)
        }
        var showsBrowser: Bool { self == .split(.browser) || self == .terminalBeside }
        var isSplit: Bool {
            switch self {
            case .split, .terminalBeside: return true
            case .chatOnly, .terminalOnly: return false
            }
        }
    }

    /// Narrowest usable chat and right pane; a panel without room for both
    /// shows the chat alone.
    static let minChatWidth: CGFloat = 380
    static let minPaneWidth: CGFloat = 320
    static var splitMinWidth: CGFloat { minChatWidth + 1 + minPaneWidth }
    /// The chat pane's share of the panel until the divider is dragged: 940 of
    /// 1496 points in frame B.
    static let chatFraction: CGFloat = 940 / 1496
    static let fractionKey = "agentPanelChatFraction"
    /// The divider's distance from the panel's top and bottom, and the right
    /// pane's from the divider and the panel's right edge.
    static let inset: CGFloat = 24
    /// "Terminal · <agent> · live" and the gap under it.
    static let headerHeight: CGFloat = 32
    /// The terminal's text on the right runs this close to the panel's
    /// bottom, so the CLI's text box, above its one-row status line, sits
    /// level with the chat's (user, 2026-12-20).
    static let terminalBottomInset: CGFloat = 4
    static let dividerColor = Color.white.opacity(0.08)
    static let dividerHoverColor = Color.white.opacity(0.2)
    /// How wide the divider takes the pointer.
    static let dividerHitWidth: CGFloat = 9

    /// The Browser | Terminal toggle at the browser bar's end (user,
    /// 2026-12-20): true while the person has the terminal on the right.
    /// Each agent keeps its own, under this key and its slug.
    static let terminalChosenKey = "agentPanelShowsTerminal"

    static func arrangement(live: Bool, terminalInsteadOfChat: Bool, terminalNeeded: Bool,
                            terminalChosen: Bool = false, width: CGFloat) -> Arrangement {
        guard live else { return .terminalOnly }
        let room = width >= splitMinWidth
        if terminalInsteadOfChat { return room ? .terminalBeside : .terminalOnly }
        guard room else { return .chatOnly }
        return .split(terminalNeeded || terminalChosen ? .terminal : .browser)
    }

    /// The chat's width for a share of the panel, kept clear of both minimums.
    static func chatWidth(panelWidth: CGFloat, fraction: CGFloat = chatFraction) -> CGFloat {
        let upper = max(minChatWidth, panelWidth - 1 - minPaneWidth)
        return min(max((panelWidth * fraction).rounded(), minChatWidth), upper)
    }

    /// Where the terminal's host sits in the panel. The host pads its grid by
    /// `EmbeddedTerminalHostNSView.terminalInset`, so the padding here puts the
    /// grid's text `inset` from the divider and under the header.
    static func terminalPadding(_ arrangement: Arrangement, chatWidth: CGFloat,
                                panelWidth: CGFloat = 0) -> EdgeInsets {
        guard arrangement.isSplit else { return EdgeInsets() }
        let grid = EmbeddedTerminalHostNSView.terminalInset
        if arrangement == .terminalBeside {
            // In the chat's column, clear of the divider.
            return EdgeInsets(
                top: inset - grid.top,
                leading: inset - grid.left,
                bottom: inset - grid.bottom,
                trailing: max(0, panelWidth - chatWidth) + inset - grid.right
            )
        }
        return EdgeInsets(
            top: inset + headerHeight - grid.top,
            leading: chatWidth + 1 + inset - grid.left,
            bottom: terminalBottomInset - grid.bottom,
            trailing: inset - grid.right
        )
    }
}

/// Which pane each agent shows on its right, the browser or the terminal
/// (user, 2026-12-20: every agent has its own), kept across launches.
@MainActor
@Observable
final class AgentPaneChoices {
    static let shared = AgentPaneChoices()

    private var terminal: [SessionAgent: Bool] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    nonisolated static func key(_ agent: SessionAgent) -> String {
        "\(AgentPanelLayout.terminalChosenKey).\(agent.slug)"
    }

    func showsTerminal(_ agent: SessionAgent) -> Bool {
        terminal[agent] ?? defaults.bool(forKey: Self.key(agent))
    }

    func choose(_ agent: SessionAgent, terminal showsTerminal: Bool) {
        terminal[agent] = showsTerminal
        defaults.set(showsTerminal, forKey: Self.key(agent))
    }
}

/// One agent's panel. The terminal is the same live view in every
/// arrangement and keeps its place in the hierarchy, so switching never
/// remounts it; only its frame changes, and without animation, because each
/// animated frame would resize the PTY. The browser's page lives in the
/// agent's `AgentBrowser`, so the pane mounts only while it shows.
struct AgentPanelSplit<Chat: View, Terminal: View, Browser: View>: View {
    let live: Bool
    /// Settings > Interface: the terminal takes the chat's place.
    var terminalInsteadOfChat = false
    /// The agent whose panel this is; its own Browser | Terminal choice shows.
    let agent: SessionAgent
    /// The agent waits on something only its terminal shows: the terminal
    /// pane shows its own input until that is answered.
    var terminalNeeded = false
    @ViewBuilder let chat: () -> Chat
    /// The terminal, told whether it shows output only.
    @ViewBuilder let terminal: (_ hidesInput: Bool) -> Terminal
    @ViewBuilder let browser: () -> Browser
    @AppStorage(AgentPanelLayout.fractionKey) private var fraction = Double(AgentPanelLayout.chatFraction)
    @State private var dividerHovered = false
    @State private var dragging = false
    /// Where the divider is being dragged to. Only a guide line follows the
    /// pointer; the panes resize once, on release, because every resize
    /// reflows the terminal and the chat (user, 2026-12-15: dragging lagged).
    @State private var dragChatWidth: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let arrangement = AgentPanelLayout.arrangement(live: live, terminalInsteadOfChat: terminalInsteadOfChat,
                                                           terminalNeeded: terminalNeeded,
                                                           terminalChosen: AgentPaneChoices.shared.showsTerminal(agent),
                                                           width: width)
            let chatWidth = AgentPanelLayout.chatWidth(panelWidth: width, fraction: CGFloat(fraction))
            ZStack(alignment: .topLeading) {
                // The terminal shows only where it is answered or used, so
                // always with its own input.
                terminal(false)
                    .environment(\.agentTerminalShown, arrangement.showsTerminal)
                    .padding(AgentPanelLayout.terminalPadding(arrangement, chatWidth: chatWidth, panelWidth: width))
                    .frame(width: width, height: proxy.size.height)
                    .transaction { $0.animation = nil }
                    // An AppKit view takes opacity but not blur or scale.
                    .opacity(arrangement.showsTerminal ? 1 : 0)
                    .allowsHitTesting(arrangement.showsTerminal)
                    .accessibilityHidden(!arrangement.showsTerminal)
                if arrangement.showsChat || arrangement == .terminalBeside {
                    HStack(spacing: 0) {
                        if arrangement == .terminalBeside {
                            // The terminal, under this column, takes the clicks.
                            Color.clear
                                .frame(width: chatWidth)
                                .allowsHitTesting(false)
                        } else {
                            chat()
                                .frame(width: arrangement.isSplit ? chatWidth : width)
                        }
                        if arrangement.isSplit {
                            divider(panelWidth: width)
                            ZStack(alignment: .topLeading) {
                                header
                                    .padding(.top, AgentPanelLayout.inset)
                                    .opacity(arrangement == .split(.terminal) ? 1 : 0)
                                    .allowsHitTesting(false)
                                if arrangement.showsBrowser {
                                    browser()
                                        .padding(AgentPanelLayout.inset - 4)
                                }
                            }
                            .padding(.leading, 4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: arrangement)
                        }
                    }
                    .frame(width: width, height: proxy.size.height, alignment: .leading)
                    // The browser's tab in the strip lines up with the divider.
                    .preference(key: AgentBrowserDividerX.self, value: AgentRightPane(arrangement, dividerX: chatWidth,
                                                                                      terminalNeeded: terminalNeeded,
                                                                                      agent: agent))
                    // With the first session it takes the empty state's place.
                    .transition(.asymmetric(insertion: .opacity.animation(RelayMotion.replacingEnter),
                                            removal: .opacity.animation(RelayMotion.exit)))
                }
                if let dragChatWidth {
                    Rectangle()
                        .fill(AgentPanelLayout.dividerHoverColor)
                        .frame(width: 1)
                        .padding(.vertical, AgentPanelLayout.inset)
                        .offset(x: dragChatWidth)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "agentPanel")
        }
    }

    /// One point of line in a wider strip the pointer can take: dragging it
    /// gives the chat or the right pane more room, and the share is kept.
    private func divider(panelWidth: CGFloat) -> some View {
        Rectangle()
            .fill(dividerHovered || dragging ? AgentPanelLayout.dividerHoverColor : AgentPanelLayout.dividerColor)
            .frame(width: 1)
            .padding(.vertical, AgentPanelLayout.inset)
            .frame(width: AgentPanelLayout.dividerHitWidth)
            .contentShape(Rectangle())
            .padding(.horizontal, -(AgentPanelLayout.dividerHitWidth - 1) / 2)
            .onHover { hovering in
                dividerHovered = hovering
                if hovering { NSCursor.resizeLeftRight.push() } else if !dragging { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("agentPanel"))
                    .onChanged { value in
                        dragging = true
                        dragChatWidth = AgentPanelLayout.chatWidth(panelWidth: panelWidth,
                                                                   fraction: value.location.x / panelWidth)
                    }
                    .onEnded { _ in
                        if let dragChatWidth { fraction = Double(dragChatWidth / panelWidth) }
                        dragChatWidth = nil
                        dragging = false
                        if !dividerHovered { NSCursor.pop() }
                    }
            )
            .animation(RelayMotion.hover, value: dividerHovered || dragging)
            .notchHint("Resize panes")
            .accessibilityElement()
            .accessibilityLabel("Pane divider")
            .accessibilityValue("\(Int((fraction * 100).rounded())) percent chat")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.05 : -0.05
                let width = AgentPanelLayout.chatWidth(panelWidth: panelWidth,
                                                       fraction: CGFloat(fraction + step))
                fraction = Double(width / panelWidth)
            }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Terminal")
                .foregroundStyle(ProgramBoardStyle.primaryText)
            Text("· \(agent.name) · live")
                .foregroundStyle(ProgramBoardStyle.mutedText)
        }
        .font(AppTypography.font(.metadata))
        .lineLimit(1)
        .padding(.leading, AgentPanelLayout.inset - 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Terminal, \(agent.name), live")
    }
}

/// False while the browser covers the terminal: the terminal's view is then
/// hidden, so it reads output but draws nothing (user, 2026-12-15: lighter).
private struct AgentTerminalShownKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var agentTerminalShown: Bool {
        get { self[AgentTerminalShownKey.self] }
        set { self[AgentTerminalShownKey.self] = newValue }
    }
}
