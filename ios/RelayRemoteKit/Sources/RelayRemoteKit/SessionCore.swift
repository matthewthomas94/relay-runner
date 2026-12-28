import Foundation
import RelayRemoteProtocol

/// A typed utterance waiting for the Mac's `accepted` receipt.
public struct PendingUtterance: Equatable, Sendable, Identifiable {
    public var id: String { utterance.clientId }
    public let utterance: Utterance
    /// Monotonic seconds when it was queued.
    public let queuedAt: Double
}

/// The phone side of the wire protocol (docs/specs/relay-remote.md, "Wire
/// protocol"), free of I/O and clocks so it can be tested directly.
///
/// - `hello` carries `resume_after_seq`, the highest Mac seq received.
/// - Every sequenced Mac frame is answered with `ack`, duplicates included, so
///   the Mac's replay buffer trims. Until speech exists (RR-429) acks say
///   `played: false`, which the coordinator records as receipt only.
/// - Utterances stay queued until `accepted` and are resent with their
///   original `client_id` after every `welcome`; the Mac de-duplicates them.
/// - With no session running, the helper joins the channel to Relay Runner's
///   session-control socket instead (RR-456): `session_state` arrives where
///   `welcome` would. Once that session is `ready` the channel is closed and
///   reopened so the helper attaches to the new voice bridge.
/// - RR-532: `workspace_state` and `settings_state` answer the phone's
///   `workspace_command` and `settings_command` on either kind of channel.
public struct SessionCore: Sendable {
    /// When to reopen a session-control channel whose session became ready.
    public enum Reattach: Equatable, Sendable {
        /// The phone watched it start on this channel: reconnect at once.
        case now
        /// It was already ready on arrival, so the helper raced the bridge;
        /// back off so a Mac that keeps answering this way is not hammered.
        case afterBackoff
    }

    public struct Reaction: Equatable, Sendable {
        /// Frames to send now, in order.
        public var send: [Frame] = []
        /// True when the frame is new and belongs in the frame record.
        public var isNew = false
        /// Utterances dropped because they outlived `outboxLifetime`.
        public var expired: [PendingUtterance] = []
        /// Close this channel and reconnect to attach to the session.
        public var reattach: Reattach?
    }

    public let deviceID: String
    public let deviceName: String
    public let appVersion: String
    /// Utterances older than this are not resent: a typed or spoken command
    /// should not run minutes after the user gave up on it.
    public let outboxLifetime: Double

    public private(set) var lastSeq: Int?
    public private(set) var pending: [PendingUtterance] = []
    public private(set) var welcome: Welcome?
    public private(set) var missedUpdates = false
    public private(set) var lastError: ErrorFrame?
    /// The Remote mode switch (RR-454), carried by every `hello`.
    public var remoteMode: Bool
    /// RR-673: when this phone started recording a note (Unix seconds); nil
    /// while it records none. Carried by every `hello`.
    public var recordingStartedAt: Int?
    /// The Mac's latest `session_state` (RR-456), across connections. A
    /// state without `projects` keeps the last list.
    public private(set) var macSession: SessionState?
    /// The Mac's reason for a refused or failed session command, kept until
    /// the next command or until the session changes on its own.
    public private(set) var sessionError: String?
    /// RR-532: the Mac's latest `workspace_state`, across connections.
    /// RR-585: an error after a good list keeps that list, marked `stale`.
    public private(set) var workspace: WorkspaceState?
    /// RR-669: the Mac's latest `notes_state`, kept as `workspace` is.
    public private(set) var notes: NotesState?
    /// RR-551: the Mac's `workspace_ticket` replies, keyed by `ticketKey`. A
    /// reply stays until `forgetTicket` so a ticket open on the phone keeps its
    /// text while a refresh is in flight.
    public private(set) var workspaceTickets: [String: WorkspaceTicketDetail] = [:]
    /// RR-551: the last `get` was refused as a frame this Mac does not know, so
    /// it predates ticket text. Cleared by the next `get` or any reply.
    public private(set) var ticketUnsupported = false
    private var awaitingTicket = false
    /// RR-532: the Mac's latest `settings_state`, across connections. After a
    /// refused `set` its values are the unchanged ones; a Mac that cannot serve
    /// settings sends only `error`.
    public private(set) var settings: SettingsState?
    /// RR-532: why the last settings command was refused, kept until the next one.
    public private(set) var settingsError: String?
    /// The helper last reported that Relay Runner is not running on the Mac.
    /// Cleared by the next channel that gets further, or by a transport failure.
    public private(set) var appUnavailable = false
    /// This channel reached Relay Runner's session-control socket: there is
    /// no voice bridge, but sessions can be listed, started and stopped.
    public private(set) var isControlLink = false
    /// The session phase last reported on this channel.
    private var channelPhase: SessionPhase?
    /// `welcome.server_seq` until the first `pong` after it. The Mac writes
    /// `welcome` and every replayed frame before it reads our next line, so
    /// that pong proves the replay is complete even when nothing was replayed.
    private var replayBarrier: Int?

