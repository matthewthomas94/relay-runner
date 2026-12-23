import Foundation
import Observation

/// RR-565: one setup readiness model. Onboarding, Start Session, the menu bar
/// and the notch all read it, so none of them keeps its own idea of whether
/// Relay is set up.
///
/// Each required item registers itself (`SetupReadinessModel.register`) with
/// an off-main-thread probe and the onboarding step that fixes it; nothing
/// switches over the item list, so a new item needs no edit here. An item
/// registered with `isRequired` false is only listed (RR-661): it never holds
/// up onboarding, Start Session or the Finish setup label.
enum SetupItemState: Equatable {
    /// Not probed yet.
    case unknown
    /// Not on this Mac. The detail, when there is one, says what is needed.
    case missing(String?)
    case installing(String?)
    case ready
    case failed(String)

    var isReady: Bool { self == .ready }

    var isUnknown: Bool { self == .unknown }

    /// The reason to show when the item holds setup up.
    var detail: String? {
        switch self {
        case .missing(let detail), .installing(let detail): return detail
        case .failed(let message): return message
        case .unknown, .ready: return nil
        }
    }
}

struct SetupItemID: RawRepresentable, Hashable {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }

    static let git = SetupItemID(rawValue: "git")
    static let voiceModel = SetupItemID(rawValue: "voice-model")
    static let speechModel = SetupItemID(rawValue: "speech-model")
    static let providerCLI = SetupItemID(rawValue: "provider-cli")
    static let providerSignIn = SetupItemID(rawValue: "provider-sign-in")
    static let orchestrator = SetupItemID(rawValue: "orchestrator")
    static let trueWhisperModel = SetupItemID(rawValue: "true-whisper-model")
    /// RR-571: Relay's skills and MCP registrations, which a setup failure
    /// can name; not a readiness item of its own.
    static let relayTools = SetupItemID(rawValue: "relay-tools")
    /// RR-571: a setup failure that names no single item.
    static let setup = SetupItemID(rawValue: "setup")
}

/// RR-570: what an item fetches during setup: its real size and the bytes
/// on disk so far.
struct SetupItemDownload: Equatable {
    let receivedBytes: Int64
    let totalBytes: Int64

    var fraction: Double {
        totalBytes > 0 ? min(1, max(0, Double(receivedBytes) / Double(totalBytes))) : 0
    }
}

/// One item, required unless it says otherwise.
struct SetupItem {
    let id: SetupItemID
    let title: String
    var isRequired = true
    /// Items are listed, and setup resumes, in ascending order.
    let order: Int
    /// The onboarding step that installs or fixes the item.
    let resumeStep: OnboardingStepID
    /// Main thread: captures what the check needs and returns the check,
    /// which always runs off the main thread.
    let makeProbe: () -> @Sendable () -> SetupItemState
    /// Main thread: refines the last probe result with cheap live state, such
    /// as a download in progress or a load that failed.
    var current: (_ probed: SetupItemState) -> SetupItemState = { $0 }
    /// Main thread, cheap: the item's download, when it fetches one.
    var download: () -> SetupItemDownload? = { nil }
}

struct SetupReadinessSnapshot: Equatable {
    struct Entry: Equatable {
        let id: SetupItemID
        let title: String
        let resumeStep: OnboardingStepID
        let state: SetupItemState
        var download: SetupItemDownload? = nil
        var isRequired = true
    }

    /// In setup order, with the items that are only listed.
    let entries: [Entry]

    /// The items setup waits for.
    var required: [Entry] { entries.filter(\.isRequired) }

    var isReady: Bool { required.allSatisfy(\.state.isReady) }

    var hasUnknown: Bool { required.contains { $0.state.isUnknown } }

    /// The first required item that is not ready, in setup order.
    var firstUnfinished: Entry? { required.first { !$0.state.isReady } }

    func unfinished(at step: OnboardingStepID) -> [Entry] {
        required.filter { $0.resumeStep == step && !$0.state.isReady }
    }

    func state(of id: SetupItemID) -> SetupItemState? {
        entries.first { $0.id == id }?.state
    }

    static let ready = SetupReadinessSnapshot(entries: [])
}

/// The gate's decisions, kept pure so they can be tested on their own.
enum SetupGate {
    enum SessionStart: Equatable {
        case start
        /// Probe again before deciding: an item has not been checked yet, or
        /// the last check found it unready and it may have been fixed since.
        case recheck
        /// Open setup at this item instead of starting the bridge.
        case openSetup(SetupItemID, OnboardingStepID)
    }

    /// `rechecked` is true for a snapshot probed for this Start Session.
    static func sessionStart(_ snapshot: SetupReadinessSnapshot, rechecked: Bool) -> SessionStart {
        if snapshot.isReady { return .start }
        guard rechecked else { return .recheck }
        guard let item = snapshot.firstUnfinished else { return .start }
        return .openSetup(item.id, item.resumeStep)
    }

    enum Finish: Equatable {
        case finish
        /// Onboarding stays open at the step for the first unfinished item.
        case resume(SetupItemID, OnboardingStepID)
    }

    /// Onboarding finishes only when every required item is ready.
    static func onboardingFinish(_ snapshot: SetupReadinessSnapshot) -> Finish {
        guard let item = snapshot.firstUnfinished else { return .finish }
        return .resume(item.id, item.resumeStep)
    }

    /// The runtime step moves on to sign-in once its own items are ready. An
    /// item still installing keeps the step waiting with its progress; one
    /// that is missing or failed after the installer finished is a failure the
    /// person can retry.
    enum RuntimeStep: Equatable {
        case advance
        case waiting(String)
        case failed(String)
    }

