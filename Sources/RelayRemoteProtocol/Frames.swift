import Foundation

/// Relay Remote wire protocol (docs/specs/relay-remote.md, "Wire protocol").
/// The Rust twin lives in rust/relay-rs/src/remote/protocol.rs; both must
/// agree byte for byte on tests/RelayRemoteProtocolTests/Vectors.
public enum RelayRemoteProtocol {
    public static let version = 1
    /// Maximum bytes of one JSON line, excluding the trailing newline.
    public static let maxLineBytes = 64 * 1024
    /// Maximum base64 bytes of Mac-voiced audio in one `speech_audio` frame (RR-457).
    public static let maxAudioDataBytes = 32 * 1024
    /// The largest file the phone sends the agent (user, 2026-11-28).
    public static let maxUploadBytes = 50 * 1024 * 1024
    /// Raw bytes in one `file_upload` piece; base64 makes it 32 KiB on the wire.
    public static let uploadChunkBytes = 24 * 1024
    /// The Mac reports progress after this many pieces.
    public static let uploadAckPieces = 16
    /// RR-588: the largest image or GIF an agent sends the phone.
    public static let maxMediaImageBytes = 20 * 1024 * 1024
    /// RR-588: the largest video an agent sends the phone, and the largest
    /// `byte_size` a `media` frame can name.
    public static let maxMediaVideoBytes = 100 * 1024 * 1024
    /// RR-588: raw bytes in one `media_chunk`; base64 makes it 32 KiB on the wire.
    public static let mediaChunkBytes = 24 * 1024
    /// RR-588: chunks the Mac sends ahead of the phone's last `media_ack`, so a
    /// long transfer never queues more than this in front of the next `speech`.
    public static let mediaWindow = 4
    /// RR-617: the most UTF-8 bytes of text one snippet carries. A snippet
    /// travels as a `media` item of kind `snippet`, so it is chunked, queued
    /// and confirmed exactly as an image is.
    public static let maxSnippetBytes = 64 * 1024
    /// RR-617: the most bytes of the JPEG a `link_preview` carries inline,
    /// which keeps the frame well inside `maxLineBytes` once base64-encoded.
    public static let maxLinkPreviewImageBytes = 40 * 1024
    /// RR-532: the agent slugs an `agent` field names, in the Mac's table order.
    /// The codecs accept any string so a later agent does not break an older
    /// peer; the Mac refuses or ignores a slug it does not know.
    public static let agents = ["puck", "isabella", "george", "sky"]
    /// The work styles an agent can have (`ProjectWorkStyle` on the Mac). A
    /// string on the wire, like the agent slugs.
    public static let workStyles = ["auto", "direct", "orchestrated"]

    /// Lowercase hex of 32 bytes.
    static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// Same values as `SPEECH_KINDS` in services/speech_coordinator.py.
public enum SpeechKind: String, Codable, Sendable {
    case handoff, progress, clarification, `final`, fallback, control
}

/// Same values as `SPEECH_SOURCES` in services/speech_coordinator.py.
public enum SpeechSource: String, Codable, Sendable {
    case messenger, orchestrator, lifecycle, completion, fallback
}

public enum ControlAction: String, Codable, Sendable {
    case stop, interrupt, cancel, play, replay
}

public enum SpeechControlAction: String, Codable, Sendable {
    case stop, skip
}

/// Which device voices a `speech` frame (RR-454). `mac`: Kokoro speaks it and
/// the phone only shows the text. Absent means `phone`, as before RR-454.
public enum SpokenBy: String, Codable, Sendable {
    case mac, phone
}

/// Codec of a `speech_audio` stream (RR-457). `aac` is AAC-LC in ADTS framing.
public enum AudioFormat: String, Codable, Sendable {
    case aac, opus
}

public struct Hello: Codable, Equatable, Sendable {
    public var `protocol`: Int
    public var deviceId: String
    public var deviceName: String
    public var appVersion: String
    public var resumeAfterSeq: Int?
    /// The phone's Remote mode switch, restored on every reconnect (RR-454).
    /// Absent means on, matching phones built before the switch existed.
    public var remoteMode: Bool?
    /// RR-673: how long the note this phone is recording has run, pauses
    /// included. Absent means it records none.
    public var recordingSeconds: Int?

    public init(protocol: Int = RelayRemoteProtocol.version, deviceId: String, deviceName: String,
                appVersion: String, resumeAfterSeq: Int? = nil, remoteMode: Bool? = nil,
                recordingSeconds: Int? = nil) {
        self.protocol = `protocol`
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.resumeAfterSeq = resumeAfterSeq
        self.remoteMode = remoteMode
        self.recordingSeconds = recordingSeconds
    }
}

public struct Utterance: Codable, Equatable, Sendable {
    public var clientId: String
    public var text: String
    public var capturedAt: String
    /// RR-532: the agent the request is for, by slug. Absent: the agent
    /// focused on the Mac, as before.
    public var agent: String?

    public init(clientId: String, text: String, capturedAt: String, agent: String? = nil) {
        self.clientId = clientId
        self.text = text
        self.capturedAt = capturedAt
        self.agent = agent
    }
}

/// A piece of a file the phone sends the agent (user, 2026-11-28). The Mac's
/// `relay-remote-shell` saves the pieces in order and answers the last one,
/// or the first it cannot save, with `upload_result`; neither frame reaches
/// the voice bridge, so the Rust twin has no copy of them.
public struct FileUpload: Codable, Equatable, Sendable {
    /// A UUID naming the file; every piece carries it.
    public var uploadId: String
    public var name: String
    /// From 0 to `total - 1`, sent in order.
    public var index: Int
    public var total: Int
    /// Base64, at most `uploadChunkBytes` before encoding.
    public var data: String

    public init(uploadId: String, name: String, index: Int, total: Int, data: String) {
        self.uploadId = uploadId
        self.name = name
        self.index = index
        self.total = total
        self.data = data
    }
}

/// How far an upload has got: `received` pieces so far every
/// `uploadAckPieces`, which paces the phone and shows progress; then where
/// the Mac saved the file, or why it could not.
public struct UploadResult: Codable, Equatable, Sendable {
    public var uploadId: String
    public var received: Int?
    public var path: String?
    public var error: String?

    public init(uploadId: String, received: Int? = nil, path: String? = nil, error: String? = nil) {
        self.uploadId = uploadId
        self.received = received
        self.path = path
        self.error = error
    }
}

// MARK: - Media from the agent (RR-588)

/// What a `media` frame carries. RR-617: `snippet` is UTF-8 text the user
/// can copy (a command, code, a path), shown monospaced and never spoken; its
/// `caption` is the snippet's title and `language` names its syntax.
public enum MediaKind: String, Codable, Sendable {
    case image, gif, video, snippet
}

/// An image, GIF or video an agent sends the phone (RR-588). The app serves it
/// on the session-control channel; its bytes follow in `media_chunk` frames
/// once the phone asks for them with `media_ack`. `seq` is the Mac's own media
/// counter, in the order the agents sent them, not the voice bridge's seq.
public struct Media: Codable, Equatable, Sendable {
    public var seq: Int
    /// A UUID naming the item; every chunk and ack carries it.
    public var mediaId: String
    /// The agent whose conversation shows it, by slug. Absent: the focused agent.
    public var agent: String?
    public var kind: MediaKind
    public var mime: String
    public var filename: String
    public var byteSize: Int
    /// Lowercase hex SHA-256 of the whole file.
    public var sha256: String
    public var caption: String?
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?
    /// RR-617: a snippet's language, such as `bash`, for display only.
    public var language: String?
    /// RR-642: a snippet of what a command printed, as the parts the chat
    /// draws; an older phone shows the snippet's text.
    public var report: CommandReport?