    public init(deviceID: String, deviceName: String, appVersion: String, resumeAfterSeq: Int?,
                remoteMode: Bool = true, outboxLifetime: Double = ReplayBuffer.maxAge) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.lastSeq = resumeAfterSeq
        self.remoteMode = remoteMode
        self.outboxLifetime = outboxLifetime
    }

    public var isWelcomed: Bool { welcome != nil }
    /// RR-673: a note is being recorded here, or on the Mac as far as this
    /// channel has said.
    public var isTakingNotes: Bool { recordingStartedAt != nil || macSession?.recording == true }

    public func recordingSeconds(at wallClock: Int) -> Int? {
        recordingStartedAt.map { max(0, wallClock - $0) }
    }
    /// Welcomed by a voice bridge, or answered by the session-control socket.
    public var isEstablished: Bool { isWelcomed || isControlLink }

    /// The channel is open: the `hello` that must be the first frame.
    /// `resumeCeiling` lowers the resume point below a reply whose audio is
    /// still incomplete (RR-458), so the Mac replays that frame and its parts;
    /// the playback queue drops what it already has.
    public mutating func connectionOpened(resumeCeiling: Int? = nil, wallClock: Int = 0) -> Hello {
        welcome = nil
        replayBarrier = nil
        isControlLink = false
        channelPhase = nil
        if let ceiling = resumeCeiling, let last = lastSeq, ceiling < last {
            lastSeq = max(0, ceiling)
        }
        return Hello(deviceId: deviceID, deviceName: deviceName, appVersion: appVersion, resumeAfterSeq: lastSeq,
                     remoteMode: remoteMode, recordingSeconds: recordingSeconds(at: wallClock))
    }

    public mutating func connectionClosed() {
        welcome = nil
        macSession?.recording = nil
        replayBarrier = nil
        isControlLink = false
        channelPhase = nil
    }

    /// No channel opened, or it failed: the Mac itself was not reached.
    public mutating func connectionFailed() {
        appUnavailable = false
    }

    /// A session command is about to go out; its answer replaces the old reason.
    public mutating func sessionCommandSent() {
        sessionError = nil
    }

    /// RR-532: a settings command is about to go out; its answer replaces the old reason.
    public mutating func settingsCommandSent() {
        settingsError = nil
    }

    /// RR-551: a `get` is about to go out. A reply, or a refusal from an older
    /// Mac, answers it.
    public mutating func ticketRequested() {
        awaitingTicket = true
        ticketUnsupported = false
    }

    public mutating func forgetTicket(projectID: String, ticketID: String) {
        workspaceTickets[Self.ticketKey(projectID: projectID, ticketID: ticketID)] = nil
    }

    public static func ticketKey(projectID: String, ticketID: String) -> String { projectID + "\u{1F}" + ticketID }

    /// RR-585: the list to show for a new `workspace_state`. A Mac that could
    /// not read its board after a good read sends that list marked `stale`; a
    /// Mac from before RR-585 sends an empty list with an `error` instead, and
    /// the last good list is kept in its place, marked `stale`. Only a phone
    /// that has never had a list shows the error.
    public static func workspace(_ state: WorkspaceState, keeping previous: WorkspaceState?) -> WorkspaceState {
        guard state.error != nil, var last = previous, last.error == nil else { return state }
        last.stale = true
        return last
    }

    /// RR-669: the same for the notes library.
    public static func notes(_ state: NotesState, keeping previous: NotesState?) -> NotesState {
        guard state.error != nil, var last = previous, last.error == nil else { return state }
        last.stale = true
        return last
    }

    /// RR-669: the Mac could not be asked for its notes.
    public mutating func notesFailed(_ reason: String) {
        notes = Self.notes(NotesState(notes: [], error: reason), keeping: notes)
    }

    /// Queues an utterance; returns it when it can be sent right away.
    public mutating func enqueue(_ utterance: Utterance, now: Double) -> Utterance? {
        pending.append(PendingUtterance(utterance: utterance, queuedAt: now))
        return isWelcomed ? utterance : nil
    }

    public mutating func clearMissedUpdates() {
        missedUpdates = false
    }

    public mutating func receive(_ frame: Frame, now: Double) -> Reaction {
        var reaction = Reaction()
        switch frame {
        case .welcome(let welcome):
            let requested = lastSeq
            if requested == nil || requested! > welcome.serverSeq {
                // A fresh device, or the bridge restarted and its seq began
                // again: adopt the Mac's position or every new frame would
                // look like a duplicate.
                lastSeq = welcome.serverSeq
            } else {
                replayBarrier = welcome.serverSeq
            }
            if welcome.dropped { missedUpdates = true }
            self.welcome = welcome
            appUnavailable = false
            reaction.expired = pending.filter { now - $0.queuedAt > outboxLifetime }
            pending.removeAll { now - $0.queuedAt > outboxLifetime }
            reaction.send = pending.map { .utterance($0.utterance) }
            reaction.isNew = true
        case .accepted(let accepted):
            let before = pending.count
            pending.removeAll { $0.utterance.clientId.caseInsensitiveCompare(accepted.clientId) == .orderedSame }
            reaction.isNew = pending.count < before
        case .speech, .speechControl, .status:
            // Acknowledged by the app once the frame has played or been
            // skipped (SpeechPlaybackQueue), never here: the Mac honours only
            // the first ack per seq, so an early `played: false` would hide
            // the real outcome.
            let seq = frame.seq!
            if seq > (lastSeq ?? 0) {
                lastSeq = seq
                reaction.isNew = true
            }
        case .pong:
            if let barrier = replayBarrier {
                lastSeq = max(lastSeq ?? 0, barrier)
                replayBarrier = nil
            }
        case .error(let error):
            // Not fatal: the Mac closes the channel itself when it gives up.
            // RR-551: a Mac that predates `get` rejects the action as an invalid field.
            if awaitingTicket, error.code == "invalid_field" {
                awaitingTicket = false
                ticketUnsupported = true
            }
            lastError = error
            reaction.isNew = true
        case .sessionState(var state):
            let previous = macSession
            if state.projects == nil { state.projects = previous?.projects }
            if let error = state.error {
                sessionError = error
            } else if previous?.session != state.session || previous?.appRunning != state.appRunning {
                sessionError = nil
            }
            macSession = state
            appUnavailable = !state.appRunning
            if !isWelcomed, state.appRunning { isControlLink = true }
            if isControlLink, state.session == .ready {
                let watchedItStart = channelPhase != nil && channelPhase != .ready
                reaction.reattach = watchedItStart ? .now : .afterBackoff
            }
            channelPhase = state.session
            reaction.isNew = true
        case .workspaceState(let state):
            workspace = Self.workspace(state, keeping: workspace)
            reaction.isNew = true
        case .notesState(let state):
            notes = Self.notes(state, keeping: notes)
        case .workspaceTicket(let ticket):
            workspaceTickets[Self.ticketKey(projectID: ticket.projectId, ticketID: ticket.ticketId)] = ticket
            awaitingTicket = false
            ticketUnsupported = false
            reaction.isNew = true
        case .settingsState(let state):
            settings = state
            settingsError = state.error
            reaction.isNew = true
        case .speechAudio:
            // The Mac's voice for an earlier `speech` frame (RR-457). It takes no
            // seq of its own, so it never moves the resume point.
            break
        case .hello, .utterance, .control, .remoteMode, .recordingState, .sessionCommand, .ack, .ping, .workspaceCommand,
             .settingsCommand, .fileUpload:
            break
        case .uploadResult, .media, .mediaChunk, .mediaAck, .linkPreviewRequest, .linkPreview,
             .commandListRequest, .commandList, .remoteModeRequest, .promptCard, .promptCardClear, .promptAnswer,
             .promptAnswerResult, .agentWork, .chatRow, .notesCommand, .noteDetail, .noteText, .noteDeleted,
             .noteAnswer, .recordingOffer, .recordingChunk, .recordingStatus:
            // `RemoteSession` answers its uploads and the Mac's media (RR-588)
            // and keeps the link previews (RR-617) and command lists itself, and
            // answers the Mac's Remote mode requests (RR-645) and keeps the
            // chat's prompt cards (RR-644) and the requests about single notes
            // (RR-669) and the recordings it sends (RR-672); the core keeps no
            // state for them.
            break
        }
        return reaction
    }
}
