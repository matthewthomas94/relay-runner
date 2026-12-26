import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

/// The selected agent's chat, newest at the bottom. It fades out at its top
/// edge with an alpha mask on the feed itself, and has no background; the
/// state glows draw over it (`MainTabView`).
struct AgentChatFeed: View {
    let name: String
    let messages: [ChatMessage]
    var speakingSeq: Int?
    /// The reply the dock's Play will play (Queue mode): a Border Beam in
    /// the playback purple runs round its edge (user, 2026-11-28).
    var waitingSeq: Int?
    /// RR-644: the card the Mac's chat shows for this agent, at the foot of
    /// the chat, and how its answers go to the Mac.
    var promptCard: PromptCardModel?
    var answerPrompt: (PromptAnswer) -> Bool = { _ in false }
    /// The agent's work as the Mac's chat shows it: while it works, the
    /// working row sits under the newest message, as on the Mac.
    var work: AgentWork?
    /// RR-561: how many of the oldest messages are not laid out yet. A long
    /// chat's 200 rows take about 300 ms to lay out, and switching to its
    /// agent, coming back to the Agents tab and the launch all waited for
    /// that before their first frame. Only the newest `page` are laid out
    /// while the chat rests at its newest message; the rest join the first
    /// time it is scrolled up and comes to rest (`showHistory`).
    @State private var held: Int
    /// Where the chat is scrolled to, to put it back when rows join above.
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var paging = Paging()
    /// Scrolled up from the newest message, so "Jump to latest" shows.
    @State private var isAway = false
    /// A message arrived while scrolled up: the button says "New messages".
    @State private var hasUnseen = false
    @Environment(\.scenePhase) private var scenePhase

    /// Kept out of view state: a change here must not redraw the chat.
    private final class Paging {
        /// The held rows were asked for and have not been laid out yet.
        var pending = false
        /// How far the chat is scrolled up from its newest message.
        var fromBottom: CGFloat = 0
    }

    private struct Extent: Equatable {
        var height: CGFloat
        var offset: CGFloat
        var fromBottom: CGFloat
    }

    /// Rows laid out at a time: the newest 20, as on the Mac, and 20 more
    /// each time the chat comes to rest scrolled up (user, 2026-12-15).
    static let page = 20

    init(name: String, messages: [ChatMessage], speakingSeq: Int? = nil, waitingSeq: Int? = nil,
         promptCard: PromptCardModel? = nil, answerPrompt: @escaping (PromptAnswer) -> Bool = { _ in false },
         work: AgentWork? = nil) {
        self.name = name
        self.messages = messages
        self.speakingSeq = speakingSeq
        self.waitingSeq = waitingSeq
        self.promptCard = promptCard
        self.answerPrompt = answerPrompt
        self.work = work
        _held = State(initialValue: max(0, messages.count - Self.page))
    }

    static let topFade: CGFloat = 32
    /// The chat's own top fade: long and eased into the black behind, so
    /// messages dissolve under the header instead of looking cropped (user,
    /// 2026-11-28).
    static let headerFade: CGFloat = 170
    static let bottomFade: CGFloat = 24
    /// How far up from the newest message the chat counts as scrolled away,
    /// as on the Mac's chat.
    static let awayDistance: CGFloat = 48

    /// How far the chat is scrolled up from its newest message. The visible
    /// rect runs under the dock, which the bottom inset makes room for; the
    /// container size stops at the dock, so measured with it a chat resting
    /// at the bottom read as the dock's height up (Jump to latest stayed).
    static func fromBottom(contentHeight: CGFloat, bottomInset: CGFloat,
                           visibleHeight: CGFloat, offset: CGFloat) -> CGFloat {
        contentHeight + bottomInset - visibleHeight - offset
    }

    /// Whether a chat scrolled `fromBottom` points up from its newest
    /// message shows "Jump to latest".
    static func isAway(fromBottom: CGFloat) -> Bool {
        fromBottom > awayDistance
    }

