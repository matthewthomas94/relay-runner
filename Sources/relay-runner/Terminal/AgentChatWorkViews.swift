import SwiftUI

/// The agent's tool calls in a row of its turn (user, 2026-12-15: the chat
/// mirrors the TUI). Closed, it names the call running now, or what the calls
/// did once they end; open, it lists each call, with the lines a change made.
struct AgentChatToolRow: View {
    let steps: [AgentChatToolStep]
    var workingDirectory: String?
    @State private var expanded = false
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(RelayMotion.change(reduceMotion: reduceMotion)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    LucideImage(running.map(\.icon) ?? .zap, size: 14)
                    Text(headline)
                        .font(AppTypography.font(.caption))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if running != nil { AgentChatToolPulse() }
                    LucideImage(.chevronRight, size: 12)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .opacity(isHovered || expanded ? 1 : 0)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isHovered ? ProgramBoardStyle.secondaryText : ProgramBoardStyle.mutedText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(RelayMotion.hover, value: isHovered)
            .accessibilityLabel(headline)
            .accessibilityHint(expanded ? "Hides the steps" : "Shows each step")

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(steps) { step in
                        AgentChatToolStepRow(step: step, target: AgentChatToolSummary.relative(step.target, to: workingDirectory))
                    }
                }
                .padding(.leading, 22)
                .transition(.relayElement)
            }
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var running: AgentChatToolStep? { steps.last { $0.state == .running } }

    private var headline: String {
        if let running {
            return "\(running.verb) \(AgentChatToolSummary.relative(running.target, to: workingDirectory))"
        }
        return AgentChatToolSummary.summary(steps, workingDirectory: workingDirectory)
    }
}

/// The words for a row of tool calls.
enum AgentChatToolSummary {
    /// "Ran 3 commands, edited 2 files and read 4 files", in the order each
    /// kind first happened; a single call is named in full.
    static func summary(_ steps: [AgentChatToolStep], workingDirectory: String? = nil) -> String {
        if steps.count == 1, let step = steps.first {
            return "\(step.verb) \(relative(step.target, to: workingDirectory))"
        }
        var order: [String] = []
        var counts: [String: Int] = [:]
        for step in steps {
            let kind = noun(step.verb)
            if counts[kind] == nil { order.append(kind) }
            counts[kind, default: 0] += 1
        }
        let parts = order.enumerated().map { index, kind -> String in
            let phrase = phrase(kind, counts[kind] ?? 0)
            return index == 0 ? phrase.prefix(1).uppercased() + phrase.dropFirst() : phrase
        }
        guard parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + (parts.last ?? "")
    }

    private static func noun(_ verb: String) -> String {
        switch verb {
        case "Ran": return "ran"
        case "Read": return "read"
        case "Edited", "Wrote": return "edited"
        case "Searched", "Searched the web": return "searched"
        case "Fetched": return "fetched"
        case "Asked": return "asked"
        default: return "used"
        }
    }

    private static func phrase(_ kind: String, _ count: Int) -> String {
        func plural(_ word: String) -> String { count == 1 ? "1 \(word)" : "\(count) \(word)s" }
        switch kind {
        case "ran": return "ran \(plural("command"))"
        case "read": return "read \(plural("file"))"
        case "edited": return "edited \(plural("file"))"
        case "searched": return count == 1 ? "searched once" : "searched \(count) times"
        case "fetched": return "fetched \(plural("page"))"
        case "asked": return "asked \(plural("agent"))"
        default: return "used \(plural("tool"))"
        }
    }

    /// A path inside the project as a path from it.
    static func relative(_ target: String, to workingDirectory: String?) -> String {
        guard let workingDirectory, !workingDirectory.isEmpty else { return target }
        let base = workingDirectory.hasSuffix("/") ? workingDirectory : workingDirectory + "/"
        return target.replacingOccurrences(of: base, with: "")
    }
}