    public init(seq: Int, mediaId: String, agent: String? = nil, kind: MediaKind, mime: String, filename: String,
                byteSize: Int, sha256: String, caption: String? = nil, width: Int? = nil, height: Int? = nil,
                durationMs: Int? = nil, language: String? = nil, report: CommandReport? = nil) {
        self.seq = seq
        self.mediaId = mediaId
        self.agent = agent
        self.kind = kind
        self.mime = mime
        self.filename = filename
        self.byteSize = byteSize
        self.sha256 = sha256
        self.caption = caption
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.language = language
        self.report = report
    }

    /// How many `media_chunk` frames carry `byteSize` bytes.
    public var parts: Int { max(1, (byteSize + RelayRemoteProtocol.mediaChunkBytes - 1) / RelayRemoteProtocol.mediaChunkBytes) }
}

/// One slice of a `media` item's bytes, `part` from 0 to `parts - 1`. `data`
/// is base64 of at most `mediaChunkBytes`; the final part carries `last: true`.
public struct MediaChunk: Codable, Equatable, Sendable {
    public var mediaId: String
    public var part: Int
    public var parts: Int
    public var data: String
    public var last: Bool?

    public init(mediaId: String, part: Int, parts: Int, data: String, last: Bool? = nil) {
        self.mediaId = mediaId
        self.part = part
        self.parts = parts
        self.data = data
        self.last = last
    }
}

/// The phone's answer about a `media` item. `received: true`: the whole file
/// arrived and its SHA-256 matches. `received: false` with `next_part`: the
/// phone holds every part before it and asks for the rest (a pull, a resume
/// after a reconnect, or a retry from 0). `received: false` with `reason` and
/// no `next_part`: the phone gave up on it, for example on a checksum mismatch.
public struct MediaAck: Codable, Equatable, Sendable {
    public var mediaId: String
    public var received: Bool
    public var reason: String?
    public var nextPart: Int?

    public init(mediaId: String, received: Bool, reason: String? = nil, nextPart: Int? = nil) {
        self.mediaId = mediaId
        self.received = received
        self.reason = reason
        self.nextPart = nextPart
    }
}

// MARK: - Link previews (RR-617)

/// The phone asks the Mac for the preview of a web link in an agent's reply
/// or snippet. The Mac fetches the page itself, so the phone never contacts a
/// third-party site, and answers with `link_preview`. Like `file_upload`, it
/// never reaches the voice bridge, so the Rust twin has no copy of it.
public struct LinkPreviewRequest: Codable, Equatable, Sendable {
    /// An `http` or `https` URL, at most `maxURLBytes` of UTF-8.
    public var url: String

    public static let maxURLBytes = 2048

    public init(url: String) {
        self.url = url
    }
}

/// The Mac's answer to `link_preview_request`: the page's title, its site's
/// name, and its preview image (`og:image` or `twitter:image`, else the
/// favicon) as base64 JPEG at most 600 px wide and `maxLinkPreviewImageBytes`.
/// A link the Mac would not or could not fetch (a private address, a timeout,
/// a page without a title) comes back with `url` alone, which the phone shows
/// as a plain link row.
public struct LinkPreview: Codable, Equatable, Sendable {
    public var url: String
    public var title: String?
    public var siteName: String?
    /// Base64 JPEG.
    public var image: String?
    public var imageWidth: Int?
    public var imageHeight: Int?

    public init(url: String, title: String? = nil, siteName: String? = nil, image: String? = nil,
                imageWidth: Int? = nil, imageHeight: Int? = nil) {
        self.url = url
        self.title = title
        self.siteName = siteName
        self.image = image
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    /// Nothing to show beyond the link itself.
    public var isPlain: Bool { title == nil && image == nil }
}

// MARK: - Command menu (user, 2026-12-16)

/// The phone asks for the commands and skills an agent's CLI takes, to list
/// them as the user types `/` or `$`, as the Mac's chat does. The Mac answers
/// with `command_list`. Like `link_preview_request`, it never reaches the
/// voice bridge, so the Rust twin has no copy of it.
public struct CommandListRequest: Codable, Equatable, Sendable {
    /// The agent's slug.
    public var agent: String

    public init(agent: String) {
        self.agent = agent
    }
}

/// One command or skill inside `command_list` (not a frame).
public struct CommandEntry: Codable, Equatable, Sendable {
    /// `/` or `$`.
    public var trigger: String
    /// The name after the trigger, such as `compact` or `figma:figma-use`.
    public var name: String
    /// One line on what it does; may be empty.
    public var detail: String

    /// The most characters of `detail` the Mac sends.
    public static let maxDetail = 120

    public init(trigger: String, name: String, detail: String) {
        self.trigger = trigger
        self.name = name
        self.detail = detail
    }

    public var invocation: String { trigger + name }
}

/// The Mac's answer to `command_list_request`: the agent's commands and
/// skills, built-ins first, as many as fit one line.
public struct CommandList: Codable, Equatable, Sendable {
    public var agent: String
    public var commands: [CommandEntry]

    public init(agent: String, commands: [CommandEntry]) {
        self.agent = agent
        self.commands = commands
    }

    /// `commands` with each detail cut to `CommandEntry.maxDetail` and the
    /// list cut from the end until its frame fits `maxLineBytes`.
    public static func fitting(agent: String, _ commands: [CommandEntry]) -> CommandList {
        var list = CommandList(agent: agent, commands: commands.map {
            CommandEntry(trigger: $0.trigger, name: $0.name, detail: String($0.detail.prefix(CommandEntry.maxDetail)))
        })
        while !list.commands.isEmpty, (try? FrameCodec.encode(.commandList(list))) == nil {
            list.commands.removeLast(max(1, list.commands.count / 10))
        }
        return list
    }
}

// MARK: - Prompt cards (RR-644)

/// What a `prompt_card` asks: an approval, an AskUserQuestion question, a
/// list to pick from (`/model` before RR-641, a folder check, a Codex picker)
/// or a live panel (`/mcp`, `/permissions`, `/status`…).
public enum PromptCardKind: String, Codable, Sendable {
    case permission, question, picker, panel
}

/// One row of a card's list (not a frame): an option, a picker row or a
/// panel row. An answer names it by its index in `rows`.
public struct PromptCardRow: Codable, Equatable, Sendable {
    public var label: String
    /// What the row says beside its label, such as a value or a count.
    public var detail: String?
    /// A muted line under it, such as an option's description.
    public var note: String?
    /// A status mark in front of the label (✔, ⚠…), or an option's number.
    public var mark: String?
    /// A checkbox's state, for a row that has one.
    public var checked: Bool?
    /// The provider marks it as the current choice.
    public var current: Bool?
    /// Shown, but not something to pick.
    public var disabled: Bool?

