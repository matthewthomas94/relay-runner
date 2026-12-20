import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

// The Mac chat's work views on the phone (user, 2026-12-20: the phone's
// agent view carries the Mac's newer chat): a turn's tool calls, the
// working row, the to-do list, context and the 5-hour limit, and a
// command's printed output drawn as its parts.

/// The words for a row of tool calls, as the Mac's chat says them.
enum WorkSummary {
    /// "Ran 3 commands, edited 2 files and read 4 files", in the order each
    /// kind first happened; a single call is named in full.
    static func summary(_ steps: [WorkStep]) -> String {
        if steps.count == 1, let step = steps.first { return "\(step.verb) \(step.target)" }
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

    /// The row's headline: the call running now, else what the calls did.
    static func headline(_ steps: [WorkStep]) -> String {
        if let running = steps.last(where: { $0.state == .running }) { return "\(running.verb) \(running.target)" }
        return summary(steps)
    }

    static func icon(_ verb: String) -> LucideIcon {
        switch verb {
        case "Ran": return .squareTerminal
        case "Read": return .fileText
        case "Edited", "Wrote": return .squarePen
        case "Searched", "Searched the web": return .search
        case "Fetched": return .link
        case "Asked": return .sparkles
        default: return .zap
        }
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

    /// "1m 12s", as the Mac's working row counts.
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        return "\(total / 3600)h \(total % 3600 / 60)m"
    }
}

/// A row of the agent's tool calls in its turn. Closed, it names the call
/// running now, or what the calls did once they end; a tap lists each call,
/// with the lines a change made.
struct WorkToolRow: View {
    let steps: [WorkStep]
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var running: WorkStep? { steps.last { $0.state == .running } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                RelayHaptics.tap()
                withAnimation(reduceMotion ? nil : RelayMotion.enter) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    LucideImage(WorkSummary.icon(running?.verb ?? ""), size: 16)
                    Text(WorkSummary.headline(steps))
                        .relayTextStyle(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if running != nil { WorkPulse() }
                    LucideImage(.chevronRight, size: 12)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(RelayColor.neutral7)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.relayPlain)
            .accessibilityLabel(WorkSummary.headline(steps))
            .accessibilityHint(expanded ? "Hides the steps" : "Shows each step")
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(steps, id: \.id) { WorkStepRow(step: $0) }
                }
                .padding(.leading, 24)
                .transition(.relayRise)
            }
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WorkStepRow: View {
    let step: WorkStep

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                LucideImage(WorkSummary.icon(step.verb), size: 13)
                    .foregroundStyle(RelayColor.neutral7)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(step.verb)
                    .relayTextStyle(.caption)
                    .foregroundStyle(RelayColor.neutral10.opacity(0.8))
                Text(verbatim: step.target)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(RelayColor.neutral10.opacity(0.8))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let added = step.added, let removed = step.removed, added + removed > 0 {
                    Text("+\(added)").foregroundStyle(RelayColor.success)
                    Text("−\(removed)").foregroundStyle(RelayColor.error)
                }
                if step.state == .failed {
                    LucideImage(.circleX, size: 13).foregroundStyle(RelayColor.error).accessibilityLabel("Failed")
                } else if step.state == .running {
                    WorkPulse()
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 11, design: .monospaced))
            if let diff = step.diff, !diff.isEmpty { WorkDiffView(lines: diff) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A change's lines: added in green, removed in red, each with its sign.
struct WorkDiffView: View {
    let lines: [ChatDiffLine]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: Self.sign(line.kind) + line.text)
                        .font(.system(size: 12, design: .monospaced))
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
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.6)))
    }

    static func sign(_ kind: ChatDiffLine.Kind) -> String {
        switch kind {
        case .added: return "+ "
        case .removed: return "- "
        case .context: return "  "
        case .header, .more: return ""
        }
    }

    private static func color(_ kind: ChatDiffLine.Kind) -> Color {
        switch kind {
        case .added: return RelayColor.success
        case .removed: return RelayColor.error
        case .header: return RelayColor.neutral10
        case .context, .more: return RelayColor.neutral7
        }
    }

    private static func fill(_ kind: ChatDiffLine.Kind) -> Color {
        switch kind {
        case .added: return RelayColor.success.opacity(0.08)
        case .removed: return RelayColor.error.opacity(0.08)
        default: return .clear
        }
    }
}