    var body: some View {
        ScrollView {
            // Not lazy: a LazyVStack estimates the height of rows it has not
            // laid out, and with the bottom anchor the feed jumped past its
            // last message and could not scroll back up when long replies
            // came into view. A chat holds at most `ChatStore.limit` rows.
            VStack(spacing: 20) {
                // Only the newest reply with the playing seq: an older one may
                // share it from before the Mac restarted.
                let speakingID = speakingSeq.flatMap { seq in messages.last(where: { $0.seq == seq })?.id }
                let waitingID = waitingSeq.flatMap { seq in messages.last(where: { $0.seq == seq })?.id }
                ForEach(Self.shown(messages, held: held)) { message in
                    row(message, speaking: message.id == speakingID,
                        waiting: message.id == waitingID && message.id != speakingID)
                        // New rows rise in from below, unblurring as they
                        // settle, and the rows above ease up to make room
                        // (user, 2026-11-28: they popped in too fast).
                        .transition(.asymmetric(
                            insertion: .modifier(active: RelayHiddenModifier(hidden: 1),
                                                 identity: RelayHiddenModifier(hidden: 0))
                                .combined(with: .offset(y: 32)),
                            removal: .opacity))
                }
                // RR-644: rises in like a message; answered on either device, it fades away.
                if let promptCard {
                    PromptCardView(model: promptCard, agentName: name, answer: answerPrompt)
                        .transition(.asymmetric(
                            insertion: .modifier(active: RelayHiddenModifier(hidden: 1),
                                                 identity: RelayHiddenModifier(hidden: 0))
                                .combined(with: .offset(y: 32)),
                            removal: .modifier(active: RelayHiddenModifier(hidden: 1),
                                               identity: RelayHiddenModifier(hidden: 0))))
                } else if let work, work.working {
                    // The agent waits on the person when a card shows, so the card replaces it.
                    WorkingRow(name: name, work: work)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, RelayMetrics.screenMargin)
            .padding(.top, Self.topFade)
            .padding(.bottom, Self.bottomFade)
            // RR-589: keyed on the rows themselves, not their count. A full
            // chat drops its oldest row as each new one joins, so its count
            // stays at `ChatStore.limit` and nothing rose in. Rows there when
            // the chat appears are its first value and stay still.
            .animation(Self.entrance(scenePhase), value: Self.entranceKey(messages))
            .animation(RelayMotion.enter, value: speakingSeq)
            .animation(Self.entrance(scenePhase), value: promptCard != nil)
            .animation(RelayMotion.enter, value: work?.working == true)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.bottom)
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            if phase == .idle { showHistory() }
        }
        // Rows added above a scrolled chat would push what is being read
        // down the screen, so it is moved back by their height in the same
        // layout pass.
        .onScrollGeometryChange(for: Extent.self) { geometry in
            Extent(height: geometry.contentSize.height, offset: geometry.contentOffset.y,
                   fromBottom: Self.fromBottom(contentHeight: geometry.contentSize.height,
                                               bottomInset: geometry.contentInsets.bottom,
                                               visibleHeight: geometry.visibleRect.height,
                                               offset: geometry.contentOffset.y))
        } action: { old, new in
            paging.fromBottom = new.fromBottom
            let away = Self.isAway(fromBottom: new.fromBottom)
            if away != isAway { isAway = away }
            if !away, hasUnseen { hasUnseen = false }
            guard paging.pending, new.height > old.height else { return }
            paging.pending = false
            position.scrollTo(y: new.offset + new.height - old.height)
        }
        .onChange(of: messages.last?.id) { _, _ in
            if isAway { hasUnseen = true }
        }
        // Dragging the chat down pulls the keyboard away with it.
        .scrollDismissesKeyboard(.interactively)
        // Only the top edge fades, under the agent; the bottom scrolls straight
        // under the dock's glass (user, 2026-11-27).
        .mask {
            VStack(spacing: 0) {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0), location: 0),
                    .init(color: .black.opacity(0.04), location: 0.12),
                    .init(color: .black.opacity(0.2), location: 0.3),
                    .init(color: .black.opacity(0.5), location: 0.5),
                    .init(color: .black.opacity(0.78), location: 0.7),
                    .init(color: .black.opacity(0.94), location: 0.86),
                    .init(color: .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.headerFade)
                Rectangle().fill(.black)
            }
            // The mask reaches under the bars, so the list shows through
            // their glass instead of stopping at their edge.
            .ignoresSafeArea(edges: .bottom)
        }
        // As on the Mac's chat: scrolled up, a button above the dock goes
        // back to the newest message, and says so when one has arrived.
        .overlay(alignment: .bottom) {
            ZStack {
                if isAway, !messages.isEmpty {
                    JumpToLatestButton(hasUnseen: hasUnseen) { jumpToLatest() }
                        .padding(.bottom, 8)
                        .transition(.relayRise)
                }
            }
            .animation(RelayMotion.enter, value: isAway)
        }
    }

    private func jumpToLatest() {
        hasUnseen = false
        withAnimation(RelayMotion.move) { position.scrollTo(edge: .bottom) }
    }

    /// The rows laid out: all but the `held` oldest. A chat that got shorter
    /// still shows its newest page.
    static func shown(_ messages: [ChatMessage], held: Int) -> ArraySlice<ChatMessage> {
        messages.dropFirst(min(held, max(0, messages.count - page)))
    }

    /// RR-589: what the entrance is keyed on, the rows by identity in order.
    /// It changes whenever a row joins, however many leave with it; a row
    /// that only changes (a spoken message sent, a reply starting to play)
    /// keeps its identity and does not rise in again.
    static func entranceKey(_ messages: [ChatMessage]) -> [ChatMessage.ID] {
        messages.map(\.id)
    }

    /// RR-589: rows that join while the app is away (backgrounded, or the
    /// app switcher) are in place on return, never rising in late.
    static func entrance(_ phase: ScenePhase) -> Animation? {
        phase == .active ? feedChange : nil
    }

    /// The chat has come to rest scrolled up from its newest message: the
    /// reader is going back, so the next page of held rows is laid out. Never under a
    /// moving finger or a coasting chat, where placing it again would stop
    /// the scroll.
    private func showHistory() {
        guard held > 0, paging.fromBottom > 1 else { return }
        RelayPerf.untilFrame("ChatHistory")
        paging.pending = true
        held = max(0, held - Self.page)
    }

    /// RR-668: one row of any kind the Mac's chat can show. No `default`, so
    /// a new kind does not compile until it is drawn here.
    @ViewBuilder
    func row(_ message: ChatMessage, speaking: Bool, waiting: Bool) -> some View {
        switch message.kind {
        case .messageChat, .messageVoice, .messagePhone, .messageTerminal:
            VStack(alignment: .trailing, spacing: 6) {
                VStack(alignment: .leading, spacing: 8) {
                    if !message.text.isEmpty {
                        Text(message.text)
                            .relayTextStyle(.body)
                            .foregroundStyle(RelayColor.neutral10)
                    }
                    // The files sent with it, by name (user, 2026-11-28).
                    ForEach(Array((message.files ?? []).enumerated()), id: \.offset) { _, name in
                        HStack(spacing: 6) {
                            LucideImage(.paperclip, size: 14)
                            Text(name).relayTextStyle(.caption).lineLimit(1).truncationMode(.middle)
                        }
                        .foregroundStyle(RelayColor.neutral7)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .modifier(FeedGlass(glass: .raised))
                .opacity(message.pending == true ? 0.6 : 1)
                .animation(RelayMotion.enter, value: message.pending == true)
                // RR-557: a spoken message waiting for the Mac or its agent.
                ZStack(alignment: .trailing) {
                    // Sent from this phone, or where the Mac says it came from.
                    meta(message.pending == true ? "You · Waiting to send"
                         : "\(message.rowKind?.sender ?? "You") · \(Self.time(message.date))")
                        .id(message.pending == true)
                        .transition(.relayControlSwap)
                }
                .animation(RelayMotion.enter, value: message.pending == true)
            }
            .padding(.leading, 72)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .reply, .question:
            VStack(alignment: .leading, spacing: 6) {
                // Web and mail addresses open when tapped, and a long press
                // copies the reply (user, 2026-11-28).
                VStack(alignment: .leading, spacing: 6) {
                    // RR-638: the messenger's acknowledgement, above the reply it led to.
                    if let acknowledgement = message.acknowledgement {
                        Text(acknowledgement)
                            .relayTextStyle(.caption)
                            .foregroundStyle(RelayColor.neutral7)
                    }
                    if message.rowKind == nil {
                        Text(Self.linked(message.text))
                            .relayTextStyle(.body)
                            .foregroundStyle(RelayColor.neutral10)
                            .tint(RelayColor.neutral10)
                            .textSelection(.enabled)
                    } else {
                        ReplyMarkdown(text: message.text).equatable()
                    }
                }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .modifier(FeedGlass())
                    // The purple dot matrix runs round the reply Play will
                    // play; the dock's buttons have no glow (user, 2026-12-14).
                    .playbackBeam(active: waiting, cornerRadius: RelayMetrics.panelRadius)
                // RR-617: a card per web link, its preview fetched by the Mac.
                LinkCardList(text: message.text)
                // "speaking" swaps in and out without the two lines overlapping.
                ZStack(alignment: .leading) {
                    Text(speaking ? "\(name) · speaking" : "\(name) · \(Self.time(message.date))")
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral7)
                        .id(speaking)
                        .transition(.relayControlSwap)
                }
            }
            .padding(.trailing, 51)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .commandOutput:
            CommandReportBubble(report: message.report ?? Self.printed(message.text), title: "",
                                meta: "\(name) · \(Self.time(message.date))")
        case .media:
            // RR-588: an image, GIF or video the agent sent, its caption under it.
            // RR-617: a snippet to copy, its title above it.
            if let media = message.media, media.kind == .snippet, let report = media.report {
                // RR-642: what a command printed, drawn as its parts.
                CommandReportBubble(report: report, title: message.text, meta: "\(name) · \(Self.time(message.date))")
            } else if let media = message.media, media.kind == .snippet {
                SnippetBubble(media: media, title: message.text, meta: "\(name) · \(Self.time(message.date))",
                              copy: message.snippet)
            } else if let media = message.media {
                MediaBubble(media: media, caption: message.text, meta: "\(name) · \(Self.time(message.date))")
            }
        case .tools:
            WorkToolRow(steps: message.tools ?? [])
        case .progress, .ticket, .worker, .notice, .allowed, .denied, .answered, .compaction, .other:
            statusRow(message)
        }
    }

    /// A quiet row, with the Mac's icon for its kind; one of a kind this
    /// build does not know is its text alone.
    private func statusRow(_ message: ChatMessage) -> some View {
        HStack(spacing: 10) {
            if let icon = message.kind.statusIcon.flatMap(LucideIcon.init(rawValue:)) {
                LucideImage(icon, size: 18)
            }
            Text(message.text).relayTextStyle(.caption)
        }
        .foregroundStyle(RelayColor.neutral7)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Output the Mac did not recognise, as the terminal printed it. The
    /// Mac's row holds it as a fenced block.
    static func printed(_ text: String) -> CommandReport {
        var lines = text.components(separatedBy: "\n")
        if lines.first == "```" { lines.removeFirst() }
        if lines.last == "```" { lines.removeLast() }
        return CommandReport(parts: [.picture(lines.joined(separator: "\n"))])
    }

    private func meta(_ text: String) -> some View {
        Text(text)
            .relayTextStyle(.caption)
            .foregroundStyle(RelayColor.neutral7)
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The message with its web and mail addresses as underlined links.
    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for match in linkDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
            guard let url = match.url, MarkdownView.opensInTheBrowser(url),
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = url
            result[lower..<upper].underlineStyle = .single
        }
        return result
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
    }

    /// No bounce: a message settles into place on the ease-out, rather than
    /// overshooting and springing back (user, 2026-11-28).
    static let feedChange = Animation.spring(duration: 0.7, bounce: 0)
}

