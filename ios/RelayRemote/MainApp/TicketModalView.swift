import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

/// What the ticket modal reads when it is not the Mac's: fixed sample data for
/// a screenshot (`--ticket-sample=<name>`, see `LaunchOptions`).
struct TicketSample {
    var row: WorkspaceTicket
    var workspace: WorkspaceState
    var reply: WorkspaceTicketDetail?
    var unsupported = false
    var isUnreachable = false
    /// Debug: the reply arrives this long after the modal opens, to watch
    /// the loading hand-over (`--ticket-sample=arrive`).
    var arrivesAfter: Duration?
}

/// The Workspace tab's ticket modal (RR-551): the tapped ticket, header from
/// its row at once, then its text rendered from Markdown. Read-only.
struct TicketModalView: View {
    let model: AppModel
    var sample: TicketSample?

    @State private var timedOut = false
    /// Debug: whether a delayed sample reply has arrived.
    @State private var sampleArrived = false
    @Environment(\.scenePhase) private var scenePhase

    /// How long the body may wait before the modal says the Mac is not answering.
    static let answerTimeout: Duration = .seconds(12)

    private var session: RemoteSession? { sample == nil ? model.session : nil }

    private var reading: WorkspaceTicketReading? {
        guard let row = sample?.row ?? model.shownTicket else { return nil }
        if let sample {
            let arrived = sample.arrivesAfter == nil || sampleArrived
            return WorkspaceTicketReading(row: row, workspace: sample.workspace, reply: arrived ? sample.reply : nil,
                                          unsupported: sample.unsupported)
        }
        let key = SessionCore.ticketKey(projectID: row.projectId, ticketID: row.id)
        return WorkspaceTicketReading(row: row, workspace: session?.workspace, reply: session?.workspaceTickets[key],
                                      unsupported: session?.ticketUnsupported ?? false, timedOut: timedOut)
    }

    private var isUnreachable: Bool {
        if let sample { return sample.isUnreachable }
        return session.map { MacSessionStatus($0).phase == .unreachable } ?? true
    }

    var body: some View {
        RelayModal(isPresented: model.isTicketOpen, origin: model.ticketOrigin, onClose: { model.closeTicket() },
                   refresh: sample == nil ? refresh : nil) {
            if let reading { TicketHeader(reading: reading) }
        } content: {
            if let reading {
                TicketBody(state: reading.body, dimmed: isUnreachable, retry: retry)
            }
        }
        .task(id: model.isTicketOpen ? model.ticketRequests : -1) {
            if let delay = sample?.arrivesAfter, model.isTicketOpen {
                sampleArrived = false
                try? await Task.sleep(for: delay)
                sampleArrived = true
            }
            guard model.isTicketOpen, sample == nil, let row = model.shownTicket else { return }
            timedOut = false
            session?.requestWorkspaceTicket(projectID: row.projectId, ticketID: row.id)
            try? await Task.sleep(for: Self.answerTimeout)
            if !Task.isCancelled { timedOut = true }
        }
        // A connection that comes back, or the app returning, asks again; the text on screen stays.
        .onChange(of: session?.state) { _, state in
            if model.isTicketOpen, state == .connected || state == .connectedToApp { model.refreshTicket() }
        }
        .onChange(of: scenePhase) { _, phase in
            if model.isTicketOpen, phase == .active { model.refreshTicket() }
        }
    }

    /// Pull to refresh: asks again and holds the spinner until the Mac answers or two seconds pass.
    private func refresh() async {
        let before = reading?.body
        model.refreshTicket()
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            if reading?.body != before { return }
        }
    }

    private func retry() {
        session?.retryNow()
        model.refreshTicket()
    }
}

/// The ticket id and project on one small line, the title, and the status in
/// words with the owning agent: no page title, no pills or lights.
private struct TicketHeader: View {
    let reading: WorkspaceTicketReading

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(reading.eyebrow).relayScaledTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
            Text(reading.title)
                .relayScaledTextStyle(.cardTitle).foregroundStyle(RelayColor.neutral10)
                .fixedSize(horizontal: false, vertical: true)
            Text(reading.statusLine).relayScaledTextStyle(.body).foregroundStyle(RelayColor.neutral10)
        }
    }
}

