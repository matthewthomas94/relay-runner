import Foundation

/// RR-627: what the Digests tab asks of the daemon (RR-625) and of the
/// source extractor (RR-626). Tests replace it.
struct DigestsService {
    var list: () async throws -> [DigestCard]
    var get: (String) async throws -> DigestCard
    var create: (DigestCreateRequest) async throws -> DigestCard
    var delete: (String) async throws -> Void
    var retry: (String) async throws -> DigestCard
    var extractLink: (URL) async throws -> DigestSource
    var extractText: (String) async throws -> DigestSource
    var extractFile: (URL) async throws -> DigestSource
    /// RR-628: the daemon's answer to a chat question about one digest or the library.
    var chat: (DigestChatScope, [NoteChatMessage]) async throws -> String = { _, _ in
        throw OrchestratorClientError.invalidRequest
    }

    static let live = DigestsService(
        list: { try await OrchestratorClient.fetchDigests().digests },
        get: { try await OrchestratorClient.fetchDigest($0) },
        create: { try await OrchestratorClient.createDigest($0) },
        delete: { try await OrchestratorClient.deleteDigest($0) },
        retry: { try await OrchestratorClient.retryDigest($0) },
        extractLink: { try await DigestSourceExtractor.extract(link: $0) },
        extractText: { try await DigestSourceExtractor.extract(pastedText: $0) },
        extractFile: { try await DigestSourceExtractor.extract(file: $0) },
        chat: { scope, messages in
            let digest: String?
            switch scope {
            case .digestLibrary: digest = nil
            case .digest(let id): digest = id
            }
            return try await OrchestratorClient.chatAboutDigests(digest: digest, messages: messages).reply
        }
    )
}

/// The three ways into a new digest.
enum DigestComposerMode: String, CaseIterable, Identifiable {
    case link
    case text
    case file

    var id: String { rawValue }

    var title: String {
        switch self {
        case .link: return "Link"
        case .text: return "Text"
        case .file: return "File"
        }
    }
}

/// The New digest composer: a source, what was read from it, and the
/// request in flight.
struct DigestComposerState: Equatable {
    var mode: DigestComposerMode = .link
    var link = ""
    var text = ""
    var fileURL: URL?
    /// What the extractor found, for the source as it is now.
    var extracted: DigestSource?
    var isExtracting = false
    var isCreating = false
    var errorMessage: String?

    var isBusy: Bool { isExtracting || isCreating }

    /// The link as typed, with `https://` added when it has no scheme.
    var linkURL: URL? {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate),
              url.scheme == "https" || url.scheme == "http",
              let host = url.host(), host.contains(".") else { return nil }
        return url
    }

    var canExtract: Bool {
        guard !isBusy else { return false }
        switch mode {
        case .link: return linkURL != nil
        case .text: return text.contains { $0.isLetter || $0.isNumber }
        case .file: return fileURL != nil
        }
    }

    var canCreate: Bool { extracted != nil && !isBusy }

    /// The create request for what was read.
    var createRequest: DigestCreateRequest? {
        guard let extracted else { return nil }
        let source: DigestCreateRequest.Source
        switch mode {
        case .link:
            guard let url = linkURL else { return nil }
            source = .link(url)
        case .text:
            source = .text
        case .file:
            guard let fileURL else { return nil }
            source = .file(name: fileURL.lastPathComponent)
        }
        return DigestCreateRequest(title: extracted.title, source: source, text: extracted.text)
    }

    /// "12,400 characters", and whether it was cut.
    var extractedLengthLabel: String? {
        guard let extracted else { return nil }
        let count = extracted.characterCount.formatted(.number)
        return extracted.wasCut
            ? "\(count) characters, cut from a longer source"
            : "\(count) characters"
    }
}

@Observable
final class DigestsViewModel {
    /// How often the list refreshes while a digest is being made, and otherwise.
    static let busyRefreshInterval: Duration = .seconds(2)
    static let idleRefreshInterval: Duration = .seconds(10)

    private(set) var items: [DigestCard] = []
    /// False until the first fetch finishes, so the tab shows a skeleton
    /// rather than an empty library while it loads.
    private(set) var loaded = false
    private(set) var loadErrorMessage: String?
    var query = ""
    private(set) var selectedID: String?
    /// The open digest with its script and timings.
    private(set) var detail: DigestCard?
    private(set) var detailLoading = false
    private(set) var detailErrorMessage: String?
    private(set) var actionInFlight = false
    /// Non-nil while the New digest composer is open.
    var composer: DigestComposerState?
    let player: DigestPlayer
    /// RR-628: one chat per digest and one for the library, for the life of the app.
    @ObservationIgnored let chat: DigestChatModel

