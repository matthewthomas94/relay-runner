import Foundation

/// RR-627: a digest's job state, as the daemon's library reports it (RR-625).
enum DigestStatus: String, Decodable, Equatable {
    case extracted
    case writingScript = "writing_script"
    case recording
    case ready
    case failed

    /// Still being made: the list refreshes quickly while any digest is.
    var isInProgress: Bool {
        self == .extracted || self == .writingScript || self == .recording
    }
}

/// One host's line in a digest's script.
struct DigestTurn: Decodable, Equatable {
    let speaker: String
    let text: String

    /// The host's name as the transcript labels it. The speaker label, never
    /// the turn's position, says who speaks.
    var speakerName: String {
        switch speaker.lowercased() {
        case "isabella": return "Isabella"
        case "puck": return "Puck"
        default: return speaker.capitalized
        }
    }
}

struct DigestChapter: Decodable, Equatable {
    let title: String
    let turnIndex: Int
}

/// `script.json`.
struct DigestScript: Decodable, Equatable {
    let title: String
    let summary: String
    let dialogue: [DigestTurn]
    let chapters: [DigestChapter]
}

/// `timings.json`: where each turn and chapter falls in `audio.m4a`, in seconds.
struct DigestTimings: Decodable, Equatable {
    struct Turn: Decodable, Equatable {
        let speaker: String
        let start: Double
        let end: Double
    }

    struct Chapter: Decodable, Equatable {
        let title: String
        let turnIndex: Int
        let start: Double
    }

    let duration: Double
    let turns: [Turn]
    let chapters: [Chapter]

    /// The turn playing at `time`: the last turn that has started, so the
    /// pause after a turn keeps it highlighted until the next one begins.
    func turnIndex(at time: TimeInterval) -> Int? {
        guard let first = turns.first, time >= first.start else {
            return turns.isEmpty ? nil : 0
        }
        var low = 0
        var high = turns.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if turns[middle].start <= time {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    /// The chapter `time` falls in.
    func chapterIndex(at time: TimeInterval) -> Int? {
        chapters.lastIndex { $0.start <= time } ?? (chapters.isEmpty ? nil : 0)
    }
}

/// A digest as the daemon's routes answer it. The list leaves the detail
/// fields out; `GET …/{id}` adds them.
struct DigestCard: Decodable, Equatable, Identifiable {
    let id: String
    let title: String
    let sourceKind: String
    let sourceURL: String?
    let fileName: String?
    let createdAt: String
    let updatedAt: String?
    let status: DigestStatus
    let progress: String?
    let errorCode: String?
    let errorMessage: String?
    let duration: Double?
    let sourceTruncated: Bool
    let summary: String
    let audioPath: String?
    let script: DigestScript?
    let timings: DigestTimings?

    private enum CodingKeys: String, CodingKey {
        case id, title, status, progress, duration, summary, script, timings
        case sourceKind = "source_kind"
        case sourceURL = "source_url"
        case fileName = "file_name"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case errorCode = "error_code"
        case errorMessage = "error_message"
        case sourceTruncated = "source_truncated"
        case audioPath = "audio_path"
    }

    init(
        id: String,
        title: String,
        sourceKind: String,
        sourceURL: String? = nil,
        fileName: String? = nil,
        createdAt: String,
        updatedAt: String? = nil,
        status: DigestStatus,
        progress: String? = nil,
        errorCode: String? = nil,
        errorMessage: String? = nil,
        duration: Double? = nil,
        sourceTruncated: Bool = false,
        summary: String = "",
        audioPath: String? = nil,
        script: DigestScript? = nil,
        timings: DigestTimings? = nil
    ) {
        self.id = id
        self.title = title
        self.sourceKind = sourceKind
        self.sourceURL = sourceURL
        self.fileName = fileName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.status = status
        self.progress = progress
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.duration = duration
        self.sourceTruncated = sourceTruncated
        self.summary = summary
        self.audioPath = audioPath
        self.script = script
        self.timings = timings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        sourceKind = try container.decodeIfPresent(String.self, forKey: .sourceKind) ?? "text"
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        status = try container.decode(DigestStatus.self, forKey: .status)
        progress = try container.decodeIfPresent(String.self, forKey: .progress)
        errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        sourceTruncated = try container.decodeIfPresent(Bool.self, forKey: .sourceTruncated) ?? false
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        audioPath = try container.decodeIfPresent(String.self, forKey: .audioPath)
        // A script or timings file the app cannot read leaves the digest
        // showing without a transcript, rather than failing the whole card.
        script = try? container.decodeIfPresent(DigestScript.self, forKey: .script)
        timings = try? container.decodeIfPresent(DigestTimings.self, forKey: .timings)
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled digest" : trimmed
    }

    /// Where the digest came from: the link's site, the file's name, or
    /// "Pasted text".
    var sourceLabel: String {
        switch sourceKind {
        case "url":
            if let sourceURL, let host = URL(string: sourceURL)?.host() {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
            return "Link"
        case "file":
            return fileName ?? "File"
        default:
            return "Pasted text"
        }
    }

    /// The link a source opens in the browser; only web links.
    var sourceLink: URL? {
        guard sourceKind == "url", let sourceURL, let url = URL(string: sourceURL),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }

    /// What the list card says about a digest still being made, or failed.
    var statusLabel: String? {
        switch status {
        case .ready:
            return nil
        case .failed:
            return "Failed"
        case .extracted:
            return progress ?? "Queued"
        case .writingScript:
            return progress ?? "Writing the script"
        case .recording:
            return progress ?? "Recording voices"
        }
    }

    /// The message a failed digest shows beside Retry.
    var failureMessage: String? {
        guard status == .failed else { return nil }
        let message = errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return message.isEmpty ? "This digest could not be made. Retry to try again." : message
    }

    var audioURL: URL? {
        guard status == .ready, let audioPath, !audioPath.isEmpty else { return nil }
        return URL(fileURLWithPath: audioPath)
    }
}

struct DigestListResponse: Decodable, Equatable {
    let digests: [DigestCard]
    let totalCount: Int

    private enum CodingKeys: String, CodingKey {
        case digests
        case totalCount = "total_count"
    }
}

struct DigestResponse: Decodable, Equatable {
    let digest: DigestCard
}

struct DigestDeleteResponse: Decodable, Equatable {
    let id: String
    let deleted: Bool
}

/// `POST /v1/artifacts/digests/create`.
struct DigestCreateRequest: Equatable {
    enum Source: Equatable {
        case link(URL)
        case text
        case file(name: String)
    }

    let title: String
    let source: Source
    let text: String

    var payload: [String: Any] {
        var payload: [String: Any] = ["title": title, "text": text]
        switch source {
        case .link(let url):
            payload["source_kind"] = "url"
            payload["source_url"] = url.absoluteString
        case .text:
            payload["source_kind"] = "text"
        case .file(let name):
            payload["source_kind"] = "file"
            payload["file_name"] = name
        }
        return payload
    }
}

enum DigestTimeFormat {
    /// "3:05", or "1:02:05" past an hour.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, rest)
        }
        return String(format: "%d:%02d", minutes, rest)
    }

    /// "About 3 min", for a list card.
    static func minutes(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        return "\(minutes) min"
    }
}