    public init(label: String, detail: String? = nil, note: String? = nil, mark: String? = nil,
                checked: Bool? = nil, current: Bool? = nil, disabled: Bool? = nil) {
        self.label = label
        self.detail = detail
        self.note = note
        self.mark = mark
        self.checked = checked
        self.current = current
        self.disabled = disabled
    }
}

/// A card's tab (not a frame): a question of several, or a panel's tab.
public struct PromptCardTab: Codable, Equatable, Sendable {
    public var title: String
    /// The question was answered.
    public var done: Bool?

    public init(title: String, done: Bool? = nil) {
        self.title = title
        self.done = done
    }
}

/// A button on a card (not a frame). Its `id` is what `prompt_answer`'s
/// `action` names: `allow`, `allow_session`, `deny`, `chat`, `next`, `back`,
/// `cancel`, or a panel key such as `key.0` or `control.1.0`.
public struct PromptCardAction: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// Drawn as the card's main button.
    public var primary: Bool?
    /// `dismiss` for the key that closes a menu or steps back out of it
    /// (Escape, a picker's Close), so a phone can put it on its own close and
    /// back controls; absent for the rest. An older phone ignores it.
    public var role: String?

    public init(id: String, title: String, primary: Bool? = nil, role: String? = nil) {
        self.id = id
        self.title = title
        self.primary = primary
        self.role = role
    }
}

/// A card's text field (not a frame). The phone sends what is typed as
/// `prompt_answer` `text` with `action` set to the field's `action`.
public struct PromptCardField: Codable, Equatable, Sendable {
    /// The line that names it, such as "Rule".
    public var label: String?
    /// What the Mac's field already holds.
    public var text: String?
    public var placeholder: String?
    /// `instead` (deny, then tell the agent what to do), `other` (the
    /// question's own answer), `search` (a picker's search) or `type` (a
    /// panel's field: typed, then Enter).
    public var action: String

    public init(label: String? = nil, text: String? = nil, placeholder: String? = nil, action: String) {
        self.label = label
        self.text = text
        self.placeholder = placeholder
        self.action = action
    }
}

/// A left/right choice drawn as a slider (not a frame), such as `/effort`.
/// An answer names an option by `option`.
public struct PromptCardChooser: Codable, Equatable, Sendable {
    public var options: [String]
    public var selected: Int
    /// The words at its ends, such as "Faster" and "Smarter".
    public var captions: [String]?

    public init(options: [String], selected: Int, captions: [String]? = nil) {
        self.options = options
        self.selected = selected
        self.captions = captions
    }
}

/// What a panel card draws, in screen order (not a frame). `type` is
/// `text`, `heading`, `row` (`index` into `rows`), `field`, `chooser`,
/// `control` (`text` and its `actions`), `more` or `rule`; a phone skips a
/// type it does not know.
public struct PromptCardBlock: Codable, Equatable, Sendable {
    public var type: String
    public var text: String?
    public var muted: Bool?
    public var index: Int?
    public var actions: [PromptCardAction]?

    public init(type: String, text: String? = nil, muted: Bool? = nil, index: Int? = nil,
                actions: [PromptCardAction]? = nil) {
        self.type = type
        self.text = text
        self.muted = muted
        self.index = index
        self.actions = actions
    }
}

/// RR-644: the card the Mac's Agents chat shows for an agent while its
/// provider waits on an answer. The Mac sends it whenever the card shows or
/// changes, and `prompt_card_clear` when the card goes, on the
/// session-control channel only; it carries no `seq` and is never replayed.
/// A phone keeps one card per agent and answers it with `prompt_answer`
/// naming `card_id`, which changes whenever what the card offers changes.
public struct PromptCard: Codable, Equatable, Sendable {
    /// The card layout this build reads. A Mac raises it only for a change an
    /// older phone would draw wrongly; a phone ignores a higher one.
    public static let currentVersion = 1

    public var agent: String
    public var cardId: String
    public var cardVersion: Int
    public var kind: PromptCardKind
    public var title: String
    /// A permission's detail, a question's header, a list's subtitle.
    public var subtitle: String?
    /// A permission's command, file, URL or tool, drawn monospaced.
    public var subject: String?
    /// A permission's kind: `command`, `edit`, `write`, `fetch` or `tool`.
    public var permission: String?
    /// The question itself.
    public var message: String?
    public var tabs: [PromptCardTab]?
    public var activeTab: Int?
    /// A tab can be tapped to show it (a panel's); a question's tabs cannot.
    public var tabsSelectable: Bool?
    public var rows: [PromptCardRow]
    /// The highlighted row's index in `rows`.
    public var highlighted: Int?
    /// Tapping a row ticks it rather than choosing it.
    public var multiSelect: Bool?
    public var field: PromptCardField?
    public var chooser: PromptCardChooser?
    /// A panel's body in screen order; absent for other kinds, whose rows
    /// are drawn in order under the message.
    public var blocks: [PromptCardBlock]?
    /// A question's submit step: one answer per line.
    public var summary: [String]?
    public var actions: [PromptCardAction]
    /// An answer is on its way to the terminal.
    public var sending: Bool?
    /// Why the last answer was not sent.
    public var notice: String?

    public init(agent: String, cardId: String, cardVersion: Int = PromptCard.currentVersion, kind: PromptCardKind,
                title: String, subtitle: String? = nil, subject: String? = nil, permission: String? = nil,
                message: String? = nil, tabs: [PromptCardTab]? = nil, activeTab: Int? = nil,
                tabsSelectable: Bool? = nil, rows: [PromptCardRow] = [], highlighted: Int? = nil,
                multiSelect: Bool? = nil, field: PromptCardField? = nil, chooser: PromptCardChooser? = nil,
                blocks: [PromptCardBlock]? = nil, summary: [String]? = nil, actions: [PromptCardAction] = [],
                sending: Bool? = nil, notice: String? = nil) {
        self.agent = agent
        self.cardId = cardId
        self.cardVersion = cardVersion
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.subject = subject
        self.permission = permission
        self.message = message
        self.tabs = tabs
        self.activeTab = activeTab
        self.tabsSelectable = tabsSelectable
        self.rows = rows
        self.highlighted = highlighted
        self.multiSelect = multiSelect
        self.field = field
        self.chooser = chooser
        self.blocks = blocks
        self.summary = summary
        self.actions = actions
        self.sending = sending
        self.notice = notice
    }

    /// The most characters of one row's label, detail or note, and of a
    /// block's text, the Mac sends; a permission's subject gets `maxSubject`.
    public static let maxText = 400
    public static let maxSubject = 4000

