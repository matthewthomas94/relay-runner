#if DEBUG
import Foundation
import RelayRemoteKit
import RelayRemoteProtocol
import UIKit

/// Debug-only sample screens for the Agents tab, opened with
/// `--stage=app --agents-sample=<name>` for simulator screenshots. Each one is
/// a reference image's state: 21 ready, 22 holding, 23 playing, 24 not-running,
/// 25 unreachable, and long-draft for the dock at five lines. RR-617:
/// snippet and snippet-expanded show a snippet to copy, link-card a reply's link cards.
enum AgentsSample: String, CaseIterable {
    case ready, holding, playing
    case notRunning = "not-running"
    case unreachable
    case longDraft = "long-draft"
    case snippet
    case snippetExpanded = "snippet-expanded"
    case linkCard = "link-card"
    /// The `/` menu over a typed `/co`.
    case commandMenu = "command-menu"
    /// RR-644: the Mac chat's cards, one of each kind.
    case cardApproval = "card-approval"
    case cardQuestion = "card-question"
    case cardPicker = "card-picker"
    case cardPanel = "card-panel"

    @MainActor
    var state: AgentsScreenState {
        AgentsScreenState(agents: agents, voice: voice, talkMode: .hold)
    }

    @MainActor
    var agents: AgentsModel {
        let defaults = UserDefaults(suiteName: "relay-remote.samples") ?? .standard
        let agents = AgentsModel(store: ChatStore(directory: nil), defaults: defaults)
        agents.select(self == .notRunning ? "puck" : "george")
        let today = Calendar.current.startOfDay(for: .now)
        func at(_ hour: Int, _ minute: Int) -> Date { today.addingTimeInterval(Double(hour * 3600 + minute * 60)) }
        var george = [
            ChatMessage(role: .user, text: "Show each trail’s distance and climb on one line in the list.",
                        date: at(9, 31)),
            ChatMessage(role: .agent, text: "Done. Each row now shows distance and climb together, and long trail names wrap onto a second line.",
                        date: at(9, 33), seq: 11),
            ChatMessage(role: .status, text: "Created TJ-43 in trail-journal", date: at(9, 33), seq: 12),
            ChatMessage(role: .user, text: "Great. Run the tests once both are done.", date: at(9, 35)),
        ]
        if self == .ready || self == .playing {
            george.append(ChatMessage(role: .agent,
                                      text: "Both are merged and every test passes. I’ll start on the GPX export next.",
                                      date: at(9, 38), seq: 13))
        }
        if self == .snippet || self == .snippetExpanded {
            george = [
                ChatMessage(role: .user, text: "How do I remove the old build from my Mac?", date: at(9, 40)),
                ChatMessage(role: .agent, text: "I’ve sent you the command to copy.", date: at(9, 41), seq: 14),
                ChatMessage(role: .media, text: "Uninstall command", date: at(9, 41),
                            media: ChatMedia(Media(seq: 1, mediaId: Self.snippetID, agent: "george", kind: .snippet,
                                                   mime: "text/plain; charset=utf-8", filename: "snippet.txt",
                                                   byteSize: Self.snippetText.utf8.count, sha256: String(repeating: "0", count: 64),
                                                   caption: "Uninstall command", language: "bash"))),
            ]
        }
        if self == .linkCard {
            george = [
                ChatMessage(role: .user, text: "Where are the release notes?", date: at(9, 40)),
                ChatMessage(role: .agent, text: "They’re in the pull request: \(Self.pullRequest)", date: at(9, 41), seq: 14),
                ChatMessage(role: .agent, text: "The local preview at http://localhost:3000/trails stays a plain link.",
                            date: at(9, 42), seq: 15),
            ]
        }
        agents.setSample(activities: ["puck": .off, "isabella": .off, "george": .ready, "sky": .working],
                         marked: [], reachability: self == .unreachable ? .unreachable : .reachable,
                         chats: ["george": george])
        return agents
    }

    var voice: VoiceSnapshot {
        var voice = VoiceSnapshot()
        switch self {
        case .ready: voice.waitingSeqs = [13]
        case .holding:
            voice.isTalking = true
            voice.transcript = "Could you add a dark mode preview to the trail card as well"
        case .playing: voice.playingSeq = 13
        case .notRunning, .unreachable, .longDraft, .snippet, .snippetExpanded, .linkCard, .commandMenu,
             .cardApproval, .cardQuestion, .cardPicker, .cardPanel: break
        }
        return voice
    }

