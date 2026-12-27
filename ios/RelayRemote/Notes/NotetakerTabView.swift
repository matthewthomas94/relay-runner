import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

/// What the Notetaker tab shows and how it asks for more: the live session's
/// notes, or fixed sample data for a screenshot.
struct NotesFeed {
    var notes: NotesState?
    var isUnreachable = false
    var appUnavailable = false
    /// The Mac's Relay Runner predates notes on the phone.
    var unsupported = false
    var refresh: () -> Void = {}
    var retryConnection: () -> Void = {}

    @MainActor
    init(session: RemoteSession?) {
        guard let session else {
            isUnreachable = true
            return
        }
        notes = session.notes
        // As the Workspace tab: only once the connection grace has passed.
        isUnreachable = session.isOutage && !session.appUnavailable
        appUnavailable = session.appUnavailable
        unsupported = session.notesUnsupported
        refresh = { session.requestNotes() }
        retryConnection = { session.retryNow() }
    }

    init(sample: NotesState?, isUnreachable: Bool = false, unsupported: Bool = false) {
        notes = sample
        self.isUnreachable = isUnreachable
        self.unsupported = unsupported
    }

    /// The Mac answered with its last good list, or could not be asked. Not
    /// while unreachable: that banner wins.
    var isStale: Bool { notes?.stale == true && notes?.error == nil && !isUnreachable && !unsupported }

    /// The Mac's latest entry for a note, whose title and status can still change.
    func entry(_ id: String) -> NoteEntry? { notes?.notes.first { $0.id == id } }
}

/// What the tab body is, from the feed.
enum NotetakerPhase: Equatable {
    case loading
    case list(NotesListing)
    case error(String)
    case unsupported

    /// Which kind of body shows; a refreshed list keeps the same one.
    var kind: Int {
        switch self {
        case .loading: 0
        case .list: 1
        case .error: 2
        case .unsupported: 3
        }
    }

    init(_ feed: NotesFeed, hiding deleted: Set<String> = [], now: Date = Date(), calendar: Calendar = .current) {
        if feed.unsupported {
            self = .unsupported
        } else if let notes = feed.notes {
            if let message = notes.error {
                self = .error(message)
            } else {
                self = .list(NotesListing(notes, hiding: deleted, now: now, calendar: calendar))
            }
        } else if feed.appUnavailable && !feed.isUnreachable {
            self = .error(WorkspacePhase.appNotRunning)
        } else {
            self = .loading
        }
    }
}

/// Notetaker (30): the Mac's notes, this week's and the earlier ones, with the
/// recordings still on their way to being notes at the top. A tapped note opens
/// over the list (`NoteSheetHost`). The dock (RR-671) works without a Mac.
struct NotetakerTabView: View {
    let model: AppModel
    var sample: NotesSample?