    /// The card cut to fit one line: long text shortened, then rows dropped
    /// from the end (with the blocks that draw them) until it encodes.
    public func fitting() -> PromptCard {
        func cut(_ text: String?, _ limit: Int = PromptCard.maxText) -> String? {
            guard let text, text.count > limit else { return text }
            return String(text.prefix(limit - 1)) + "…"
        }
        var card = self
        card.subject = cut(subject, Self.maxSubject)
        card.message = cut(message, Self.maxSubject)
        card.rows = rows.map {
            PromptCardRow(label: cut($0.label) ?? "", detail: cut($0.detail), note: cut($0.note), mark: $0.mark,
                          checked: $0.checked, current: $0.current, disabled: $0.disabled)
        }
        card.blocks = blocks?.map {
            var block = $0
            block.text = cut(block.text)
            return block
        }
        func tooLong(_ card: PromptCard) -> Bool {
            do {
                _ = try FrameCodec.encode(.promptCard(card))
                return false
            } catch FrameError.lineTooLong {
                return true
            } catch {
                return false
            }
        }
        while tooLong(card) {
            if !card.rows.isEmpty {
                card.rows.removeLast()
                if let highlighted = card.highlighted, highlighted >= card.rows.count { card.highlighted = nil }
                card.blocks?.removeAll { $0.type == "row" && ($0.index ?? 0) >= card.rows.count }
            } else if let blocks = card.blocks, !blocks.isEmpty {
                card.blocks?.removeLast()
            } else {
                card.subject = cut(card.subject, 200)
                card.message = cut(card.message, 200)
                card.summary = nil
                break
            }
        }
        return card
    }
}

/// RR-644: the agent's card went: it was answered, on either device, or
/// the provider moved on. `card_id` is the card it clears.
public struct PromptCardClear: Codable, Equatable, Sendable {
    public var agent: String
    public var cardId: String

    public init(agent: String, cardId: String) {
        self.agent = agent
        self.cardId = cardId
    }
}

/// RR-644: the phone answers the card `card_id`. Exactly one of `action`
/// (a button's id, or a field's action with `text`), `row` (an index into
/// `rows`), `tab` (a panel tab to show) or `option` (a chooser option).
public struct PromptAnswer: Codable, Equatable, Sendable {
    public var agent: String
    public var cardId: String
    public var action: String?
    public var row: Int?
    public var tab: Int?
    public var option: Int?
    /// What was typed into the card's field.
    public var text: String?

    public init(agent: String, cardId: String, action: String? = nil, row: Int? = nil, tab: Int? = nil,
                option: Int? = nil, text: String? = nil) {
        self.agent = agent
        self.cardId = cardId
        self.action = action
        self.row = row
        self.tab = tab
        self.option = option
        self.text = text
    }
}

/// RR-644: the Mac's word on a `prompt_answer`. `accepted: false` with a
/// `reason` means nothing reached the terminal, for example because the card
/// had already changed or gone; the phone shows the reason.
public struct PromptAnswerResult: Codable, Equatable, Sendable {
    public var agent: String
    public var cardId: String
    public var accepted: Bool
    public var reason: String?

    public init(agent: String, cardId: String, accepted: Bool, reason: String? = nil) {
        self.agent = agent
        self.cardId = cardId
        self.accepted = accepted
        self.reason = reason
    }
}

public struct Control: Codable, Equatable, Sendable {
    public var clientId: String
    public var action: ControlAction
    /// RR-532: the agent the control is for, by slug. Absent: the focused agent.
    public var agent: String?

    public init(clientId: String, action: ControlAction, agent: String? = nil) {
        self.clientId = clientId
        self.action = action
        self.agent = agent
    }
}

/// The phone's Remote mode switch changed (RR-454). On: the phone owns the
/// microphone and speaker. Off: speech plays on the Mac and the phone shows text.
public struct RemoteMode: Codable, Equatable, Sendable {
    public var clientId: String
    public var enabled: Bool

    public init(clientId: String, enabled: Bool) {
        self.clientId = clientId
        self.enabled = enabled
    }
}

/// RR-673: this phone started recording a note, or saved or cancelled it, so
/// the Mac speaks nothing meanwhile. A pause is still a recording. `hello`
/// restates it on every connection.
public struct RecordingState: Codable, Equatable, Sendable {
    public var clientId: String
    public var recording: Bool
    /// How long it has run, when it is recording: seconds, so the two clocks
    /// never have to agree.
    public var recordingSeconds: Int?

    public init(clientId: String, recording: Bool, recordingSeconds: Int? = nil) {
        self.clientId = clientId
        self.recording = recording
        self.recordingSeconds = recordingSeconds
    }
}

/// RR-645: the Mac asks the phone to turn its Remote mode switch on or off,
/// from the session wheel. The phone changes the switch as if the user had,
/// keeps it, and answers with `remote_mode`, which is what the Mac shows. A
/// phone built before it logs the unknown type and changes nothing.
public struct RemoteModeRequest: Codable, Equatable, Sendable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

/// What a `session_command` asks Relay Runner on the Mac to do (RR-456).
public enum SessionAction: String, Codable, Sendable {
    case listProjects = "list_projects"
    case start, stop, state
}

/// The Mac's Relay session as `session_state` reports it (RR-456).
public enum SessionPhase: String, Codable, Sendable {
    /// Named so that `SessionPhase?` comparisons never read as `Optional.none`.
    case noSession = "none"
    case starting, ready, failed
}

/// Lists projects, or starts, stops or inspects the Mac's Relay session
/// (RR-456). The Mac's provider, model and effort defaults apply. RR-523:
/// `agent` names the agent to start by slug (`puck`, `isabella`, `george`,
/// `sky`); a start without it, from an older phone build, starts the most
/// recently active agent, or Puck if none has run. RR-532: a start without
/// `project_id` starts in the built-in general-tasks project, as the Mac's
/// own Start Session does.
public struct SessionCommand: Codable, Equatable, Sendable {
    public var clientId: String
    public var action: SessionAction
    public var projectId: String?
    public var agent: String?

    public init(clientId: String, action: SessionAction, projectId: String? = nil, agent: String? = nil) {
        self.clientId = clientId
        self.action = action
        self.projectId = projectId
        self.agent = agent
    }
}

/// A registered project as `session_state` lists it. `availability` is the
/// Mac registry's value (`available`, `missing`, ...); only `available`
/// projects can start.
public struct ProjectSummary: Codable, Equatable, Sendable {
    public var projectId: String
    public var displayName: String
    public var availability: String

    public init(projectId: String, displayName: String, availability: String) {
        self.projectId = projectId
        self.displayName = displayName
        self.availability = availability
    }

    public var isAvailable: Bool { availability == "available" }
}

public struct Ack: Codable, Equatable, Sendable {
    public var seq: Int
    public var played: Bool

    public init(seq: Int, played: Bool) {
        self.seq = seq
        self.played = played
    }
}

public struct Ping: Codable, Equatable, Sendable {
    public var t: Int