    // MARK: RR-617 snippet and link card

    static let snippetID = "6f1d2c3b-4a5e-4f60-8a7b-9c0d1e2f3a4b"
    static let pullRequest = "https://github.com/apple/swift/pull/1"

    /// A long uninstall command, about 2,000 characters, as an agent would send it.
    static let snippetText: String = {
        var lines = ["#!/bin/zsh", "# Remove Trail Journal and everything it left behind", "set -euo pipefail",
                     "osascript -e 'tell application \"Trail Journal\" to quit' 2>/dev/null || true"]
        for folder in ["Application Support", "Caches", "Preferences", "Logs", "Saved Application State",
                       "HTTPStorages", "WebKit", "Containers", "Group Containers", "LaunchAgents"] {
            lines.append("rm -rf \"$HOME/Library/\(folder)/com.example.trail-journal\"* \"$HOME/Library/\(folder)/TrailJournal\"*  # \(folder.lowercased())")
        }
        lines += ["defaults delete com.example.trail-journal 2>/dev/null || true",
                  "launchctl bootout gui/$(id -u)/com.example.trail-journal.helper 2>/dev/null || true",
                  "sudo rm -rf /Applications/Trail\\ Journal.app /Library/PrivilegedHelperTools/com.example.trail-journal.helper",
                  "sudo pkgutil --forget com.example.trail-journal 2>/dev/null || true",
                  "echo \"Trail Journal removed. Restart to clear its menu bar item.\""]
        return lines.joined(separator: "\n")
    }()

    var mediaSource: MediaSource {
        MediaSource(text: { $0 == Self.snippetID ? Self.snippetText : nil })
    }

