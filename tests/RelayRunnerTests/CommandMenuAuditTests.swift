import AppKit
import SwiftTerm
import XCTest
@testable import relay_runner

/// User, 2026-12-20: every slash command that opens a menu should open as a
/// card in the chat, in a narrow pane as in a wide one. This runs the real
/// provider CLI in the app's own terminal view, opens each command, and
/// writes what the chat reads of it. Set RELAY_COMMAND_AUDIT_DIR to run it;
/// RELAY_COMMAND_AUDIT_PROVIDER picks claude (default) or codex, and
/// RELAY_COMMAND_AUDIT_ONLY limits it to a comma-separated list.
final class CommandMenuAuditTests: XCTestCase {
    /// Commands that open something without spending a turn, changing a
    /// setting on their own or ending the session.
    static let claudeCommands = [
        "add-dir", "advisor", "agents", "autocompact", "changelog", "color", "config", "context", "cost",
        "diff", "doctor", "effort", "export", "help", "hooks", "ide", "import", "list-agents", "mcp", "memory",
        "model", "output-style", "permissions", "plugin", "powerup", "privacy-settings", "rate-limit-options",
        "resume", "rewind", "sandbox", "scroll-speed", "skills", "stats", "status", "tasks", "theme", "todos",
        "usage", "usage-credits", "workflows",
    ]
    static let codexCommands = [
        "agents", "apps", "config", "diff", "experimental", "hooks", "keymap", "mcp", "memories", "model",
        "permissions", "plugins", "ps", "resume", "skills", "status", "statusline", "subagents", "theme",
        "title", "usage", "warnings",
    ]