/// A small dot that breathes while a call runs.
private struct WorkPulse: View {
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(RelayColor.neutral7)
            .frame(width: 5, height: 5)
            .opacity(dim ? 0.3 : 1)
            .frame(width: 8, height: 8)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { dim = true }
            }
            .accessibilityLabel("Running")
    }
}

/// Under the newest message while the agent works, as on the Mac: "George
/// is running a command · 1m 12s".
struct WorkingRow: View {
    let name: String
    let work: AgentWork

    var body: some View {
        HStack(spacing: 8) {
            WorkPulse()
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Text(label(at: timeline.date))
                    .relayTextStyle(.caption)
                    .monospacedDigit()
            }
        }
        .foregroundStyle(RelayColor.neutral7)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) is \(work.activity ?? "working")")
    }

    private func label(at date: Date) -> String {
        let doing = "\(name) is \(work.activity ?? "working")"
        guard let since = work.since else { return doing }
        return doing + " · " + WorkSummary.elapsed(date.timeIntervalSince1970 - since)
    }
}

/// The agent's to-do list over the dock while something on it is left.
struct WorkTodoCard: View {
    let todos: [WorkTodo]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(todos.enumerated()), id: \.offset) { _, todo in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark(todo.status)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    Text(todo.text)
                        .relayTextStyle(.caption)
                        .strikethrough(todo.status == .completed, color: RelayColor.neutral7)
                        .foregroundStyle(todo.status == .inProgress ? RelayColor.neutral10 : RelayColor.neutral7)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(FeedGlass())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("To-do list")
    }

    @ViewBuilder
    private func mark(_ status: WorkTodo.Status) -> some View {
        switch status {
        case .completed:
            LucideImage(.check, size: 12).foregroundStyle(RelayColor.neutral7).frame(width: 14, height: 14)
        case .inProgress:
            Circle().fill(RelayColor.neutral10).frame(width: 6, height: 6).frame(width: 14, height: 14)
        case .pending:
            Circle().strokeBorder(RelayColor.neutral6, lineWidth: 1.2).frame(width: 10, height: 10)
                .frame(width: 14, height: 14)
        }
    }
}

/// How much context the conversation fills, and the 5-hour limit's ring,
/// as under the Mac chat's text box.
struct WorkUsageLine: View {
    let work: AgentWork

    static func shows(_ work: AgentWork?) -> Bool {
        work?.contextLabel != nil || work?.fiveHourUsed != nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if let label = work.contextLabel {
                Text(label)
                    .relayTextStyle(.caption)
                    .accessibilityLabel("Context used: \(label)")
            }
            if let used = work.fiveHourUsed {
                if work.contextLabel != nil {
                    Circle().fill(RelayColor.neutral7).frame(width: 3, height: 3).accessibilityHidden(true)
                }
                HStack(spacing: 5) {
                    Text("5hr").relayTextStyle(.caption)
                    LimitRing(used: used)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(fiveHourLabel(used))
            }
        }
        .foregroundStyle(RelayColor.neutral7)
        .frame(height: 20)
    }

    private func fiveHourLabel(_ used: Double) -> String {
        let percent = "\(Int(used.rounded()))% of the 5-hour limit used"
        guard let resets = work.fiveHourResetsAt else { return percent }
        let date = Date(timeIntervalSince1970: resets)
        return percent + ", resets at " + date.formatted(.dateTime.hour().minute())
    }
}

/// The Mac's 5-hour ring: twelve 3 pt dots, lit clockwise from the top with
/// the share used, all turning from white to yellow, orange, red and dark red.
struct LimitRing: View {
    let used: Double

    static let dots = 12
    static let radius: CGFloat = DotMatrix.pitch / (2 * sin(CGFloat.pi / CGFloat(dots)))
    static let size = ((radius + DotMatrix.diameter / 2) * 2).rounded(.up)

    static func lit(_ used: Double, of count: Int = dots) -> Int {
        guard used > 0, count > 0 else { return 0 }
        return min(count, max(1, Int((used / 100 * Double(count)).rounded())))
    }

    /// White, yellow, orange, red and dark red, past 25, 50, 75 and 90%.
    static func color(_ used: Double) -> Color {
        let stops: [Color] = [RelayColor.neutral10, Color(hex: 0xFFC633), Color(hex: 0xF2700C),
                              Color(hex: 0xF41509), Color(hex: 0x920C05)]
        return stops[[25.0, 50, 75, 90].filter { used >= $0 }.count]
    }

    static let unlit = Color(hex: 0x2A2A2A)