    public init(t: Int) { self.t = t }
}

public struct Welcome: Codable, Equatable, Sendable {
    public var `protocol`: Int
    public var sessionState: String
    public var serverSeq: Int
    public var resumedFrom: Int?
    public var dropped: Bool

    public init(protocol: Int = RelayRemoteProtocol.version, sessionState: String, serverSeq: Int,
                resumedFrom: Int? = nil, dropped: Bool) {
        self.protocol = `protocol`
        self.sessionState = sessionState
        self.serverSeq = serverSeq
        self.resumedFrom = resumedFrom
        self.dropped = dropped
    }
}

public struct Accepted: Codable, Equatable, Sendable {
    public var clientId: String
    public var relayCommandSeq: Int
    public var relayCommandId: String
    /// RR-532: the agent whose inbox took the utterance. Absent from a Mac
    /// that does not route by agent.
    public var agent: String?

    public init(clientId: String, relayCommandSeq: Int, relayCommandId: String, agent: String? = nil) {
        self.clientId = clientId
        self.relayCommandSeq = relayCommandSeq
        self.relayCommandId = relayCommandId
        self.agent = agent
    }
}

public struct Speech: Codable, Equatable, Sendable {
    public var seq: Int
    public var kind: SpeechKind
    public var source: SpeechSource
    public var text: String
    public var relayCommandSeq: Int?
    public var spokenBy: SpokenBy?
    /// True when `speech_audio` parts in the Mac's voice follow (RR-457).
    public var audio: Bool?
    /// RR-532: the agent speaking. Absent: the focused agent, as before.
    public var agent: String?
    /// RR-638: a final that corrects the acknowledgement already spoken for
    /// its command, so the chat keeps that line above it. Absent: it does not.
    public var correctsAcknowledgement: Bool?

    public init(seq: Int, kind: SpeechKind, source: SpeechSource, text: String, relayCommandSeq: Int? = nil,
                spokenBy: SpokenBy? = nil, audio: Bool? = nil, agent: String? = nil,
                correctsAcknowledgement: Bool? = nil) {
        self.seq = seq
        self.kind = kind
        self.source = source
        self.text = text
        self.relayCommandSeq = relayCommandSeq
        self.spokenBy = spokenBy
        self.audio = audio
        self.agent = agent
        self.correctsAcknowledgement = correctsAcknowledgement
    }
}

/// One slice of the Mac's voice for the `speech` frame `seq` (RR-457). The parts
/// of one seq are consecutive slices of one encoded stream. `parts` is the total
/// once known, otherwise 0; the final part carries `last: true`. It takes no seq
/// of its own and is replayed with the frame it voices.
public struct SpeechAudio: Codable, Equatable, Sendable {
    public var seq: Int
    public var part: Int
    public var parts: Int
    public var format: AudioFormat
    public var sampleRate: Int
    /// Base64, at most `RelayRemoteProtocol.maxAudioDataBytes`.
    public var data: String
    public var last: Bool?
    /// RR-532: the agent of the `speech` frame this voices.
    public var agent: String?

    public init(seq: Int, part: Int, parts: Int, format: AudioFormat, sampleRate: Int, data: String,
                last: Bool? = nil, agent: String? = nil) {
        self.seq = seq
        self.part = part
        self.parts = parts
        self.format = format
        self.sampleRate = sampleRate
        self.data = data
        self.last = last
        self.agent = agent
    }
}

public struct SpeechControl: Codable, Equatable, Sendable {
    public var seq: Int
    public var action: SpeechControlAction
    public var reason: String?
    /// RR-532: the agent whose speech stops or skips. Absent: every agent's,
    /// as before.
    public var agent: String?

    public init(seq: Int, action: SpeechControlAction, reason: String? = nil, agent: String? = nil) {
        self.seq = seq
        self.action = action
        self.reason = reason
        self.agent = agent
    }
}

public struct Status: Codable, Equatable, Sendable {
    public var seq: Int
    public var text: String
    /// RR-532: the agent the status is about, when it is about one.
    public var agent: String?

    public init(seq: Int, text: String, agent: String? = nil) {
        self.seq = seq
        self.text = text
        self.agent = agent
    }
}

public struct ErrorFrame: Codable, Equatable, Sendable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct Pong: Codable, Equatable, Sendable {
    public var t: Int

    public init(t: Int) { self.t = t }
}

/// Relay Runner's session as the Mac app reports it (RR-456). The app sends
/// it over the session-control socket when no voice bridge is running, and
/// in answer to a `session_command`. `app_running: false` comes from the
/// forced-command helper when neither socket is listening. `projects` is
/// present on `list_projects` and on first contact; `error` explains a
/// refused or failed command. RR-523: `active_agent` is the active agent's
/// slug and `running_agents` every running agent's, in table order. RR-532:
/// `agents` is one entry per agent in table order, running or not, from a Mac
/// that reports per-agent state; absent from an older one. RR-669: `notes` is
/// true from a Mac that answers `notes_command`; absent from an older one.
/// RR-673: `recording` is true while the Mac records a note, a pause
/// included, so the phone plays nothing either; absent otherwise.
public struct SessionState: Codable, Equatable, Sendable {
    public var appRunning: Bool
    public var session: SessionPhase
    public var projectId: String?
    public var projectName: String?
    public var projects: [ProjectSummary]?
    public var error: String?
    public var activeAgent: String?
    public var runningAgents: [String]?
    public var agents: [AgentStatus]?
    public var notes: Bool?
    public var recording: Bool?
    /// RR-672: true from a Mac that takes `recording_offer`.
    public var recordings: Bool?

    public init(appRunning: Bool, session: SessionPhase, projectId: String? = nil, projectName: String? = nil,
                projects: [ProjectSummary]? = nil, error: String? = nil,
                activeAgent: String? = nil, runningAgents: [String]? = nil, agents: [AgentStatus]? = nil,
                notes: Bool? = nil, recording: Bool? = nil, recordings: Bool? = nil) {
        self.appRunning = appRunning
        self.session = session
        self.projectId = projectId
        self.projectName = projectName
        self.projects = projects
        self.error = error
        self.activeAgent = activeAgent
        self.runningAgents = runningAgents
        self.agents = agents
        self.notes = notes
        self.recording = recording
        self.recordings = recordings
    }
}

/// What one agent is doing, as `session_state.agents` reports it (RR-532).
public enum AgentActivity: String, Codable, Sendable {
    /// Not running.
    case off
    case starting
    /// Running and idle.
    case ready
    /// Running a turn.
    case working
    /// Taking the user's speech.
    case listening
    /// Its reply is playing.
    case playing
}

/// One agent inside `session_state.agents` (RR-532; not a frame).
public struct AgentStatus: Codable, Equatable, Sendable {
    /// The slug, one of `RelayRemoteProtocol.agents`.
    public var agent: String
    public var running: Bool
    public var state: AgentActivity
    /// A short line about the agent's current work, when it has one.
    public var workingOn: String?
    /// How the agent routes change requests, as its Mac agent card sets it:
    /// one of `RelayRemoteProtocol.workStyles`. A phone can change it with
    /// `settings_command` (`agent` and `work_style`).
    public var workStyle: String?
    /// RR-649: what the Mac's agent orb is doing for this agent, so the
    /// phone's orb plays the same states and moments; absent from an older Mac.
    public var orb: AgentOrbStatus?