    func testAuditCommandMenus() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["RELAY_COMMAND_AUDIT_DIR"] else {
            throw XCTSkip("Set RELAY_COMMAND_AUDIT_DIR to audit the provider's command menus")
        }
        let provider = environment["RELAY_COMMAND_AUDIT_PROVIDER"] ?? "claude"
        let style: RelayPromptLayout.Style = provider == "codex" ? .codex : .claude
        var commands = provider == "codex" ? Self.codexCommands : Self.claudeCommands
        if let only = environment["RELAY_COMMAND_AUDIT_ONLY"] {
            commands = only.split(separator: ",").map(String.init)
        }
        let widths = (environment["RELAY_COMMAND_AUDIT_WIDTHS"] ?? "560,1000")
            .split(separator: ",").compactMap { Double($0) }
        let output = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var summary: [String] = []
        for width in widths {
            let probe = AuditProbe(width: CGFloat(width), style: style)
            try probe.start(provider: provider)
            XCTAssertTrue(probe.waitFor(30) { probe.terminalView.providerPromptIsOnScreen == true },
                          "\(provider) never showed its prompt at \(width)")
            settle(1.5)
            for command in commands {
                probe.type("/\(command)")
                settle(0.8)
                probe.send([13])
                probe.waitForQuiet(quiet: 1.5, limit: 8)
                let screen = probe.terminalView.readPromptScreen()
                let prompt = screen.flatMap { AgentPrompt.parse($0, style: style) }
                let promptBack = probe.terminalView.providerPromptIsOnScreen == true
                let reading: String
                switch prompt?.kind {
                case .panel(let panel)?:
                    reading = "panel\t\(panel.title)\trows=\(panel.rows.count) controls=\(panel.controls.count) "
                        + "chooser=\(panel.chooser != nil) field=\(panel.field != nil) "
                        + "actions=\(panel.actions.map(\.title).joined(separator: "|"))"
                case .picker(let picker)?:
                    reading = "picker\t\(picker.title)\trows=\(picker.options.count)"
                case .question(let question)?:
                    reading = "question\t\(question.question)\toptions=\(question.options.count)"
                case .permission?:
                    reading = "permission\t\t"
                case nil:
                    reading = promptBack ? "prompt-back\t\t" : "UNREAD\t\t"
                }
                let cols = probe.terminalView.getTerminal().cols
                summary.append("\(provider)\t\(cols)\t/\(command)\t\(reading)")
                let text = (screen?.rows ?? []).joined(separator: "\n")
                try text.write(to: output.appendingPathComponent("\(provider)-\(cols)-\(command).txt"),
                               atomically: true, encoding: .utf8)
                // Leave it as the person would: Esc until the prompt box is back.
                for _ in 0..<3 where probe.terminalView.providerPromptIsOnScreen != true {
                    probe.send([27])
                    probe.waitForQuiet(quiet: 1.0, limit: 4)
                }
                probe.send([21])
                settle(0.4)
            }
            probe.stop()
            settle(1)
        }
        try summary.joined(separator: "\n").write(to: output.appendingPathComponent("summary-\(provider).tsv"),
                                                   atomically: true, encoding: .utf8)
    }

    /// Reads screens an audit already wrote, without running the CLI again.
    func testReadAuditedScreens() throws {
        guard let directory = ProcessInfo.processInfo.environment["RELAY_COMMAND_AUDIT_READ"] else {
            throw XCTSkip("Set RELAY_COMMAND_AUDIT_READ to read audited screens")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory).filter { $0.hasSuffix(".txt") }.sorted()
        var lines: [String] = []
        for file in files {
            let text = try String(contentsOfFile: (directory as NSString).appendingPathComponent(file), encoding: .utf8)
            let style: RelayPromptLayout.Style = file.hasPrefix("codex") ? .codex : .claude
            let prompt = AgentPrompt.parse(AgentPromptScreen(rows: text.components(separatedBy: "\n")), style: style)
            switch prompt?.kind {
            case .panel(let panel)?:
                lines.append("\(file)\tpanel\t\(panel.title)\trows=\(panel.rows.count) controls=\(panel.controls.map(\.label)) "
                             + "chooser=\(panel.chooser != nil) actions=\(panel.actions.map(\.title).joined(separator: "|"))")
            case .picker(let picker)?: lines.append("\(file)\tpicker\t\(picker.title)\trows=\(picker.options.count)")
            case .question?: lines.append("\(file)\tquestion")
            case .permission?: lines.append("\(file)\tpermission")
            case nil: lines.append("\(file)\tnone")
            }
        }
        try lines.joined(separator: "\n").write(toFile: (directory as NSString).appendingPathComponent("read.tsv"),
                                                atomically: true, encoding: .utf8)
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

private final class AuditProbe: NSObject, TerminalViewDelegate, LocalProcessDelegate {
    let terminalView: RelayTerminalView
    private let window: NSWindow
    private lazy var process = LocalProcess(delegate: self)
    private(set) var lastOutputAt = Date()

    init(width: CGFloat, style: RelayPromptLayout.Style) {
        terminalView = RelayTerminalView(frame: CGRect(x: 0, y: 0, width: width, height: 760))
        terminalView.font = AppTypography.terminalGridFont(size: RelayTerminalView.baseFontSize, weight: .regular)
        terminalView.promptStyle = style
        window = NSWindow(contentRect: terminalView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        terminalView.terminalDelegate = self
        window.contentView = terminalView
        window.orderFront(nil)
    }

    func start(provider: String) throws {
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("RELAY_") && !$0.key.hasPrefix("CLAUDE") && $0.key != "VOICE_COMMAND_CLAIM_FILE"
                && $0.key != "VOICE_COMMAND_STATE_FILE"
        }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        let executable = ("~/.local/bin/" + provider as NSString).expandingTildeInPath
        process.startProcess(executable: executable, args: [],
                             environment: environment.map { "\($0.key)=\($0.value)" },
                             currentDirectory: ("~/dev/relay-runner" as NSString).expandingTildeInPath)
        guard process.running else { throw EmbeddedTerminalProcessError.couldNotStart }
    }

    func stop() {
        process.terminate()
        window.orderOut(nil)
    }

    func type(_ text: String) { send(Array(text.utf8)) }
    func send(_ bytes: [UInt8]) { process.send(data: bytes[...]) }

    func waitFor(_ limit: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(limit)
        while Date() < end {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }

    func waitForQuiet(quiet: TimeInterval, limit: TimeInterval) {
        let end = Date().addingTimeInterval(limit)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        while Date() < end, Date().timeIntervalSince(lastOutputAt) < quiet {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { process.send(data: data) }
    func dataReceived(slice: ArraySlice<UInt8>) {
        lastOutputAt = Date()
        terminalView.feed(byteArray: slice)
        terminalView.providerOutputDidArrive()
    }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {}
    func getWindowSize() -> winsize {
        winsize(ws_row: UInt16(max(1, terminalView.getTerminal().rows)),
                ws_col: UInt16(max(1, terminalView.getTerminal().cols)), ws_xpixel: 0, ws_ypixel: 0)
    }
}
