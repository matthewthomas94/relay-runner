import Foundation
@testable import relay_runner

/// RR-636: provider screens recorded for the prompt parser. The Claude Code
/// screens were recorded from Claude Code 2.1.346 (fullscreen TUI, 100 x 40)
/// in a pseudo-terminal, every call denied, and rendered through SwiftTerm.
/// Only the welcome header's folder and plan were generalised. «» marks
/// cells drawn in inverse video. The Codex screens are Codex's own TUI test
/// snapshots at rust-v0.167.0 (openai/codex
/// 086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a), set in a screen the size of
/// the recorded Claude ones; Codex itself was not run.
enum AgentPromptFixtures {
    /// A recorded screen: rows, the cursor, and the inverse runs «». RR-641
    /// adds bold ⟪⟫, filled-background ⟦⟧ and muted ⟮⟯ runs.
    static func screen(_ text: String, cursor: (col: Int, row: Int)) -> AgentPromptScreen {
        let marks: [(open: Character, close: Character)] = [("«", "»"), ("⟪", "⟫"), ("⟦", "⟧"), ("⟮", "⟯")]
        var rows: [String] = []
        var runs: [[Int: [Range<Int>]]] = Array(repeating: [:], count: marks.count)
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            var row = ""
            var count = 0
            var starts: [Int?] = Array(repeating: nil, count: marks.count)
            for character in line {
                if let kind = marks.firstIndex(where: { $0.open == character }) {
                    starts[kind] = count
                } else if let kind = marks.firstIndex(where: { $0.close == character }) {
                    if let begin = starts[kind], begin < count { runs[kind][index, default: []].append(begin..<count) }
                    starts[kind] = nil
                } else {
                    row.append(character)
                    count += 1
                }
            }
            rows.append(row)
        }
        return AgentPromptScreen(rows: rows, cursor: .init(col: cursor.col, row: cursor.row), inverse: runs[0],
                                 bold: runs[1], filled: runs[2], muted: runs[3])
    }

    /// A Bash command, the first option highlighted.
    static let claudeBash = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          Updated: 69 features, 417 fixes, 209 other changes
          /changelog for details

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the Bash tool to run exactly this command: swift test --filter AgentChatModelTests . Do
          nothing else.

          Running the AgentChatModelTests Swift tests
          ⎿  $ swift test --filter AgentChatModelTests








        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Bash command
         Run the AgentChatModelTests Swift tests

        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         swift test --filter AgentChatModelTests
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and don’t ask again for: swift test *
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
           4. No

         tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
        """#, cursor: (1, 34))

    /// The same prompt after Down three times: No is highlighted.
    static let claudeBashDenyHighlighted = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the Bash tool to run exactly this command: swift test --filter AgentChatModelTests . Do
          nothing else.

          Running the AgentChatModelTests Swift test filter
          ⎿  $ swift test --filter AgentChatModelTests











        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Bash command
         Run the AgentChatModelTests Swift test filter

        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         swift test --filter AgentChatModelTests
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to proceed?
           1. Yes
           2. Yes, and don’t ask again for: swift test *
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
         ❯ 4. No

         tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
        """#, cursor: (1, 37))

    /// Tab on No, then typing: the person is amending No in the terminal.
    static let claudeBashAmending = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the Bash tool to run exactly this command: swift test --filter AgentChatModelTests . Do
          nothing else.

          Running the AgentChatModelTests Swift test filter
          ⎿  $ swift test --filter AgentChatModelTests











        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Bash command
         Run the AgentChatModelTests Swift test filter

        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         swift test --filter AgentChatModelTests
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to proceed?
           1. Yes
           2. Yes, and don’t ask again for: swift test *
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
         ❯ 4. No, Run the view tests instead

         ctrl+x r to report unwanted prompt · esc to cancel
        """#, cursor: (36, 37))

    /// After pressing 4 (No): the provider's prompt box is back.
    static let claudeBashDenied = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the Bash tool to run exactly this command: swift test --filter AgentChatModelTests . Do
          nothing else.

          Did not run 1 call
          ⎿  $ swift test --filter AgentChatModelTests
          ⎿  Interrupted · What should Claude do instead?





















        ────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ 
        ────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · ? for shortcuts
        """#, cursor: (2, 37))

    /// An Edit of README.md.
    static let claudeEdit = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Read README.md, then use the Edit tool to change its first line to '# Relay Runner (edited)'. Do
          nothing else.

          Read 1 file

        ⏺ Update(README.md)



        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Edit file
         README.md

        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         1  <div align="center">
         2
         3 -# Relay Runner
         3 +# Relay Runner (edited)
         4
         5  **Talk to Codex or Claude while a native macOS workspace keeps your sessions, project tickets, a
            nd agent progress in view.**
         6
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to make this edit to README.md?
         ❯ 1. Yes
           2. Yes, and switch to accept edits (auto-approve file edits and common file commands) for this
              session (shift+tab)
           3. No

         tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
        """#, cursor: (1, 34))

    /// A Write that creates notes/todo.txt.
    static let claudeWrite = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the Write tool to create the file notes/todo.txt containing the single line: hello. Do
          nothing else.

        ⏺ Write(notes/todo.txt)












        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Create file
         notes/todo.txt

        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
          1 hello
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to create todo.txt?
         ❯ 1. Yes
           2. Yes, and switch to accept edits (auto-approve file edits and common file commands) for this
              session (shift+tab)
           3. No

         tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
        """#, cursor: (1, 34))

    /// A WebFetch of example.com, asked by the web-fetch agent.
    static let claudeFetch = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the WebFetch tool to fetch https://example.com and tell me its title. Do nothing else.

          Fetch(https://example.com)
          ⎿  Fetching…
             (ctrl+b to run in background)










        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Fetch · from the web-fetch agent                                ctrl+x r to report unwanted prompt
         Claude wants to fetch content from example.com

        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         url: https://example.com/
         │ prompt: What is the exact text inside the <title> element of this page? Reply with the title
         │ text only.
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to allow Claude to fetch this content?
         ❯ 1. Yes
           2. Yes, and don't ask again for example.com
           3. No, and tell Claude what to do differently

         enter to confirm · esc to cancel
        """#, cursor: (1, 35))

    /// An MCP tool call: tickets / create_ticket.
    static let claudeMCPTool = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Call the tickets MCP tool create_ticket with title 'Fix the chat' and priority 'high'. Do nothing
          else.

          Calling tickets…










        ────────────────────────────────────────────────────────────────────────────────────────────────────
         Tool use
         tickets — Create Ticket Tool: (MCP)
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         title: "Fix the chat"
         priority: "high"
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         About the tickets — Create Ticket Tool:
         │ Create a ticket on the board.

         │ This tool: tickets — Create Ticket
         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and don't ask again for this tool in this project
           3. No

         tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
        """#, cursor: (1, 35))

    /// AskUserQuestion with one single-choice question.
    static let claudeQuestion = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion toolto ask me exactly one single-choice question. Header: 'Tests'.
          Question: 'Which suite should I run first?'. Options: 'Chat model' (description:
          'AgentChatModelTests, the fastest'), 'Chat view' (description: 'Renders the chat panel'),
          'Terminal' (description: 'EmbeddedTerminalSessionTests'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Tests

          Which suite should I run first?
          ❯ 1. Chat model
               AgentChatModelTests, the fastest
            2. Chat view
               Renders the chat panel
            3. Terminal
               EmbeddedTerminalSessionTests
            4. Type something else

          ↑/↓ to navigate · enter to select · esc to cancel
        """#, cursor: (2, 31))

    /// The same question after Down: option 2 highlighted.
    static let claudeQuestionSecond = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion toolto ask me exactly one single-choice question. Header: 'Tests'.
          Question: 'Which suite should I run first?'. Options: 'Chat model' (description:
          'AgentChatModelTests, the fastest'), 'Chat view' (description: 'Renders the chat panel'),
          'Terminal' (description: 'EmbeddedTerminalSessionTests'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Tests

          Which suite should I run first?
            1. Chat model
               AgentChatModelTests, the fastest
          ❯ 2. Chat view
               Renders the chat panel
            3. Terminal
               EmbeddedTerminalSessionTests
            4. Type something else

          ↑/↓ to navigate · enter to select · esc to cancel
        """#, cursor: (2, 33))

    /// Up from Type something else: option 3 highlighted.
    static let claudeQuestionThird = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion toolto ask me exactly one single-choice question. Header: 'Tests'.
          Question: 'Which suite should I run first?'. Options: 'Chat model' (description:
          'AgentChatModelTests, the fastest'), 'Chat view' (description: 'Renders the chat panel'),
          'Terminal' (description: 'EmbeddedTerminalSessionTests'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Tests

          Which suite should I run first?
            1. Chat model
               AgentChatModelTests, the fastest
            2. Chat view
               Renders the chat panel
          ❯ 3. Terminal
               EmbeddedTerminalSessionTests
            4. Type something else

          ↑/↓ to navigate · enter to select · esc to cancel
        """#, cursor: (2, 35))

    /// Down to Type something else: typing into it.
    static let claudeQuestionOther = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion toolto ask me exactly one single-choice question. Header: 'Tests'.
          Question: 'Which suite should I run first?'. Options: 'Chat model' (description:
          'AgentChatModelTests, the fastest'), 'Chat view' (description: 'Renders the chat panel'),
          'Terminal' (description: 'EmbeddedTerminalSessionTests'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Tests

          Which suite should I run first?
            1. Chat model
               AgentChatModelTests, the fastest
            2. Chat view
               Renders the chat panel
            3. Terminal
               EmbeddedTerminalSessionTests
          ❯ 4. Type something else

          ↑/↓ to navigate · enter to submit · ctrl+g to edit in VS Code · esc to cancel
        """#, cursor: (7, 37))

    /// After pressing 2: the answer in the transcript, the prompt box back.
    static let claudeQuestionAnswered = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion toolto ask me exactly one single-choice question. Header: 'Tests'.
          Question: 'Which suite should I run first?'. Options: 'Chat model' (description:
          'AgentChatModelTests, the fastest'), 'Chat view' (description: 'Renders the chat panel'),
          'Terminal' (description: 'EmbeddedTerminalSessionTests'). Do nothing else.

        ⏺ Answered Claude's questions:
          ⎿  · Which suite should I run first? → Chat view

        ⏺ The user picked Chat view (renders the chat panel) as the suite to run first. Per your
          instruction, I'm not running anything else, so the tests haven't started.

        ✻ Sautéed for 8s · done 9:29 PM















        ────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ run the Chat view tests
        ────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · ? for shortcuts
        """#, cursor: (2, 37))

    /// AskUserQuestion with one multi-select question.
    static let claudeMultiSelect = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool to ask me exactly one multi-select question (multiSelect true).
          Header: 'Platforms'. Question: 'Which platforms should the card support?'. Options: 'Mac'
          (description: 'The Agents page chat'), 'iPhone' (description: 'Relay Remote'), 'Web'
          (description: 'A browser view'). Do nothing else.













        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Platforms

          Which platforms should the card support?
          ❯ 1. [ ] Mac
                   The Agents page chat
            2. [ ] iPhone
                   Relay Remote
            3. [ ] Web
                   A browser view
            4. [ ] Type something else
               Submit

          ↑/↓ to navigate · space to toggle · esc to cancel
        """#, cursor: (2, 30))

    /// Space, Down, Space: Mac and iPhone ticked, iPhone highlighted.
    static let claudeMultiSelectChecked = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool to ask me exactly one multi-select question (multiSelect true).
          Header: 'Platforms'. Question: 'Which platforms should the card support?'. Options: 'Mac'
          (description: 'The Agents page chat'), 'iPhone' (description: 'Relay Remote'), 'Web'
          (description: 'A browser view'). Do nothing else.













        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Platforms

          Which platforms should the card support?
            1. [✔] Mac
                   The Agents page chat
          ❯ 2. [✔] iPhone
                   Relay Remote
            3. [ ] Web
                   A browser view
            4. [ ] Type something else
               Submit

          ↑/↓ to navigate · space to toggle · esc to cancel
        """#, cursor: (2, 32))

    /// Down to the Submit row.
    static let claudeMultiSelectSubmit = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool to ask me exactly one multi-select question (multiSelect true).
          Header: 'Platforms'. Question: 'Which platforms should the card support?'. Options: 'Mac'
          (description: 'The Agents page chat'), 'iPhone' (description: 'Relay Remote'), 'Web'
          (description: 'A browser view'). Do nothing else.













        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Platforms

          Which platforms should the card support?
            1. [✔] Mac
                   The Agents page chat
            2. [✔] iPhone
                   Relay Remote
            3. [ ] Web
                   A browser view
            4. [ ] Type something else
          ❯    Submit

          ↑/↓ to navigate · enter to confirm · esc to cancel
        """#, cursor: (0, 39))

    /// Mac ticked, then Linux typed into Type something else, which ticks it.
    static let claudeMultiSelectOtherTyped = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool to ask me exactly one multi-select question (multiSelect true).
          Header: 'Platforms'. Question: 'Which platforms should the card support?'. Options: 'Mac'
          (description: 'The Agents page chat'), 'iPhone' (description: 'Relay Remote'), 'Web'
          (description: 'A browser view'). Do nothing else.













        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask · Platforms

          Which platforms should the card support?
            1. [✔] Mac
                   The Agents page chat
            2. [ ] iPhone
                   Relay Remote
            3. [ ] Web
                   A browser view
          ❯ 4. [✔] Linux
               Submit

          ↑/↓ to navigate · enter to confirm · ctrl+g to edit in VS Code · esc to cancel
        """#, cursor: (16, 36))

    /// After Submit: the answer in the transcript.
    static let claudeMultiSelectAnswered = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool to ask me exactly one multi-select question (multiSelect true).
          Header: 'Platforms'. Question: 'Which platforms should the card support?'. Options: 'Mac'
          (description: 'The Agents page chat'), 'iPhone' (description: 'Relay Remote'), 'Web'
          (description: 'A browser view'). Do nothing else.

        ⏺ Answered Claude's questions:
          ⎿  · Which platforms should the card support? → Mac, Linux

        ⏺ You chose Mac and Linux. Linux wasn't one of the offered options, so I'm treating that as a custom
          answer. I haven't done anything else, as you asked.

        ✻ Brewed for 4s · done 9:33 PM















        ────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ Add the Linux option to the card's platform list.
        ────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · ? for shortcuts
        """#, cursor: (2, 37))

    /// AskUserQuestion with two questions: the first tab.
    static let claudeSeveralQuestions = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool ONCE with exactly two questions. Question 1: header 'Scope',
          question 'Which prompts should the chat answer?', single choice, options 'Permissions'
          (description 'Commands and edits') and 'Questions' (description 'AskUserQuestion'). Question 2:
          header 'Keys', question 'Which keys should pick options?', multiSelect true, options 'Digits'
          (description '1 to 3') and 'Arrows' (description 'Up and down'). Do nothing else.















        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask « Scope »  Keys   Submit

          Which prompts should the chat answer?
          ❯ 1. Permissions
               Commands and edits
            2. Questions
               AskUserQuestion
            3. Type something else

          ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel
        """#, cursor: (2, 33))

    /// After pressing 1: the second, multi-select tab with its Next row.
    static let claudeSeveralQuestionsSecond = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool ONCE with exactly two questions. Question 1: header 'Scope',
          question 'Which prompts should the chat answer?', single choice, options 'Permissions'
          (description 'Commands and edits') and 'Questions' (description 'AskUserQuestion'). Question 2:
          header 'Keys', question 'Which keys should pick options?', multiSelect true, options 'Digits'
          (description '1 to 3') and 'Arrows' (description 'Up and down'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask  Scope ✔  « Keys »  Submit

          Which keys should pick options?
          ❯ 1. [ ] Digits
                   1 to 3
            2. [ ] Arrows
                   Up and down
            3. [ ] Type something else
               Next

          ↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel
        """#, cursor: (2, 32))

    /// Space, Down, Space on the second tab: both options ticked.
    static let claudeSeveralQuestionsTicked = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool ONCE with exactly two questions. Question 1: header 'Scope',
          question 'Which prompts should the chat answer?', single choice, options 'Permissions'
          (description 'Commands and edits') and 'Questions' (description 'AskUserQuestion'). Question 2:
          header 'Keys', question 'Which keys should pick options?', multiSelect true, options 'Digits'
          (description '1 to 3') and 'Arrows' (description 'Up and down'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask  Scope ✔  « Keys ✔ »  Submit

          Which keys should pick options?
            1. [✔] Digits
                   1 to 3
          ❯ 2. [✔] Arrows
                   Up and down
            3. [ ] Type something else
               Next

          ↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel
        """#, cursor: (2, 34))

    /// Right arrow from the last question: the submit step.
    static let claudeSeveralQuestionsSubmit = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.

        ❯ Use the AskUserQuestion tool ONCE with exactly two questions. Question 1: header 'Scope',
          question 'Which prompts should the chat answer?', single choice, options 'Permissions'
          (description 'Commands and edits') and 'Questions' (description 'AskUserQuestion'). Question 2:
          header 'Keys', question 'Which keys should pick options?', multiSelect true, options 'Digits'
          (description '1 to 3') and 'Arrows' (description 'Up and down'). Do nothing else.














        ────────────────────────────────────────────────────────────────────────────────────────────────────
          Ask  Scope ✔   Keys ✔  « Submit »

          Scope:  Permissions
          Keys:   Digits, Arrows

          ❯ 1. Submit answers
            2. Cancel

          ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel


        """#, cursor: (2, 34))

    /// /model in a narrow pane: its details and its footer wrap (user, 2026-12-20).
    static let claudeModelPickerNarrow = AgentPromptScreen(rows: [
        "", "  " + String(repeating: "▔", count: 54),
        "  Select model",
        "  Your pick is the default for new sessions. For other",
        "  models, use --model.",
        "",
        "    1.  Default (recommended)  Opus 5.5",
        "  ❯ 2.  Opus 5.5 ✔             For complex work and",
        "                               everyday tasks",
        "    3.  Fable 5.2              For your toughest",
        "                               challenges",
        "    4.  Sonnet 5.5             Most efficient for",
        "                               simpler tasks",
        "    5.  Haiku 5.5              Fastest for quick",
        "                               answers",
        "    ▸   More models",
        "",
        "  ● High effort ←/→ to adjust",
        "",
        "  s to use this session only · enter to save · esc to",
        "  cancel",
    ])

    /// The /model picker: a screen the chat cannot answer.
    static let claudeModelPicker = screen(#"""

         ▐▛███▛█   Claude Code v2.1.346
        ▝▜██████▀  Haiku 5.5
         ▝▝   ▝▝   ~/dev/relay-runner

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal.
             Install Warp (https://warp.dev) to get native notifications when Claude completes tasks or
             needs input.


















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          Select model
          Your pick is the default for new sessions. For other models, use --model.

            1.  Default (recommended)  Opus 5.5 · For complex work and everyday tasks
            2.  Opus 5.5               For complex work and everyday tasks
            3.  Fable 5.2              For your toughest challenges
            4.  Sonnet 5.5             Most efficient for simpler tasks
          ❯ 5.  Haiku 5.5 ✔            Fastest for quick answers
            ▸   More models

          ◐ Medium effort (default) ←/→ to adjust

          ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel
        """#, cursor: (2, 34))

    /// chatwidget/tests/snapshots/…approval_requests__exec_approval_modal_exec.snap: a command with its reason.
    static let codexCommand = screen(#"""


























          Would you like to run the following command?

          Environment: remote

          Reason: this is a test reason such as one that would be produced by the
          model

          $ echo hello world


        › 1. Yes, proceed (y)
          2. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """#, cursor: (0, 39))

    /// chatwidget/snapshots/…approval_modal_exec_no_reason.snap: with the prefix option.
    static let codexCommandPrefix = screen(#"""






























          Would you like to run the following command?

          $ echo hello world


        › 1. Yes, proceed (y)
          2. Yes, and don't ask again for commands that start with `echo hello world` (p)
          3. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """#, cursor: (0, 39))

    /// chatwidget/snapshots/…approval_modal_exec_multiline_prefix_no_execpolicy.snap: a multi-line command.
    static let codexCommandMultiline = screen(#"""





























          Would you like to run the following command?

          $ python - <<'PY'
          print('hello')
          PY


        › 1. Yes, proceed (y)
          2. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """#, cursor: (0, 39))

    /// chatwidget/snapshots/…approval_modal_patch.snap: file edits.
    static let codexPatch = screen(#"""





























          Would you like to make the following edits?

          Description: The model wants to apply changes
          Destination: /tmp/project/README.md


        › 1. Yes, proceed (y)
          2. Yes, and don't ask again for these files (a)
          3. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """#, cursor: (0, 39))

    /// bottom_pane/request_user_input/snapshots/…request_user_input_options.snap: a question, which the chat leaves to the terminal.
    static let codexQuestion = screen(#"""































          Question 1/1 (1 unanswered)
          Choose an option.

          › 1. Option 1           First choice.
            2. Option 2           Second choice.
            3. Option 3           Third choice.
            4. None of the above  Optionally, add details in notes (tab)

          tab to add notes | enter to submit answer | esc to interrupt
        """#, cursor: (0, 39))

}