    @ObservationIgnored private let service: DigestsService
    @ObservationIgnored private var initialLoad: Task<Void, Never>?

    init(service: DigestsService = .live, player: DigestPlayer = DigestPlayer()) {
        self.service = service
        self.player = player
        self.chat = DigestChatModel(answer: service.chat)
    }

    var visibleItems: [DigestCard] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.summary.localizedCaseInsensitiveContains(query)
                || $0.sourceLabel.localizedCaseInsensitiveContains(query)
        }
    }

    var hasRunningJobs: Bool { items.contains { $0.status.isInProgress } }

    var refreshInterval: Duration {
        hasRunningJobs ? Self.busyRefreshInterval : Self.idleRefreshInterval
    }

    // MARK: List

    @MainActor
    func refresh() async {
        do {
            let digests = try await service.list()
            items = digests
            loadErrorMessage = nil
            loaded = true
            await refreshOpenDigest(from: digests)
        } catch {
            loadErrorMessage = "Couldn't load digests. Check that Relay Runner is running."
            loaded = true
        }
    }

    /// Follows the open digest's job, and loads its script and audio once
    /// it is ready.
    @MainActor
    private func refreshOpenDigest(from digests: [DigestCard]) async {
        guard let selectedID else { return }
        guard let card = digests.first(where: { $0.id == selectedID }) else {
            // Deleted elsewhere.
            close()
            return
        }
        guard let detail, detail.status != card.status || detail.progress != card.progress
            || detail.title != card.title || detail.summary != card.summary else { return }
        await loadDetail(selectedID)
    }

    /// RR-629: the session wheel can open before the tab ever has, so it
    /// fetches the library once to find a digest to play.
    @MainActor
    func loadIfNeeded() {
        guard !loaded, initialLoad == nil else { return }
        initialLoad = Task { @MainActor [weak self] in
            await self?.refresh()
            self?.initialLoad = nil
        }
    }

    // MARK: Wheel playback

    /// RR-629: the newest digest with audio, which the wheel's Play starts
    /// when the player holds none.
    var latestPlayableDigest: DigestCard? {
        items.filter { $0.audioURL != nil }.max { $0.createdAt < $1.createdAt }
    }

    /// What the wheel's Play / Pause controls: the digest in the player, or
    /// else the newest one that can play.
    var wheelPlayback: SessionWheelDigestPlayback {
        if let id = player.digestID, player.isLoaded(id) { return player.isPlaying ? .playing : .paused }
        return latestPlayableDigest == nil ? .none : .ready
    }

    /// The wheel's Stop: ends playback and empties the player, so Play
    /// starts over rather than resuming.
    @MainActor
    func stopWheelPlayback() {
        player.unload()
    }

    /// Pauses or resumes the player's digest, or loads and plays the newest
    /// one. False when there is nothing to play.
    @MainActor
    @discardableResult
    func toggleWheelPlayback() -> Bool {
        if let id = player.digestID, player.isLoaded(id) {
            player.togglePlayback()
            return true
        }
        guard let latest = latestPlayableDigest, let audioURL = latest.audioURL else { return false }
        player.load(digestID: latest.id, audioURL: audioURL, timings: latest.timings)
        player.play()
        return player.isPlaying
    }

    // MARK: Detail

    @MainActor
    func open(_ id: String) {
        composer = nil
        guard selectedID != id || detail == nil else { return }
        selectedID = id
        detail = items.first { $0.id == id }
        detailErrorMessage = nil
        detailLoading = true
        Task { @MainActor in await loadDetail(id) }
    }

    @MainActor
    func close() {
        selectedID = nil
        detail = nil
        detailLoading = false
        detailErrorMessage = nil
    }

    @MainActor
    func loadDetail(_ id: String) async {
        do {
            let card = try await service.get(id)
            guard selectedID == id else { return }
            detail = card
            detailLoading = false
            detailErrorMessage = nil
            replace(card)
            // Opening a digest never cuts off another one that is playing;
            // its Play this digest button takes over the player instead.
            if let audioURL = card.audioURL, !player.isPlaying || player.digestID == card.id {
                player.load(digestID: card.id, audioURL: audioURL, timings: card.timings)
            }
        } catch {
            guard selectedID == id else { return }
            detailLoading = false
            detailErrorMessage = "Couldn't open this digest. Please try again."
        }
    }

    /// Moves the player to the open digest and plays it.
    @MainActor
    func playOpenDigest() {
        guard let detail, let audioURL = detail.audioURL else { return }
        player.load(digestID: detail.id, audioURL: audioURL, timings: detail.timings)
        player.play()
    }

    @MainActor
    func delete(_ id: String) async {
        guard !actionInFlight else { return }
        actionInFlight = true
        defer { actionInFlight = false }
        do {
            try await service.delete(id)
            if player.digestID == id { player.unload() }
            items.removeAll { $0.id == id }
            if selectedID == id { close() }
        } catch {
            if selectedID == id {
                detailErrorMessage = Self.message(for: error, fallback: "Couldn't delete this digest. Please try again.")
            }
        }
    }

    @MainActor
    func retry(_ id: String) async {
        guard !actionInFlight else { return }
        actionInFlight = true
        defer { actionInFlight = false }
        do {
            let card = try await service.retry(id)
            replace(card)
            if selectedID == id {
                detail = card
                detailErrorMessage = nil
            }
        } catch {
            if selectedID == id {
                detailErrorMessage = Self.message(for: error, fallback: "Couldn't retry this digest. Please try again.")
            } else {
                loadErrorMessage = "Couldn't retry that digest. Please try again."
            }
        }
    }

    @MainActor
    private func replace(_ card: DigestCard) {
        if let index = items.firstIndex(where: { $0.id == card.id }) {
            items[index] = card
        } else {
            items.insert(card, at: 0)
        }
    }

    // MARK: Composer

    @MainActor
    func beginComposer() {
        composer = DigestComposerState()
    }

    @MainActor
    func cancelComposer() {
        composer = nil
    }

    @MainActor
    func setComposerMode(_ mode: DigestComposerMode) {
        guard composer?.mode != mode else { return }
        composer?.mode = mode
        composer?.extracted = nil
        composer?.errorMessage = nil
    }

    /// A field writing back the text it already has (as one does when it
    /// takes focus) changes nothing.
    @MainActor
    func setComposerLink(_ link: String) {
        guard composer != nil, composer?.link != link else { return }
        composer?.link = link
        composerSourceChanged()
    }

    @MainActor
    func setComposerText(_ text: String) {
        guard composer != nil, composer?.text != text else { return }
        composer?.text = text
        composerSourceChanged()
    }

    /// Typing changes the source, so what was read from it no longer applies.
    @MainActor
    func composerSourceChanged() {
        composer?.extracted = nil
        composer?.errorMessage = nil
    }

    /// A chosen or dropped file is read at once.
    @MainActor
    func chooseFile(_ url: URL) async {
        guard composer != nil else { return }
        composer?.mode = .file
        composer?.fileURL = url
        composer?.extracted = nil
        composer?.errorMessage = nil
        await extract()
    }

    @MainActor
    func extract() async {
        guard let state = composer, state.canExtract else { return }
        composer?.isExtracting = true
        composer?.errorMessage = nil
        do {
            let source: DigestSource
            switch state.mode {
            case .link:
                guard let url = state.linkURL else { return }
                source = try await service.extractLink(url)
            case .text:
                source = try await service.extractText(state.text)
            case .file:
                guard let url = state.fileURL else { return }
                source = try await service.extractFile(url)
            }
            // The source changed while it was being read.
            guard composer?.mode == state.mode, composer?.link == state.link,
                  composer?.text == state.text, composer?.fileURL == state.fileURL else {
                composer?.isExtracting = false
                return
            }
            composer?.extracted = source
            composer?.isExtracting = false
        } catch {
            composer?.isExtracting = false
            composer?.errorMessage = (error as? LocalizedError)?.errorDescription
                ?? "Couldn't read that source."
        }
    }

    /// Creates the digest and opens it; its job shows in the list.
    @MainActor
    func create() async {
        guard let state = composer, state.canCreate, let request = state.createRequest else { return }
        composer?.isCreating = true
        composer?.errorMessage = nil
        do {
            let card = try await service.create(request)
            composer = nil
            replace(card)
            selectedID = card.id
            detail = card
            detailErrorMessage = nil
            detailLoading = false
        } catch {
            composer?.isCreating = false
            composer?.errorMessage = Self.message(for: error, fallback: "Couldn't start this digest. Check that Relay Runner is running, then try again.")
        }
    }

    static func message(for error: Error, fallback: String) -> String {
        (error as? OrchestratorClientError)?.daemonErrorMessage ?? fallback
    }
}