    public init(agent: String, running: Bool, state: AgentActivity, workingOn: String? = nil,
                workStyle: String? = nil, orb: AgentOrbStatus? = nil) {
        self.agent = agent
        self.running = running
        self.state = state
        self.workingOn = workingOn
        self.workStyle = workStyle
        self.orb = orb
    }
}

/// RR-649: one agent's orb cue as the Mac's chat maps it (RR-648's
/// `AgentOrbCue`), inside `session_state.agents` (not a frame). The values
/// are `AgentOrbState` and `AgentOrbMoment` raw values; a phone ignores
/// one it does not know.
public struct AgentOrbStatus: Codable, Equatable, Sendable {
    /// The state the orb holds: `stopped`, `starting`, `idle`, `listening`, `thinking`,
    /// `working` or `responding`.
    public var state: String
    /// A moment held while something lasts: a running tool, a waiting
    /// permission or question.
    public var hold: String?
    /// The newest one-shot moment, and its serial, which rises by one for
    /// each moment the Mac posts for the agent. A phone plays a moment when
    /// the serial changes, never the one it first sees.
    public var moment: String?
    public var pulse: Int?

    public init(state: String, hold: String? = nil, moment: String? = nil, pulse: Int? = nil) {
        self.state = state
        self.hold = hold
        self.moment = moment
        self.pulse = pulse
    }
}

// MARK: - Workspace feed (RR-532)

public enum WorkspaceAction: String, Codable, Sendable {
    case list
    /// RR-551: one ticket's text, answered with `workspace_ticket`.
    case get
}

/// Asks the Mac for its Workspace: the registered projects and their open
/// tickets (`list`, answered with `workspace_state`), or, with `get`, the
/// text of the ticket `ticketId` in project `projectId` (RR-551, answered
/// with `workspace_ticket`).
public struct WorkspaceCommand: Codable, Equatable, Sendable {
    public var clientId: String
    public var action: WorkspaceAction
    /// `get` only: the `id` of the ticket's entry in `workspace_state.projects`.
    public var projectId: String?
    /// `get` only: the ticket id, for example `RR-120`.
    public var ticketId: String?

    public init(clientId: String, action: WorkspaceAction = .list, projectId: String? = nil,
                ticketId: String? = nil) {
        self.clientId = clientId
        self.action = action
        self.projectId = projectId
        self.ticketId = ticketId
    }
}

/// The Workspace lanes the phone shows, in the order it groups them.
public enum TicketStatus: String, Codable, Sendable {
    case inProgress = "in_progress"
    case queued, backlog
}

/// A project inside `workspace_state.projects` (not a frame).
public struct WorkspaceProject: Codable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// A ticket inside `workspace_state.tickets` (not a frame).
public struct WorkspaceTicket: Codable, Equatable, Sendable {
    /// The ticket id, for example `RR-120`.
    public var id: String
    public var title: String
    public var status: TicketStatus
    /// The `id` of its entry in `workspace_state.projects`.
    public var projectId: String
    /// The agent that owns it, by slug, when one does.
    public var agent: String?

    public init(id: String, title: String, status: TicketStatus, projectId: String, agent: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.projectId = projectId
        self.agent = agent
    }
}

/// The Mac's answer to `workspace_command`. `error` says why the list is
/// empty when the Mac could not read it. RR-543: `truncated` is true when the
/// Mac left tickets out to keep the list short; absent means complete.
/// RR-585: `stale` is true when the Mac could not read the board just now and
/// sent the last list it did read instead; absent means fresh.
public struct WorkspaceState: Codable, Equatable, Sendable {
    public var projects: [WorkspaceProject]
    public var tickets: [WorkspaceTicket]
    public var error: String?
    public var truncated: Bool?
    public var stale: Bool?

    public init(projects: [WorkspaceProject], tickets: [WorkspaceTicket], error: String? = nil,
                truncated: Bool? = nil, stale: Bool? = nil) {
        self.projects = projects
        self.tickets = tickets
        self.error = error
        self.truncated = truncated
        self.stale = stale
    }
}

/// The lanes a `workspace_ticket` can name: the list's three, plus `done` for
/// a ticket that finished while the phone had it open (RR-551).
public enum TicketDetailStatus: String, Codable, Sendable {
    case inProgress = "in_progress"
    case queued, backlog, done
}

/// The Mac's answer to `workspace_command` `get` (RR-551): one ticket's text.
/// `markdown` is the ticket's body, everything after its frontmatter,
/// unchanged and at most `maxMarkdownBytes` of UTF-8; `truncated` is true when
/// it was cut. When the Mac cannot serve the ticket it sends `error` in place
/// of `markdown`, still naming the project and ticket it was asked for.
public struct WorkspaceTicketDetail: Codable, Equatable, Sendable {
    /// The most body text the Mac sends, in UTF-8 bytes.
    public static let maxMarkdownBytes = 64 * 1024

    public var projectId: String
    public var ticketId: String
    public var title: String?
    public var status: TicketDetailStatus?
    /// The agent that owns it, by slug, when one does.
    public var agent: String?
    public var markdown: String?
    public var truncated: Bool?
    public var error: String?

    public init(projectId: String, ticketId: String, title: String? = nil, status: TicketDetailStatus? = nil,
                agent: String? = nil, markdown: String? = nil, truncated: Bool? = nil, error: String? = nil) {
        self.projectId = projectId
        self.ticketId = ticketId
        self.title = title
        self.status = status
        self.agent = agent
        self.markdown = markdown
        self.truncated = truncated
        self.error = error
    }
}

// MARK: - Settings (RR-532)

public enum SettingsAction: String, Codable, Sendable {
    case get, set
}

/// Reads the Mac's settings, or changes the keys a `set` carries; absent keys
/// are left alone. Answered with `settings_state`. The orchestrator provider
/// is reported but cannot be changed from the phone.
public struct SettingsCommand: Codable, Equatable, Sendable {
    public var clientId: String
    public var action: SettingsAction
    /// Speech speed in hundredths: 130 is 1.3x, the desktop's TTS rate.
    public var speechSpeedPercent: Int?
    /// One of `settings_state.model_options`.
    public var model: String?
    /// One of `settings_state.effort_options`.
    public var effort: String?
    /// One of `settings_state.sizing_options`.
    public var sizing: String?
    /// With `work_style`: the agent whose work style changes, one of
    /// `RelayRemoteProtocol.agents`. The new style shows in that agent's
    /// `session_state.agents` entry.
    public var agent: String?
    /// One of `RelayRemoteProtocol.workStyles`; needs `agent`.
    public var workStyle: String?