    static func runtimeStep(_ snapshot: SetupReadinessSnapshot) -> RuntimeStep {
        let blocking = snapshot.unfinished(at: .voiceSetup)
        guard let first = blocking.first else { return .advance }
        if let stuck = runtimeBlocker(snapshot) {
            return .failed(message(for: stuck))
        }
        return .waiting(message(for: first))
    }

    /// RR-571: the item that fails the runtime step, when one does.
    static func runtimeBlocker(_ snapshot: SetupReadinessSnapshot) -> SetupReadinessSnapshot.Entry? {
        snapshot.unfinished(at: .voiceSetup).first(where: {
            if case .failed = $0.state { return true }
            if case .missing = $0.state { return true }
            return false
        })
    }

    static func message(for entry: SetupReadinessSnapshot.Entry) -> String {
        switch entry.state {
        case .installing(let detail):
            return detail.map { "\(entry.title): \($0)" } ?? "Setting up \(entry.title)\u{2026}"
        case .failed(let message):
            return "\(entry.title) couldn't be set up. \(message)"
        case .missing(let detail):
            return ["\(entry.title) is still missing.", detail].compactMap { $0 }.joined(separator: " ")
        case .unknown:
            return "Checking \(entry.title)\u{2026}"
        case .ready:
            return entry.title
        }
    }

    /// The label the menu bar and notch show until setup is finished.
    static let finishSetupLabel = "Finish setup"

    /// Nil once everything is ready, and while nothing has been checked yet.
    static func finishSetupLabel(for snapshot: SetupReadinessSnapshot) -> String? {
        guard let item = snapshot.firstUnfinished, !item.state.isUnknown else { return nil }
        return finishSetupLabel
    }
}

/// RR-570: the "Getting ready" list. Every item that fetches something gets
/// a row with its bar.
struct SetupDownloadOverview: Equatable {
    struct Row: Equatable {
        let id: SetupItemID
        let title: String
        let receivedBytes: Int64
        let totalBytes: Int64
        let done: Bool
        /// Only an item setup doesn't wait for stays listed after a failure.
        var failed = false

        var fraction: Double {
            done ? 1 : SetupItemDownload(receivedBytes: receivedBytes, totalBytes: totalBytes).fraction
        }
    }

    let rows: [Row]

    var isEmpty: Bool { rows.isEmpty }

    /// Items that still need their download, plus those in `shown` (listed
    /// earlier in the same step), so a finished item keeps its full bar.
    /// Items not checked yet are left out until their probe answers.
    static func make(_ snapshot: SetupReadinessSnapshot, shown: Set<SetupItemID> = []) -> SetupDownloadOverview {
        SetupDownloadOverview(rows: snapshot.entries.compactMap { entry in
            guard let download = entry.download, !entry.state.isUnknown,
                  !entry.state.isReady || shown.contains(entry.id) else { return nil }
            let done = entry.state.isReady
            var failed = false
            if !entry.isRequired, case .failed = entry.state { failed = true }
            return Row(
                id: entry.id,
                title: entry.title,
                receivedBytes: done ? download.totalBytes : download.receivedBytes,
                totalBytes: download.totalBytes,
                done: done,
                failed: failed
            )
        })
    }
}

/// Holds the registered items and their last probe results. Use from the
/// main thread; probes run on `runProbes`, off it.
@Observable
final class SetupReadinessModel {
    @ObservationIgnored private var items: [SetupItem] = []
    private var probed: [SetupItemID: SetupItemState] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var waiting: [(SetupReadinessSnapshot) -> Void] = []
    @ObservationIgnored private let runProbes: (@escaping () -> Void) -> Void
    @ObservationIgnored private let deliver: (@escaping () -> Void) -> Void

    init(
        runProbes: @escaping (@escaping () -> Void) -> Void = {
            DispatchQueue.global(qos: .userInitiated).async(execute: $0)
        },
        deliver: @escaping (@escaping () -> Void) -> Void = {
            DispatchQueue.main.async(execute: $0)
        }
    ) {
        self.runProbes = runProbes
        self.deliver = deliver
    }

    /// Adds an item, or replaces the one with the same id.
    func register(_ item: SetupItem) {
        items.removeAll { $0.id == item.id }
        items.append(item)
        items.sort { $0.order < $1.order }
        probed[item.id] = nil
    }

    var snapshot: SetupReadinessSnapshot {
        SetupReadinessSnapshot(entries: items.map { item in
            SetupReadinessSnapshot.Entry(
                id: item.id,
                title: item.title,
                resumeStep: item.resumeStep,
                state: item.current(probed[item.id] ?? .unknown),
                download: item.download(),
                isRequired: item.isRequired
            )
        })
    }

    /// Probes every item off the main thread, then answers on the main
    /// thread with the new snapshot. A refresh requested while one runs
    /// supersedes it; every caller is answered with the newest result.
    func refresh(completion: ((SetupReadinessSnapshot) -> Void)? = nil) {
        if let completion { waiting.append(completion) }
        generation += 1
        let current = generation
        let probes = items.map { ($0.id, $0.makeProbe()) }
        runProbes { [weak self] in
            var results: [SetupItemID: SetupItemState] = [:]
            for (id, probe) in probes { results[id] = probe() }
            self?.deliver { [weak self] in
                guard let self, self.generation == current else { return }
                self.probed.merge(results) { _, new in new }
                let snapshot = self.snapshot
                let callers = self.waiting
                self.waiting = []
                callers.forEach { $0(snapshot) }
            }
        }
    }
}