private struct AgentChatToolStepRow: View {
    let step: AgentChatToolStep
    let target: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LucideImage(step.icon, size: 13)
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(step.verb)
                    .font(AppTypography.font(.label, size: 12))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                Text(verbatim: target)
                    .font(AppTypography.monospacedFont(size: 12))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let added = step.added, let removed = step.removed, added + removed > 0 {
                    Text("+\(added)").foregroundStyle(ProgramBoardStyle.green)
                        .font(AppTypography.monospacedFont(size: 11))
                    Text("−\(removed)").foregroundStyle(ProgramBoardStyle.red)
                        .font(AppTypography.monospacedFont(size: 11))
                }
                if step.state == .failed {
                    LucideImage(.circleX, size: 13).foregroundStyle(ProgramBoardStyle.red)
                        .accessibilityLabel("Failed")
                } else if step.state == .running {
                    AgentChatToolPulse()
                }
                Spacer(minLength: 0)
            }
            if let diff = step.diff, !diff.isEmpty {
                AgentChatDiffView(lines: diff)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A change's lines: added in green, removed in red, each with its sign.
struct AgentChatDiffView: View {
    let lines: [AgentChatDiffLine]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: Self.sign(line.kind) + line.text)
                        .font(AppTypography.monospacedFont(size: 12))
                        .foregroundStyle(Self.color(line.kind))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Self.fill(line.kind))
                        .padding(.top, line.kind == .header ? 4 : 0)
                }
            }
            .padding(.vertical, 6)
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS).fill(GraphicalTheme.neutral1))
    }

    static func sign(_ kind: AgentChatDiffLine.Kind) -> String {
        switch kind {
        case .added: return "+ "
        case .removed: return "- "
        case .context: return "  "
        case .header, .more: return ""
        }
    }

    private static func color(_ kind: AgentChatDiffLine.Kind) -> Color {
        switch kind {
        case .added: return ProgramBoardStyle.green
        case .removed: return ProgramBoardStyle.red
        case .header: return ProgramBoardStyle.primaryText
        case .context, .more: return ProgramBoardStyle.mutedText
        }
    }

    private static func fill(_ kind: AgentChatDiffLine.Kind) -> Color {
        switch kind {
        case .added: return ProgramBoardStyle.green.opacity(0.08)
        case .removed: return ProgramBoardStyle.red.opacity(0.08)
        default: return .clear
        }
    }
}

/// A small dot that breathes while a call runs.
private struct AgentChatToolPulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AgentChatPulseDot(reduceMotion: reduceMotion)
            .frame(width: 8, height: 8)
            .accessibilityLabel("Running")
    }
}

/// The pulse runs in Core Animation: a SwiftUI timeline here redrew the whole
/// Agents window 30 times a second while a call ran (user, 2026-12-15).
private struct AgentChatPulseDot: NSViewRepresentable {
    let reduceMotion: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let dot = CALayer()
        dot.frame = CGRect(x: 1.5, y: 1.5, width: 5, height: 5)
        dot.cornerRadius = 2.5
        dot.backgroundColor = NSColor(ProgramBoardStyle.secondaryText).cgColor
        view.layer?.addSublayer(dot)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let dot = view.layer?.sublayers?.first else { return }
        dot.removeAnimation(forKey: "pulse")
        guard !reduceMotion else {
            dot.opacity = 0.8
            return
        }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.35
        pulse.duration = 0.6
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(pulse, forKey: "pulse")
    }
}

/// The agent's to-do list over the text box while something on it is still
/// to do, as the TUI keeps it under the conversation. Its header folds it.
struct AgentChatTodoCard: View {
    let items: [AgentChatTodo]
    @State private var folded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(RelayMotion.change(reduceMotion: reduceMotion)) { folded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("To-dos")
                        .font(AppTypography.font(.label, size: 12))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                    Text("\(items.filter { $0.status == .completed }.count) of \(items.count) done")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                    Spacer(minLength: 0)
                    LucideImage(.chevronDown, size: 12)
                        .rotationEffect(.degrees(folded ? -90 : 0))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(folded ? "Shows the list" : "Folds the list")
            if !folded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            LucideImage(Self.icon(item.status), size: 13)
                                .foregroundStyle(item.status == .inProgress ? ProgramBoardStyle.primaryText
                                                 : ProgramBoardStyle.mutedText)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                            Text(item.status == .inProgress ? (item.activeText ?? item.text) : item.text)
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(item.status == .inProgress ? ProgramBoardStyle.primaryText
                                                 : ProgramBoardStyle.mutedText)
                                .strikethrough(item.status == .completed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(Self.state(item.status))
                    }
                }
                .transition(.relayElement)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(BoardDarkSurfaceBackground(cornerRadius: 12, fill: BoardDarkSurfaceStyle.cardFill))
    }

    static func icon(_ status: AgentChatTodo.Status) -> LucideIcon {
        switch status {
        case .pending: return .circle
        case .inProgress: return .arrowRight
        case .completed: return .check
        }
    }

    private static func state(_ status: AgentChatTodo.Status) -> String {
        switch status {
        case .pending: return "To do"
        case .inProgress: return "In progress"
        case .completed: return "Done"
        }
    }
}