    public init(clientId: String, action: SettingsAction, speechSpeedPercent: Int? = nil, model: String? = nil,
                effort: String? = nil, sizing: String? = nil, agent: String? = nil, workStyle: String? = nil) {
        self.clientId = clientId
        self.action = action
        self.speechSpeedPercent = speechSpeedPercent
        self.model = model
        self.effort = effort
        self.sizing = sizing
        self.agent = agent
        self.workStyle = workStyle
    }
}

/// One choice the Mac offers for a setting (not a frame). `value` is what a
/// `set` sends; `label` is what the phone shows.
public struct SettingOption: Codable, Equatable, Sendable {
    public var value: String
    public var label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

/// The Mac's settings, in answer to every `settings_command`. The options are
/// the Mac's own catalogue for the current provider and model, so the phone
/// never hard-codes one. `error` says why a `set` was refused; the values are
/// then the unchanged ones. A Mac that cannot serve settings answers with
/// only `error`.
public struct SettingsState: Codable, Equatable, Sendable {
    public var speechSpeedPercent: Int?
    /// `codex` or `claude`; read-only from the phone.
    public var provider: String?
    public var model: String?
    public var effort: String?
    public var sizing: String?
    public var modelOptions: [SettingOption]?
    public var effortOptions: [SettingOption]?
    public var sizingOptions: [SettingOption]?
    public var error: String?

    public init(speechSpeedPercent: Int? = nil, provider: String? = nil, model: String? = nil, effort: String? = nil,
                sizing: String? = nil, modelOptions: [SettingOption]? = nil, effortOptions: [SettingOption]? = nil,
                sizingOptions: [SettingOption]? = nil, error: String? = nil) {
        self.speechSpeedPercent = speechSpeedPercent
        self.provider = provider
        self.model = model
        self.effort = effort
        self.sizing = sizing
        self.modelOptions = modelOptions
        self.effortOptions = effortOptions
        self.sizingOptions = sizingOptions
        self.error = error
    }
}

public enum FrameDirection: Sendable {
    case phoneToMac, macToPhone
}

public enum Frame: Equatable, Sendable {
    case hello(Hello)
    case utterance(Utterance)
    case control(Control)
    case remoteMode(RemoteMode)
    case recordingState(RecordingState)
    case sessionCommand(SessionCommand)
    case ack(Ack)
    case ping(Ping)
    case welcome(Welcome)
    case accepted(Accepted)
    case speech(Speech)
    case speechAudio(SpeechAudio)
    case speechControl(SpeechControl)
    case status(Status)
    case error(ErrorFrame)
    case pong(Pong)
    case sessionState(SessionState)
    case workspaceCommand(WorkspaceCommand)
    case workspaceState(WorkspaceState)
    case workspaceTicket(WorkspaceTicketDetail)
    case settingsCommand(SettingsCommand)
    case settingsState(SettingsState)
    case fileUpload(FileUpload)
    case uploadResult(UploadResult)
    case media(Media)
    case mediaChunk(MediaChunk)
    case mediaAck(MediaAck)
    case linkPreviewRequest(LinkPreviewRequest)
    case linkPreview(LinkPreview)
    case commandListRequest(CommandListRequest)
    case commandList(CommandList)
    case remoteModeRequest(RemoteModeRequest)
    case promptCard(PromptCard)
    case promptCardClear(PromptCardClear)
    case promptAnswer(PromptAnswer)
    case promptAnswerResult(PromptAnswerResult)
    case agentWork(AgentWork)
    case chatRow(ChatRowFrame)
    case notesCommand(NotesCommand)
    case notesState(NotesState)
    case noteDetail(NoteDetail)
    case noteText(NoteText)
    case noteDeleted(NoteDeleted)
    case noteAnswer(NoteAnswer)
    case recordingOffer(RecordingOffer)
    case recordingChunk(RecordingChunk)
    case recordingStatus(RecordingStatus)

    public var typeName: String {
        switch self {
        case .hello: return "hello"
        case .utterance: return "utterance"
        case .control: return "control"
        case .remoteMode: return "remote_mode"
        case .recordingState: return "recording_state"
        case .sessionCommand: return "session_command"
        case .ack: return "ack"
        case .ping: return "ping"
        case .welcome: return "welcome"
        case .accepted: return "accepted"
        case .speech: return "speech"
        case .speechAudio: return "speech_audio"
        case .speechControl: return "speech_control"
        case .status: return "status"
        case .error: return "error"
        case .pong: return "pong"
        case .sessionState: return "session_state"
        case .workspaceCommand: return "workspace_command"
        case .workspaceState: return "workspace_state"
        case .workspaceTicket: return "workspace_ticket"
        case .settingsCommand: return "settings_command"
        case .settingsState: return "settings_state"
        case .fileUpload: return "file_upload"
        case .uploadResult: return "upload_result"
        case .media: return "media"
        case .mediaChunk: return "media_chunk"
        case .mediaAck: return "media_ack"
        case .linkPreviewRequest: return "link_preview_request"
        case .linkPreview: return "link_preview"
        case .commandListRequest: return "command_list_request"
        case .commandList: return "command_list"
        case .remoteModeRequest: return "remote_mode_request"
        case .promptCard: return "prompt_card"
        case .promptCardClear: return "prompt_card_clear"
        case .promptAnswer: return "prompt_answer"
        case .promptAnswerResult: return "prompt_answer_result"
        case .agentWork: return "agent_work"
        case .chatRow: return "chat_row"
        case .notesCommand: return "notes_command"
        case .notesState: return "notes_state"
        case .noteDetail: return "note_detail"
        case .noteText: return "note_text"
        case .noteDeleted: return "note_deleted"
        case .noteAnswer: return "note_answer"
        case .recordingOffer: return "recording_offer"
        case .recordingChunk: return "recording_chunk"
        case .recordingStatus: return "recording_status"
        }
    }

    public var direction: FrameDirection {
        switch self {
        case .hello, .utterance, .control, .remoteMode, .recordingState, .sessionCommand, .ack, .ping, .workspaceCommand,
             .settingsCommand, .fileUpload, .mediaAck, .linkPreviewRequest, .commandListRequest, .promptAnswer,
             .notesCommand, .recordingOffer, .recordingChunk: return .phoneToMac
        default: return .macToPhone
        }
    }

    /// RR-532: the agent an agent-addressed frame names (`utterance`,
    /// `control`, `accepted`, `speech`, `speech_audio`, `speech_control`,
    /// `status`). Nil when it names none, which means the focused agent.
    public var agent: String? {
        switch self {
        case .utterance(let f): return f.agent
        case .control(let f): return f.agent
        case .accepted(let f): return f.agent
        case .speech(let f): return f.agent
        case .speechAudio(let f): return f.agent
        case .speechControl(let f): return f.agent
        case .status(let f): return f.agent
        case .media(let f): return f.agent
        case .promptCard(let f): return f.agent
        case .promptCardClear(let f): return f.agent
        case .promptAnswer(let f): return f.agent
        case .promptAnswerResult(let f): return f.agent
        case .agentWork(let f): return f.agent
        case .chatRow(let f): return f.agent
        default: return nil
        }
    }

