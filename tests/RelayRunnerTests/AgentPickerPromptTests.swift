import XCTest
@testable import relay_runner

/// The TUI's other lists, as Claude Code 2.1.347 drew them in a 110-column
/// terminal: the chat shows them as cards (user, 2026-12-15).
final class AgentPickerPromptTests: XCTestCase {
    static let modelScreen = #"""

 ▐▛███▛█   Claude Code v2.1.347
▝▜██████▀  Fable 5.2 · Claude Max
 ▝▝   ▝▝   /Users/me/project · /rc

  ⎿  SessionStart:startup says: ℹ  Warp plugin installed but you're not running in Warp terminal. Install Warp
     (https://warp.dev) to get native notifications when Claude completes tasks or needs input.



















▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Select model
  Your pick is the default for new sessions. For other models, use --model.

    1.  Default (recommended)  Opus 5.5 · For complex work and everyday tasks
    2.  Opus 5.5               For complex work and everyday tasks
  ❯ 3.  Fable 5.2 ✔            For your toughest challenges
    4.  Sonnet 5.5             Most efficient for simpler tasks
    5.  Haiku 5.5              Fastest for quick answers
    ▸   More models

  ◐ Medium effort (default) ←/→ to adjust

  ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel
"""#

    static let configScreen = #"""

  ⎿  Resume cancelled
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Settings  Status   Config   Usage   Stats

  ⌕ Search settings…

  ❯ Auto-compact                                    on
    Auto-compact window                             500k tokens
    Idle compaction                                 on
    Continue automatically at usage limit           on
    Switch models when a message is flagged         Not asked yet ›
    Show tips                                       on
    Reduce motion                                   off
    Show Clawd carrying files                       off
    Thinking mode                                   on
    Prompt suggestions                              on
    Session recap                                   on
    Rewind code (checkpoints)                       on
    Dynamic workflows                               on
    Ultracode keyword trigger                       on
    Dynamic workflow size                           medium (default)
    Artifacts                                       on
    Verbose output                                  off
    Terminal progress bar                           on
    Show turn duration                              on
    Precompute compaction                           on
    Time format                                     auto ›
    Default permission mode                         Manual
    Worktree base ref                               fresh
    Use auto mode during plan                       on
    Respect .gitignore in file picker               on
    Skip the /copy picker                           off
    Copy on select                                  on
    Auto-scroll                                     on
    Open agents view by default                     off
    ← opens agents                                  on
    ↓ 21 more

  ↓ to navigate · ↑ to switch tabs · esc to go back
"""#

    static let trustScreen = #"""

──────────────────────────────────────────────────────────────────────────────────────────────────────────────
 Accessing workspace:

 /Users/me/project

 Quick safety check: Is this a project you created or one you trust? (Like your own code, a well-known open
 source project, or work from your team). If not, take a moment to review what's in this folder first.

 Claude Code'll be able to read, edit, and execute files here.

 Files here can run code and change settings without asking. Security guide

 ❯ No, exit
   Yes, I trust this folder

 enter to confirm · esc to cancel
"""#

    static let idleScreen = #"""

 ▐▛███▛█   Claude Code v2.1.347
▝▜██████▀  Fable 5.2 · Claude Max
 ▝▝   ▝▝   /Users/me/project · /rc

  ⎿  SessionStart:startup says: ℹ  Warp plugin installed but you're not running in Warp terminal. Install Warp
     (https://warp.dev) to get native notifications when Claude completes tasks or needs input.




























                                                                                          ◐ medium · /effort
──────────────────────────────────────────────────────────────────────────────────────────────────────────────
❯ Try "how do I log an error?"
──────────────────────────────────────────────────────────────────────────────────────────────────────────────
  ⏸ manual mode on · ? for shortcuts · ← for agents
"""#

    private func prompt(_ text: String) -> AgentPrompt? {
        AgentPrompt.parse(AgentPromptScreen(text: text), style: .claude)
    }

    func testModelPickerBecomesACard() throws {
        let picker = try XCTUnwrap(prompt(Self.modelScreen)?.picker)
        XCTAssertEqual(picker.title, "Select model")
        XCTAssertEqual(picker.subtitle, "Your pick is the default for new sessions. For other models, use --model.")
        XCTAssertEqual(picker.options.map(\.label),
                       ["Default (recommended)", "Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5", "More models"])
        XCTAssertEqual(picker.options[0].detail, "Opus 5.5 · For complex work and everyday tasks")
        XCTAssertEqual(picker.options.filter(\.current).map(\.label), ["Fable 5.2"])
        XCTAssertEqual(picker.highlighted, 3)
        XCTAssertFalse(picker.searchable)
    }

    func testSettingsListWithItsValuesAndSearch() throws {
        let picker = try XCTUnwrap(prompt(Self.configScreen)?.picker)
        XCTAssertEqual(picker.title, "Settings")
        XCTAssertTrue(picker.searchable)
        XCTAssertEqual(picker.highlighted, 1)
        XCTAssertEqual(picker.options.first?.label, "Auto-compact")
        XCTAssertEqual(picker.options.first?.detail, "on")
        XCTAssertEqual(picker.options.first { $0.label == "Auto-compact window" }?.detail, "500k tokens")
        XCTAssertFalse(picker.options.contains { $0.label.contains("more") }, "the list's scroll hint is not a row")
    }

    func testTheFolderTrustCheckWithItsUnnumberedRows() throws {
        let picker = try XCTUnwrap(prompt(Self.trustScreen)?.picker)
        XCTAssertEqual(picker.title, "Accessing workspace:")
        XCTAssertEqual(picker.options.map(\.label), ["No, exit", "Yes, I trust this folder"])
        XCTAssertEqual(picker.highlighted, 1)
    }

    func testTheInputBoxIsNoPicker() {
        XCTAssertNil(prompt(Self.idleScreen))
    }

    func testPickingMovesTheHighlightThenPressesEnter() throws {
        let model = try XCTUnwrap(prompt(Self.modelScreen))
        let steps = try XCTUnwrap(AgentPromptPlan.steps(.choose(5), for: model))
        XCTAssertEqual(steps, [AgentPromptStep(keys: AgentPromptPlan.down, expect: .highlighted(4)),
                               AgentPromptStep(keys: AgentPromptPlan.down, expect: .highlighted(5)),
                               AgentPromptStep(keys: AgentPromptPlan.enter, expect: .settled)])
        XCTAssertEqual(AgentPromptPlan.steps(.choose(1), for: model)?.first?.keys, AgentPromptPlan.up)
        XCTAssertEqual(AgentPromptPlan.steps(.cancel, for: model), [AgentPromptStep(keys: [27], expect: .settled)])
        XCTAssertNil(AgentPromptPlan.steps(.choose(9), for: model))
        XCTAssertNil(AgentPromptPlan.steps(.other("opus"), for: model), "no search to type into")
        XCTAssertEqual(AgentPromptPlan.steps(.other("auto"), for: try XCTUnwrap(prompt(Self.configScreen))),
                       [AgentPromptStep(keys: Array("auto".utf8), expect: .settled)])
        XCTAssertTrue(AgentPromptPlan.holds(.highlighted(3), on: model, fingerprint: model.fingerprint))
        XCTAssertTrue(AgentPromptPlan.holds(.settled, on: nil, fingerprint: model.fingerprint))
        XCTAssertEqual(AgentPromptRecord.chatAnswer(.choose(2), on: model)?.text, "Select model · Opus 5.5")
    }
}
