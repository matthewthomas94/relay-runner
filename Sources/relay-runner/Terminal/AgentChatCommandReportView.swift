import SwiftUI

/// RR-642: a printed command output the chat recognised, in a reply bubble:
/// bars, fields, tables, folded lists, Markdown and diffs, in the chat's own
/// styles.
struct AgentChatCommandReportView: View, Equatable {
    let report: AgentChatCommandReport
    var workingDirectory: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(report.parts.enumerated()), id: \.offset) { _, part in
                view(part)
            }
        }
        .foregroundStyle(ProgramBoardStyle.primaryText)
    }

    @ViewBuilder
    private func view(_ part: AgentChatCommandReport.Part) -> some View {
        switch part {
        case .meter(let meter):
            AgentChatCommandMeter(meter: meter)
        case .fields(let title, let fields):
            VStack(alignment: .leading, spacing: 6) {
                if let title { Self.title(title) }
                AgentChatCommandFields(fields: fields)
            }
        case .table(let title, let header, let rows):
            VStack(alignment: .leading, spacing: 6) {
                if let title { Self.title(title) }
                AgentChatTable(header: header, rows: rows,
                               context: AgentChatMarkdown.LinkContext(baseDirectory: workingDirectory))
            }
        case .markdown(let text):
            AgentChatMarkdownView(text: text, workingDirectory: workingDirectory)
        case .list(let title, let groups):
            AgentChatReportList(title: title, groups: groups)
        case .picture(let text):
            AgentChatCodeBlock(text: text)
        case .diff(let lines):
            AgentChatDiffView(lines: lines)
        }
    }

    static func title(_ text: String) -> some View {
        Text(text)
            .font(AppTypography.font(.sectionHeading, size: 14))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A share used: its title and figure, a dot-matrix bar that turns from
/// white to yellow, orange and red as the five-hour ring does, and a detail
/// such as when it resets.
private struct AgentChatCommandMeter: View {
    let meter: AgentChatCommandReport.Meter

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                AgentChatCommandReportView.title(meter.title)
                Spacer(minLength: 0)
                Text(meter.value)
                    .font(AppTypography.font(.body, size: 14))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                    .monospacedDigit()
                    .textSelection(.enabled)
            }
            AgentChatDotBar(used: meter.used)
            if let detail = meter.detail {
                Text(detail)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(minWidth: 260)
        .accessibilityElement(children: .combine)
    }
}

/// A row of the ring's 3 pt dots, as wide as the bubble, lit from the left
/// with the share used.
struct AgentChatDotBar: View {
    let used: Double

    /// Dots lit of `count` for a share used: any use lights the first.
    static func lit(_ used: Double, of count: Int) -> Int {
        guard used > 0, count > 0 else { return 0 }
        return min(count, max(1, Int((used / 100 * Double(count)).rounded())))
    }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let color = AgentChatLimitRing.color(used)
        let scale = max(1, displayScale)
        Canvas { context, size in
            let r = DotMatrixStyle.dotRadius
            let pitch = DotMatrixStyle.pitch
            let count = max(1, Int((size.width - r * 2) / pitch) + 1)
            let lit = Self.lit(used, of: count)
            for index in 0..<count {
                let left: CGFloat = ((CGFloat(index) * pitch) * scale).rounded() / scale
                let dot = Path(ellipseIn: CGRect(x: left, y: 0, width: r * 2, height: r * 2))
                context.fill(dot, with: .color(index < lit ? color : AgentChatLimitRing.unlit))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: DotMatrixStyle.dotRadius * 2)
        .accessibilityLabel("\(Int(used.rounded()))% used")
    }
}

/// Name and value pairs: the names muted in one column, the values beside them.
private struct AgentChatCommandFields: View {
    let fields: [AgentChatCommandReport.Field]

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                GridRow {
                    Text(field.name)
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                    Text(verbatim: field.value)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(AppTypography.font(.body, size: 14))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
        }
    }
}

/// A long list, such as `/context all`'s MCP tools, folded behind its title
/// and count until opened.
private struct AgentChatReportList: View {
    let title: String
    let groups: [AgentChatCommandReport.Group]
    @State private var expanded = false
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { groups.reduce(0) { $0 + $1.items.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(RelayMotion.change(reduceMotion: reduceMotion)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    LucideImage(.chevronRight, size: 12)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(title)
                        .font(AppTypography.font(.sectionHeading, size: 14))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("\(count)")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
                .foregroundStyle(isHovered ? ProgramBoardStyle.primaryText : ProgramBoardStyle.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(RelayMotion.hover, value: isHovered)
            .accessibilityLabel("\(title), \(count) items")
            .accessibilityHint(expanded ? "Hides the list" : "Shows the list")

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 4) {
                            if let name = group.name {
                                Text(name)
                                    .font(AppTypography.font(.caption))
                                    .foregroundStyle(ProgramBoardStyle.mutedText)
                            }
                            Text(verbatim: group.items.joined(separator: "\n"))
                                .font(AppTypography.monospacedFont(size: 12))
                                .foregroundStyle(ProgramBoardStyle.secondaryText)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.leading, 20)
                .transition(.relayElement)
            }
        }
    }
}