    /// The per-device sequence number carried by replayable Mac-to-phone frames.
    /// `speech_audio` takes none: its `seq` names the `speech` frame it voices.
    public var seq: Int? {
        switch self {
        case .speech(let f): return f.seq
        case .speechControl(let f): return f.seq
        case .status(let f): return f.seq
        default: return nil
        }
    }
}

extension Frame: Codable {
    private enum TypeKey: String, CodingKey { case type }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: TypeKey.self)
        try container.encode(typeName, forKey: .type)
        switch self {
        case .hello(let f): try f.encode(to: encoder)
        case .utterance(let f): try f.encode(to: encoder)
        case .control(let f): try f.encode(to: encoder)
        case .remoteMode(let f): try f.encode(to: encoder)
        case .recordingState(let f): try f.encode(to: encoder)
        case .sessionCommand(let f): try f.encode(to: encoder)
        case .ack(let f): try f.encode(to: encoder)
        case .ping(let f): try f.encode(to: encoder)
        case .welcome(let f): try f.encode(to: encoder)
        case .accepted(let f): try f.encode(to: encoder)
        case .speech(let f): try f.encode(to: encoder)
        case .speechAudio(let f): try f.encode(to: encoder)
        case .speechControl(let f): try f.encode(to: encoder)
        case .status(let f): try f.encode(to: encoder)
        case .error(let f): try f.encode(to: encoder)
        case .pong(let f): try f.encode(to: encoder)
        case .sessionState(let f): try f.encode(to: encoder)
        case .workspaceCommand(let f): try f.encode(to: encoder)
        case .workspaceState(let f): try f.encode(to: encoder)
        case .workspaceTicket(let f): try f.encode(to: encoder)
        case .settingsCommand(let f): try f.encode(to: encoder)
        case .settingsState(let f): try f.encode(to: encoder)
        case .fileUpload(let f): try f.encode(to: encoder)
        case .uploadResult(let f): try f.encode(to: encoder)
        case .media(let f): try f.encode(to: encoder)
        case .mediaChunk(let f): try f.encode(to: encoder)
        case .mediaAck(let f): try f.encode(to: encoder)
        case .linkPreviewRequest(let f): try f.encode(to: encoder)
        case .linkPreview(let f): try f.encode(to: encoder)
        case .commandListRequest(let f): try f.encode(to: encoder)
        case .commandList(let f): try f.encode(to: encoder)
        case .remoteModeRequest(let f): try f.encode(to: encoder)
        case .promptCard(let f): try f.encode(to: encoder)
        case .promptCardClear(let f): try f.encode(to: encoder)
        case .promptAnswer(let f): try f.encode(to: encoder)
        case .promptAnswerResult(let f): try f.encode(to: encoder)
        case .agentWork(let f): try f.encode(to: encoder)
        case .chatRow(let f): try f.encode(to: encoder)
        case .notesCommand(let f): try f.encode(to: encoder)
        case .notesState(let f): try f.encode(to: encoder)
        case .noteDetail(let f): try f.encode(to: encoder)
        case .noteText(let f): try f.encode(to: encoder)
        case .noteDeleted(let f): try f.encode(to: encoder)
        case .noteAnswer(let f): try f.encode(to: encoder)
        case .recordingOffer(let f): try f.encode(to: encoder)
        case .recordingChunk(let f): try f.encode(to: encoder)
        case .recordingStatus(let f): try f.encode(to: encoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: TypeKey.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "hello": self = .hello(try Hello(from: decoder))
        case "utterance": self = .utterance(try Utterance(from: decoder))
        case "control": self = .control(try Control(from: decoder))
        case "remote_mode": self = .remoteMode(try RemoteMode(from: decoder))
        case "recording_state": self = .recordingState(try RecordingState(from: decoder))
        case "session_command": self = .sessionCommand(try SessionCommand(from: decoder))
        case "ack": self = .ack(try Ack(from: decoder))
        case "ping": self = .ping(try Ping(from: decoder))
        case "welcome": self = .welcome(try Welcome(from: decoder))
        case "accepted": self = .accepted(try Accepted(from: decoder))
        case "speech": self = .speech(try Speech(from: decoder))
        case "speech_audio": self = .speechAudio(try SpeechAudio(from: decoder))
        case "speech_control": self = .speechControl(try SpeechControl(from: decoder))
        case "status": self = .status(try Status(from: decoder))
        case "error": self = .error(try ErrorFrame(from: decoder))
        case "pong": self = .pong(try Pong(from: decoder))
        case "session_state": self = .sessionState(try SessionState(from: decoder))
        case "workspace_command": self = .workspaceCommand(try WorkspaceCommand(from: decoder))
        case "workspace_state": self = .workspaceState(try WorkspaceState(from: decoder))
        case "workspace_ticket": self = .workspaceTicket(try WorkspaceTicketDetail(from: decoder))
        case "settings_command": self = .settingsCommand(try SettingsCommand(from: decoder))
        case "settings_state": self = .settingsState(try SettingsState(from: decoder))
        case "file_upload": self = .fileUpload(try FileUpload(from: decoder))
        case "upload_result": self = .uploadResult(try UploadResult(from: decoder))
        case "media": self = .media(try Media(from: decoder))
        case "media_chunk": self = .mediaChunk(try MediaChunk(from: decoder))
        case "media_ack": self = .mediaAck(try MediaAck(from: decoder))
        case "link_preview_request": self = .linkPreviewRequest(try LinkPreviewRequest(from: decoder))
        case "link_preview": self = .linkPreview(try LinkPreview(from: decoder))
        case "command_list_request": self = .commandListRequest(try CommandListRequest(from: decoder))
        case "command_list": self = .commandList(try CommandList(from: decoder))
        case "remote_mode_request": self = .remoteModeRequest(try RemoteModeRequest(from: decoder))
        case "prompt_card": self = .promptCard(try PromptCard(from: decoder))
        case "prompt_card_clear": self = .promptCardClear(try PromptCardClear(from: decoder))
        case "prompt_answer": self = .promptAnswer(try PromptAnswer(from: decoder))
        case "prompt_answer_result": self = .promptAnswerResult(try PromptAnswerResult(from: decoder))
        case "agent_work": self = .agentWork(try AgentWork(from: decoder))
        case "chat_row": self = .chatRow(try ChatRowFrame(from: decoder))
        case "notes_command": self = .notesCommand(try NotesCommand(from: decoder))
        case "notes_state": self = .notesState(try NotesState(from: decoder))
        case "note_detail": self = .noteDetail(try NoteDetail(from: decoder))
        case "note_text": self = .noteText(try NoteText(from: decoder))
        case "note_deleted": self = .noteDeleted(try NoteDeleted(from: decoder))
        case "note_answer": self = .noteAnswer(try NoteAnswer(from: decoder))
        case "recording_offer": self = .recordingOffer(try RecordingOffer(from: decoder))
        case "recording_chunk": self = .recordingChunk(try RecordingChunk(from: decoder))
        case "recording_status": self = .recordingStatus(try RecordingStatus(from: decoder))
        default: throw FrameError.unknownType(type)
        }
    }
}