    var body: some View {
        let lit = Self.lit(used)
        let color = Self.color(used)
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = DotMatrix.diameter / 2
            for index in 0..<Self.dots {
                let angle: CGFloat = CGFloat(index) / CGFloat(Self.dots) * 2 * .pi - .pi / 2
                let x: CGFloat = center.x + Self.radius * cos(angle)
                let y: CGFloat = center.y + Self.radius * sin(angle)
                let dot = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                context.fill(dot, with: .color(index < lit ? color : Self.unlit))
            }
        }
        .frame(width: Self.size, height: Self.size)
    }
}

/// A row of 3 pt dots as wide as its bubble, lit from the left with the share used.
private struct DotBar: View {
    let used: Double

    var body: some View {
        let color = LimitRing.color(used)
        Canvas { context, size in
            let d = DotMatrix.diameter
            let count = max(1, Int((size.width - d) / DotMatrix.pitch) + 1)
            let lit = LimitRing.lit(used, of: count)
            for index in 0..<count {
                let dot = Path(ellipseIn: CGRect(x: CGFloat(index) * DotMatrix.pitch, y: 0, width: d, height: d))
                context.fill(dot, with: .color(index < lit ? color : LimitRing.unlit))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: DotMatrix.diameter)
        .accessibilityLabel("\(Int(used.rounded()))% used")
    }
}

/// RR-642: what a command printed, as the Mac's chat draws it: bars,
/// fields, tables, folded lists, Markdown and diffs.
struct CommandReportView: View {
    let report: CommandReport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(report.parts.enumerated()), id: \.offset) { _, part in view(part) }
        }
        .foregroundStyle(RelayColor.neutral10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(_ part: CommandReport.Part) -> some View {
        switch part {
        case .meter(let meter):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Self.title(meter.title)
                    Spacer(minLength: 0)
                    Text(meter.value)
                        .relayTextStyle(.subtitle)
                        .foregroundStyle(RelayColor.neutral10.opacity(0.8))
                        .monospacedDigit()
                }
                DotBar(used: meter.used)
                if let detail = meter.detail {
                    Text(detail).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        case .fields(let title, let fields):
            VStack(alignment: .leading, spacing: 6) {
                if let title { Self.title(title) }
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                        GridRow {
                            Text(field.name).foregroundStyle(RelayColor.neutral7)
                            Text(verbatim: field.value).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .relayTextStyle(.subtitle)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                }
            }
        case .table(let title, let header, let rows):
            VStack(alignment: .leading, spacing: 6) {
                if let title { Self.title(title) }
                ScrollView(.horizontal, showsIndicators: false) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                                Text(cell).foregroundStyle(RelayColor.neutral7)
                            }
                        }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            GridRow {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in Text(verbatim: cell) }
                            }
                        }
                    }
                    .relayTextStyle(.caption)
                    .lineLimit(1)
                }
            }
        case .markdown(let text):
            MarkdownView(blocks: MarkdownBlocks.parse(text))
        case .list(let title, let groups):
            ReportList(title: title, groups: groups)
        case .picture(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: text)
                    .font(.system(size: 11, design: .monospaced))
                    .fixedSize()
                    .padding(8)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.6)))
        case .diff(let lines):
            WorkDiffView(lines: lines)
        }
    }

    static func title(_ text: String) -> some View {
        Text(text)
            .relayTextStyle(.section)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A long list, such as `/context all`'s MCP tools, folded behind its title
/// and count until tapped.
private struct ReportList: View {
    let title: String
    let groups: [CommandReport.Group]
    @State private var expanded = false

    private var count: Int { groups.reduce(0) { $0 + $1.items.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                RelayHaptics.tap()
                withAnimation(RelayMotion.enter) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    LucideImage(.chevronRight, size: 12).rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(title).relayTextStyle(.section).lineLimit(1)
                    Text("\(count)").relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7).monospacedDigit()
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.relayPlain)
            .accessibilityLabel("\(title), \(count) items")
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 4) {
                            if let name = group.name {
                                Text(name).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                            }
                            Text(verbatim: group.items.joined(separator: "\n"))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(RelayColor.neutral10.opacity(0.8))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.leading, 20)
                .transition(.relayRise)
            }
        }
    }
}

/// A snippet of what a command the phone sent printed, drawn as its parts.
struct CommandReportBubble: View {
    let report: CommandReport
    let title: String
    let meta: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 12) {
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(RelayColor.neutral7)
                        .lineLimit(1)
                }
                CommandReportView(report: report)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FeedGlass())
            Text(meta).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
