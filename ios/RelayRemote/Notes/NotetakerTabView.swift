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

/// Notetaker (30): the Mac's notes, this week's and the earlier ones. A tapped
/// note opens over the list (`NoteSheetHost`). The tab has no panel above the
/// tab bar, so the list runs down to it as Settings does.
struct NotetakerTabView: View {
    let model: AppModel
    var sample: NotesFeed?

    /// Retry was tapped on the "Couldn't refresh" banner.
    @State private var isRetrying = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var feed: NotesFeed { sample ?? NotesFeed(session: model.session) }

    var body: some View {
        let feed = feed
        let phase = NotetakerPhase(feed, hiding: model.notes.deleted)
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
        // Drawn by `MainTabView`, above the open note and its scrim.
        .floatingBanner(banner(feed))
        .onAppear { if sample == nil { feed.refresh() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, sample == nil { feed.refresh() }
        }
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
            NotesList(listing: listing, dimmed: feed.isUnreachable, open: model.notes.open) { await refresh(feed) }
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

/// The grouped notes, or "No notes yet".
private struct NotesList: View {
    let listing: NotesListing
    let dimmed: Bool
    let open: (NoteEntry) -> Void
    let refresh: () async -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            if listing.isEmpty {
                Text("No notes yet")
                    .relayTextStyle(.body).foregroundStyle(RelayColor.neutral7)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 120)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(listing.groups, id: \.period) { group in
                        CardGroupHeading(title: group.period.rawValue, count: group.notes.count)
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 8) {
                            ForEach(group.notes, id: \.id) { note in
                                Button { open(note) } label: { ListCard(eyebrow: note.eyebrow(), title: note.title) }
                                    .buttonStyle(CardButtonStyle())
                                    .accessibilityHint("Opens the note")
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
                .padding(.bottom, AgentChatFeed.bottomFade)
                // Notes arriving, leaving or changing group animate instead of
                // jumping; with Reduce Motion nothing moves.
                .animation(reduceMotion ? nil : RelayMotion.move, value: listing.groups.map { $0.notes.map(\.id) })
            }
        }
        .refreshable { await refresh() }
        .modifier(CardListSurface(dimmed: dimmed))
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