    /// The pull request's card. Its picture is the one the Mac fetched, when
    /// the simulator's caches hold `rr617-sample-link.jpg`, else a drawn one.
    var linkPreviewSource: LinkPreviewSource {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let picture = caches.appendingPathComponent("rr617-sample-link.jpg")
        if !FileManager.default.fileExists(atPath: picture.path) {
            let drawn = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300)).jpegData(withCompressionQuality: 0.8) { context in
                UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
                let title = NSAttributedString(string: "apple/swift · Pull request #1", attributes: [
                    .font: UIFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: UIColor.white])
                title.draw(at: CGPoint(x: 40, y: 120))
            }
            try? drawn.write(to: picture)
        }
        let preview = CachedLinkPreview(url: Self.pullRequest, title: "Sample pull request title", siteName: "GitHub",
                                        imageFile: picture.lastPathComponent, imageWidth: 600, imageHeight: 300)
        return LinkPreviewSource(state: { url in
            if url == Self.pullRequest { return .ready(Self.samplePreview ?? preview) }
            return .plain
        }, imageURL: { _ in picture })
    }

    /// The title and site the Mac fetched, when the simulator's caches hold `rr617-sample-link.json`.
    private static var samplePreview: CachedLinkPreview? {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        guard let data = try? Data(contentsOf: caches.appendingPathComponent("rr617-sample-link.json")),
              let preview = try? JSONDecoder().decode(LinkPreview.self, from: data), let title = preview.title else { return nil }
        return CachedLinkPreview(url: pullRequest, title: title, siteName: preview.siteName, imageFile: "rr617-sample-link.jpg",
                                 imageWidth: preview.imageWidth, imageHeight: preview.imageHeight)
    }

    /// The Mac's list for the sample's `/` menu.
    var commandSource: CommandSource {
        CommandSource(commands: { _ in [
            CommandEntry(trigger: "/", name: "compact", detail: "Clear conversation history but keep a summary in context"),
            CommandEntry(trigger: "/", name: "config", detail: "Open config panel"),
            CommandEntry(trigger: "/", name: "context", detail: "Visualize current context usage as a colored grid"),
            CommandEntry(trigger: "/", name: "copy", detail: "Copy Claude's last response to clipboard"),
            CommandEntry(trigger: "/", name: "cost", detail: "Show the total cost and duration of the current session"),
            CommandEntry(trigger: "/", name: "code-review", detail: "Review the current diff for correctness bugs"),
        ] })
    }

    // MARK: RR-644 prompt cards

    /// The card the Mac's chat shows for George in each card sample.
    var promptCard: PromptCard? {
        switch self {
        case .cardApproval:
            return PromptCard(agent: "george", cardId: "sample", kind: .permission, title: "George wants to run a command",
                              subtitle: "Run the trail list tests", subject: "swift test --filter TrailListTests",
                              permission: "command",
                              field: PromptCardField(placeholder: "Or tell George what to do instead", action: "instead"),
                              actions: [PromptCardAction(id: "allow", title: "Allow", primary: true),
                                        PromptCardAction(id: "allow_session", title: "Don’t ask again for swift test"),
                                        PromptCardAction(id: "deny", title: "Deny")])
        case .cardQuestion:
            return PromptCard(agent: "george", cardId: "sample", kind: .question, title: "Tests",
                              message: "Which suite should I run first?",
                              rows: [PromptCardRow(label: "Trail list", note: "TrailListTests, the fastest", mark: "1"),
                                     PromptCardRow(label: "Map view", note: "Renders the map panel", mark: "2"),
                                     PromptCardRow(label: "GPX export", note: "GPXExportTests", mark: "3")],
                              highlighted: 0,
                              field: PromptCardField(label: "Something else", placeholder: "Type your own answer",
                                                     action: "other"),
                              actions: [PromptCardAction(id: "chat", title: "Chat about this instead")])
        case .cardPicker:
            return PromptCard(agent: "george", cardId: "sample", kind: .picker, title: "Trust this folder?",
                              subtitle: "~/dev/trail-journal",
                              rows: [PromptCardRow(label: "Yes, I trust this folder"), PromptCardRow(label: "No, exit")],
                              highlighted: 0, actions: [PromptCardAction(id: "cancel", title: "Close")])
        case .cardPanel:
            let rows = [PromptCardRow(label: "Default (recommended)", detail: "Opus 5.5 for up to 50% of usage"),
                        PromptCardRow(label: "Opus 5.5", detail: "Most capable", current: true),
                        PromptCardRow(label: "Fable 5.2", detail: "Long tasks"),
                        PromptCardRow(label: "Sonnet 5.5", detail: "Everyday tasks"),
                        PromptCardRow(label: "Haiku 5.5", detail: "Fastest")]
            return PromptCard(agent: "george", cardId: "sample", kind: .panel, title: "Select model",
                              subtitle: "Switch between Claude models. Applies to this session and future sessions.",
                              rows: rows, highlighted: 1,
                              blocks: rows.indices.map { PromptCardBlock(type: "row", index: $0) } + [
                                PromptCardBlock(type: "rule"),
                                PromptCardBlock(type: "control", text: "◐ Medium effort (default)",
                                                actions: [PromptCardAction(id: "control.0.0", title: "←"),
                                                          PromptCardAction(id: "control.0.1", title: "→")]),
                              ],
                              actions: [PromptCardAction(id: "key.0", title: "Use this session only"),
                                        PromptCardAction(id: "key.1", title: "Save", primary: true),
                                        PromptCardAction(id: "key.2", title: "Cancel")])
        default:
            return nil
        }
    }

    var promptCardSource: PromptCardSource {
        let card = promptCard
        return PromptCardSource(card: { slug in card.flatMap { $0.agent == slug ? PromptCardModel(card: $0) : nil } })
    }

    var draft: String {
        if self == .commandMenu { return "/co" }
        guard self == .longDraft else { return "" }
        return "Could you add a dark mode preview to the trail card as well, then check that the list, the map and the trip summary all line up with the designs before you run the tests again"
    }
}

import SwiftUI

/// `--agents-sample=play-demo`: presses Play on its own every few seconds,
/// so the dock's Play and Replay swap can be recorded in the simulator. The
/// voice beam follows the live voice layer, not this demo; add
/// `--sample-glow=cycle` to see it.
struct AgentsPlayDemo: View {
    @State private var playing = false
    /// One model for both states, so the messages keep their identities.
    @State private var agents = AgentsSample.ready.agents

    var body: some View {
        AgentsScreen(state: AgentsScreenState(agents: agents,
                                              voice: (playing ? AgentsSample.playing : .ready).voice,
                                              talkMode: .hold))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                playing = true
                try? await Task.sleep(for: .seconds(2.5))
                playing = false
            }
        }
    }
}
#endif