/// RR-668: a reply as the Mac's chat draws it, its Markdown parsed once per text.
struct ReplyMarkdown: View, Equatable {
    let text: String

    private final class Parsed {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private static let cache = NSCache<NSString, Parsed>()

    static func blocks(_ text: String) -> [MarkdownBlock] {
        if let parsed = cache.object(forKey: text as NSString) { return parsed.blocks }
        let blocks = MarkdownBlocks.parse(text, keepsLineBreaks: true)
        cache.setObject(Parsed(blocks), forKey: text as NSString)
        return blocks
    }

    var body: some View {
        MarkdownView(blocks: Self.blocks(text), fixedWidthCode: true)
            .textSelection(.enabled)
    }
}

/// A chat surface's glass (radius 16): Liquid Glass tinted with the Figma
/// fill, applied to the content itself so the text always draws above it.
struct FeedGlass: ViewModifier {
    var glass: RelayGlass = .panel

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.panelRadius, style: .continuous)
        content
            .glassEffect(glass.liquid, in: shape)
            .environment(\.colorScheme, .dark)
    }
}

/// "Jump to latest", or "New messages" when one arrived while scrolled up:
/// the Mac chat's button on the phone's glass.
private struct JumpToLatestButton: View {
    let hasUnseen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LucideImage(.arrowUp, size: 14)
                    .rotationEffect(.degrees(180))
                ZStack {
                    Text(hasUnseen ? "New messages" : "Jump to latest")
                        .relayTextStyle(.caption)
                        .id(hasUnseen)
                        .transition(.relayControlSwap)
                }
                .animation(RelayMotion.enter, value: hasUnseen)
            }
            .foregroundStyle(RelayColor.neutral10)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .glassEffect(RelayGlass.panel.liquid, in: Capsule())
            .environment(\.colorScheme, .dark)
            // A finger-sized target round the small pill.
            .padding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.relayPlain)
        .accessibilityLabel(hasUnseen ? "New messages, jump to latest" : "Jump to latest")
    }
}