    /// Retry was tapped on the "Couldn't refresh" banner.
    @State private var isRetrying = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.hostsPanels) private var hostsPanels

    private var feed: NotesFeed { sample?.feed ?? NotesFeed(session: model.session) }
    private var cards: [RecordingsModel.Card] { sample?.cards ?? model.recordings.cards(beside: feed.notes) }
    private var dockState: NotetakerDockState {
        sample?.dock ?? NotetakerDockState(phase: model.recorder.phase, seconds: model.recorder.seconds,
                                           notice: model.recorder.notice)
    }

    var body: some View {
        let feed = feed
        let dockState = dockState
        let phase = NotetakerPhase(feed, hiding: model.notes.deleted).showing(cards, isUnreachable: feed.isUnreachable)
        ZStack(alignment: .bottom) {
            ZStack {
                if phase.kind == 0 {
                    content(phase, feed: feed).transition(.relaySkeleton)
                } else {
                    content(phase, feed: feed)
                        .id(phase.kind)
                        .transition(reduceMotion ? .opacity : .relayAfterSkeleton)
                }
            }
            .animation(RelayMotion.enter, value: phase.kind)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            NotetakerDock(state: dockState, actions: dockActions, drawsGlass: !hostsPanels)
                .hostedPanel(.notetaker, hosted: hostsPanels, textKey: dockState.layoutKey)
                .padding(.horizontal, RelayMetrics.barMargin)
                .padding(.bottom, ProjectTabStrip.bottomGap)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Drawn by `MainTabView`, above the open note and its scrim.
        .floatingBanner(banner(feed))
        .onAppear { if sample == nil { feed.refresh() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, sample == nil { feed.refresh() }
        }
    }

    private var dockActions: NotetakerDockActions {
        guard sample?.dock == nil else { return NotetakerDockActions() }
        let recorder = model.recorder
        return NotetakerDockActions(
            start: { recorder.start() }, pause: { recorder.pause() }, resume: { recorder.resume() },
            save: { recorder.save() }, cancel: { recorder.cancel() },
            openSettings: { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } })
    }

    @ViewBuilder
    private func content(_ phase: NotetakerPhase, feed: NotesFeed) -> some View {
        switch phase {
        case .loading:
            if feed.isUnreachable {
                Spacer()
            } else {
                NotesSkeleton()
            }
        case .error(let message):
            VStack(spacing: 12) {
                Text(message).relayTextStyle(.body).foregroundStyle(RelayColor.neutral7)
                Button("Retry") {
                    feed.retryConnection()
                    feed.refresh()
                }
                .buttonStyle(.relaySecondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unsupported:
            Text(NotesFailure.unsupported.message)
                .relayTextStyle(.body).foregroundStyle(RelayColor.neutral7)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .list(let listing):
            NotesList(listing: listing, cards: cards, rowID: model.recordings.rowID,
                      dimmed: feed.isUnreachable, bottomInset: NotetakerDock.reserved(dockState),
                      open: model.notes.open, retry: model.recordings.retry) { await refresh(feed) }
        }
    }

    /// Asks again and holds the pull-to-refresh spinner until the Mac answers
    /// or two seconds pass.
    private func refresh(_ feed: NotesFeed) async {
        let before = model.session?.notes
        feed.refresh()
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            if model.session?.notes != before { return }
        }
    }

    private func banner(_ feed: NotesFeed) -> RelayBanner? {
        if feed.isUnreachable {
            return RelayBanner(icon: .wifiOff, title: "Mac unreachable", message: "Check Wi-Fi or Tailscale.", isError: true,
                               action: .init(title: "Retry") { feed.retryConnection() })
        }
        guard feed.isStale else { return nil }
        let message = "Showing the last notes from your Mac."
        if isRetrying { return RelayBanner(icon: .refreshCw, title: "Retrying now", message: message, isBusy: true) }
        return RelayBanner(icon: .refreshCw, title: "Couldn’t refresh", message: message,
                           action: .init(title: "Retry") {
                               isRetrying = true
                               Task {
                                   await refresh(feed)
                                   isRetrying = false
                               }
                           })
    }
}

extension NotetakerPhase {
    /// Recordings on this phone show whatever the Mac says, or without it;
    /// while it is only being asked, the skeleton stays.
    func showing(_ cards: [RecordingsModel.Card], isUnreachable: Bool) -> NotetakerPhase {
        if cards.isEmpty || kind == 1 || (self == .loading && !isUnreachable) { return self }
        return .list(NotesListing(NotesState(notes: [])))
    }
}

/// The grouped notes, or "No notes yet".
private struct NotesList: View {
    let listing: NotesListing
    let cards: [RecordingsModel.Card]
    let rowID: (NoteEntry) -> String
    let dimmed: Bool
    let bottomInset: CGFloat
    let open: (NoteEntry) -> Void
    let retry: (String) -> Void
    let refresh: () async -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A card and the note it becomes are the same row, so it changes in place.
    private struct Row: Identifiable {
        let id: String
        var card: RecordingsModel.Card?
        var note: NoteEntry?
    }

    private struct Section {
        let period: NotesListing.Period
        let rows: [Row]
    }

    private var sections: [Section] {
        let weekStart = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        return [NotesListing.Period.thisWeek, .earlier].compactMap { period in
            let recordings = cards.filter { ($0.startedAt >= weekStart) == (period == .thisWeek) }
            let notes = listing.groups.first { $0.period == period }?.notes ?? []
            let rows = recordings.map { Row(id: $0.id, card: $0) } + notes.map { Row(id: rowID($0), note: $0) }
            return rows.isEmpty ? nil : Section(period: period, rows: rows)
        }
    }

    var body: some View {
        let sections = sections
        ScrollView {
            if sections.isEmpty {
                Text("No notes yet")
                    .relayTextStyle(.body).foregroundStyle(RelayColor.neutral7)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections, id: \.period) { section in
                        CardGroupHeading(title: section.period.rawValue, count: section.rows.count)
                            .accessibilityAddTraits(.isHeader)
                            .opacity(dimmed && section.rows.allSatisfy { $0.card == nil } ? 0.3 : 1)
                        VStack(spacing: 8) {
                            ForEach(section.rows) { row in
                                ZStack {
                                    if let note = row.note {
                                        Button { open(note) } label: { ListCard(eyebrow: note.eyebrow(), title: note.title) }
                                            .buttonStyle(CardButtonStyle())
                                            .accessibilityHint("Opens the note")
                                            .transition(.opacity)
                                            // What the phone still has works without the Mac.
                                            .opacity(dimmed ? 0.3 : 1)
                                    } else if let card = row.card {
                                        // Where it is, in place of a title.
                                        ListCard(eyebrow: card.eyebrow(), title: card.title, detail: card.reason,
                                                 action: card.reason == nil ? nil : .init(title: "Retry") { retry(card.id) })
                                            .transition(.opacity)
                                    }
                                }
                                .transition(.relayRise)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                    }
                    if listing.truncated {
                        Text("Showing the newest notes only.")
                            .relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, RelayMetrics.screenMargin)
                .padding(.top, 72)
                // The last note scrolls clear of the dock.
                .padding(.bottom, bottomInset)
                .animation(RelayMotion.move, value: bottomInset)
                .animation(RelayMotion.enter, value: dimmed)
                .animation(RelayMotion.enter, value: cards)
                // Notes arriving, leaving or changing group animate instead of
                // jumping; with Reduce Motion nothing moves.
                .animation(reduceMotion ? nil : RelayMotion.move, value: sections.map { $0.rows.map(\.id) })
            }
        }
        .refreshable { await refresh() }
        .modifier(CardListSurface(dimmed: false))
        .accessibilityElement(children: .contain)
    }
}

/// The list's skeleton: two headings with their counts and note cards, laid
/// out like the list.
private struct NotesSkeleton: View {
    private static let groups: [(heading: CGFloat, cards: Int)] = [(74, 3), (56, 3)]

    var body: some View {
        SkeletonField(label: "Loading notes") {
            // Pinned to the top: a list taller than the screen runs off its
            // bottom, as the real list does, instead of centring.
            Color.clear.overlay(alignment: .top) { list }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.groups.enumerated()), id: \.offset) { _, group in
                HStack(spacing: 8) {
                    SkeletonLine(width: group.heading, height: 14)
                    SkeletonLine(width: 10, height: 10)
                }
                VStack(spacing: 8) {
                    ForEach(0..<group.cards, id: \.self) { card in
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonLine(width: 130, height: 8).padding(.vertical, 4)
                            SkeletonLine(fraction: card == 1 ? 0.6 : 0.78, height: 12).padding(.vertical, 6)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .skeletonOutline(radius: 20)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
        }
        .padding(.horizontal, RelayMetrics.screenMargin)
        .padding(.top, 72)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}