/// The scrolling part: a skeleton of the text while it loads, the rendered
/// text, or one line and Retry. The skeleton's dots scatter out, then the
/// text fades in from a light blur (user, 2026-11-28: the spinner flashed
/// and the panel jumped).
private struct TicketBody: View {
    let state: WorkspaceTicketReading.Body
    let dimmed: Bool
    let retry: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Which kind of state shows; a new text for the same ticket keeps it.
    private var kind: Int {
        switch state {
        case .loading: 0
        case .text: 1
        case .error: 2
        case .unsupported: 3
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if kind == 0 {
                TicketSkeleton().transition(.relaySkeleton)
            } else {
                content
                    .id(kind)
                    .transition(reduceMotion ? .opacity : .relayAfterSkeleton)
            }
        }
        .animation(RelayMotion.enter, value: kind)
        .padding(.top, 4)
        .opacity(dimmed ? 0.3 : 1)
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state {
            case .loading:
                EmptyView()
            case .text(let markdown, let truncated):
                MarkdownView(blocks: MarkdownBlocks.parse(markdown))
                if truncated {
                    Text("Open on your Mac to read the rest.")
                        .relayScaledTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                }
            case .error(let message):
                Text(message).relayScaledTextStyle(.body).foregroundStyle(RelayColor.neutral7)
                Button("Retry", action: retry).buttonStyle(.relaySecondary)
            case .unsupported:
                Text(WorkspaceTicketReading.unsupportedMessage)
                    .relayScaledTextStyle(.body).foregroundStyle(RelayColor.neutral7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The ticket text's skeleton: a heading and a paragraph, then a heading
/// and a short list, the shape most tickets take.
private struct TicketSkeleton: View {
    var body: some View {
        SkeletonField(label: "Loading the ticket") {
            VStack(alignment: .leading, spacing: 12) {
                // Spaced like the rendered Markdown (RR-604): the paragraph
                // under its heading, list items indented and a line apart.
                SkeletonLine(width: 110, height: 14).padding(.top, 14)
                SkeletonLine(fraction: 1).padding(.top, 14)
                SkeletonLine(fraction: 0.94)
                SkeletonLine(fraction: 0.62)
                SkeletonLine(width: 150, height: 14).padding(.top, 14)
                ForEach([0.72, 0.56, 0.66], id: \.self) { share in
                    HStack(spacing: 18) {
                        SkeletonLine(width: 10)
                        SkeletonLine(fraction: share)
                    }
                    .padding(.vertical, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Markdown

/// The blocks of a ticket body in the design system's type: Bai Jamjuree,
/// white on the panel. Headings, paragraphs, lists with read-only task boxes,
/// quotes, and tables and code blocks that scroll sideways. Links open in the
/// system browser.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    /// RR-668: an agent's code, which can hold output lined up in columns.
    var fixedWidthCode = false

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    Text(styled(text, style: Self.headingStyle(level)))
                        .relayScaledTextStyle(Self.headingStyle(level))
                        .padding(.top, level <= 2 ? 8 : 0)
                        .accessibilityAddTraits(.isHeader)
                case .paragraph(let text):
                    Text(styled(text, style: .body)).relayScaledTextStyle(.body)
                case .list(let items):
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            ListItemRow(item: item, text: styled(item.text, style: .body))
                        }
                    }
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Group {
                            if fixedWidthCode {
                                Text(verbatim: code).font(SnippetBubble.codeFont).lineSpacing(3)
                            } else {
                                Text(code).relayScaledTextStyle(.caption)
                            }
                        }
                            .foregroundStyle(RelayColor.neutral10)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(12)
                    }
                    .background(RoundedRectangle(cornerRadius: RelayMetrics.buttonRadius, style: .continuous)
                        .fill(RelayGlass.raised.tint))
                case .table(let header, let rows):
                    table(header: header, rows: rows)
                case .quote(let text):
                    Text(styled(text, style: .body)).relayScaledTextStyle(.body)
                        .foregroundStyle(RelayColor.neutral7)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Capsule().fill(RelayColor.neutral6).frame(width: 2)
                        }
                case .rule:
                    Rectangle().fill(RelayColor.neutral6.opacity(0.5)).frame(height: 1).padding(.vertical, 4)
                }
            }
        }
        .foregroundStyle(RelayColor.neutral10)
        .tint(RelayColor.neutral10)
        .environment(\.openURL, OpenURLAction { Self.opensInTheBrowser($0) ? .systemAction : .discarded })
    }

    /// Wide cells wrap, and a table wider than its bubble scrolls sideways.
    private func table(header: [AttributedString], rows: [[AttributedString]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        cellText(cell).foregroundStyle(RelayColor.neutral7)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Rectangle().fill(RelayColor.neutral6.opacity(0.4)).frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in cellText(cell) }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func cellText(_ text: AttributedString) -> some View {
        CellWidth(limit: Self.cellWidth * scale) {
            Text(styled(text, style: .subtitle)).relayScaledTextStyle(.subtitle)
        }
    }

    static let cellWidth: CGFloat = 220

    static func headingStyle(_ level: Int) -> RelayTextStyle {
        switch level {
        case 1: return .titleL
        case 2: return .cardTitle
        default: return .section
        }
    }

    /// Only web and mail links leave the app.
    static func opensInTheBrowser(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Fonts and colours for the inline runs: bold is SemiBold, inline code
    /// sits on the secondary surface, links are underlined.
    private func styled(_ text: AttributedString, style: RelayTextStyle) -> AttributedString {
        var result = text
        let regular = style.font(scaledBy: scale)
        let semibold = RelayTextStyle(weight: .semiBold, size: style.size, lineHeight: style.lineHeight).font(scaledBy: scale)
        for run in text.runs {
            let range = run.range
            let intent = run.inlinePresentationIntent ?? []
            var font = style.weight == .semiBold || intent.contains(.stronglyEmphasized) ? semibold : regular
            if intent.contains(.emphasized) { font = font.italic() }
            result[range].font = font
            if intent.contains(.code) {
                // Text would set inline code in the system monospace face; the design system has one family.
                result[range].inlinePresentationIntent = nil
                result[range].backgroundColor = RelayColor.neutral4
            }
            if run.link != nil {
                result[range].underlineStyle = .single
                result[range].foregroundColor = RelayColor.neutral10
            }
        }
        return result
    }
}

/// As wide as its text on one line, up to `limit`, past which it wraps. A
/// frame's `maxWidth` does not do this in a view that scrolls sideways, where
/// no width is proposed.
private struct CellWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let ideal = text.sizeThatFits(.unspecified)
        return ideal.width <= limit ? ideal : text.sizeThatFits(ProposedViewSize(width: limit, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: min(bounds.width, limit), height: nil))
    }
}

private struct ListItemRow: View {
    let item: MarkdownListItem
    let text: AttributedString

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker.frame(minWidth: 20 * scale, alignment: .leading)
            Text(text).relayScaledTextStyle(.body)
        }
        .padding(.leading, CGFloat(item.depth) * 16)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var marker: some View {
        switch item.marker {
        case .bullet:
            Text("•").relayScaledTextStyle(.body).foregroundStyle(RelayColor.neutral7)
        case .number(let number):
            Text("\(number).").relayScaledTextStyle(.body).foregroundStyle(RelayColor.neutral7)
        case .task(let checked):
            ZStack {
                // The library's `square` is the stop icon, with a square inside.
                RoundedRectangle(cornerRadius: 2 * scale).strokeBorder(lineWidth: 1.7 * scale)
                    .frame(width: 17 * scale, height: 17 * scale)
                    .frame(width: 20 * scale, height: 20 * scale)
                if checked { LucideImage(.check, size: 13 * scale) }
            }
            .foregroundStyle(checked ? RelayColor.neutral10 : RelayColor.neutral7)
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 * scale }
            .accessibilityLabel(checked ? "Done" : "Not done")
        }
    }
}

// MARK: - Debug samples

extension TicketSample {
    /// Debug-only sample for `--ticket-sample=<name>`, matching a row of the
    /// `--workspace-sample` list; nil in release builds and for an unknown name.
    static func debugSample(_ name: String?, unreachable: Bool = false) -> TicketSample? {
        #if DEBUG
        guard let name else { return nil }
        let row = WorkspaceTicket(id: "TJ-42", title: "Offline map tiles for saved trails", status: .inProgress,
                                  projectId: "p1", agent: "george")
        var workspace = WorkspaceState(
            projects: [WorkspaceProject(id: "p1", name: "trail-journal")], tickets: [row])
        func reply(_ markdown: String? = nil, truncated: Bool? = nil, error: String? = nil) -> WorkspaceTicketDetail {
            WorkspaceTicketDetail(projectId: "p1", ticketId: "TJ-42", title: row.title, status: .inProgress,
                                  agent: "george", markdown: markdown, truncated: truncated, error: error)
        }
        var sample = TicketSample(row: row, workspace: workspace, reply: nil, isUnreachable: unreachable)
        switch name {
        case "loading": break
        case "error": sample.reply = WorkspaceTicketDetail(projectId: "p1", ticketId: "TJ-42", error: "That ticket no longer exists.")
        case "unsupported": sample.unsupported = true
        case "long": sample.reply = reply(sampleMarkdown + "\n" + sampleMarkdown)
        case "truncated": sample.reply = reply(sampleMarkdown, truncated: true)
        case "arrive":
            sample.reply = reply(sampleMarkdown)
            sample.arrivesAfter = .milliseconds(1200)
        case "done":
            workspace.tickets = []
            sample.workspace = workspace
            sample.reply = reply("## Description\n\nShipped.\n")
        default: sample.reply = reply(sampleMarkdown)
        }
        return sample
        #else
        return nil
        #endif
    }

    #if DEBUG
    /// Two headings, a paragraph, a bulleted list, a task list, inline code, a code block and a link.
    static let sampleMarkdown = """
    ## Description

    Saved trails should open with their map when there is **no signal**. Download the tiles *when the trail is saved*, keep them in `Caches`, and follow the [tile usage policy](https://example.com/tiles).

    ### Acceptance criteria

    - A saved trail's map opens offline
    - Tiles older than 30 days are refreshed
    - Removing a trail frees its tiles

    - [x] Download tiles on save
    - [ ] Show download progress on the card

    ```swift
    let missing = trail.tiles.filter { !cache.contains($0) }
    ```
    """
    #endif
}
