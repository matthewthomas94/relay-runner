import Foundation
@testable import relay_runner

/// RR-641: Claude Code 2.1.353's slash-command panels, recorded in a
/// pseudo-terminal 110 columns by 40 rows and read through SwiftTerm as the
/// app reads its own terminal. Home folders, the project folder, the
/// account's email and session ids were generalised. Marks, each pair
/// around the cells drawn that way: «» inverse video, ⟦⟧ a filled
/// background, ⟪⟫ bold, ⟮⟯ muted (dim or grey) text.
enum AgentPanelFixtures {
    private static func screen(_ text: String, cursor: (col: Int, row: Int)) -> AgentPromptScreen {
        AgentPromptFixtures.screen(text, cursor: cursor)
    }

    /// The folder-trust check, before any panel.
    static let trust = screen(#"""

        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
         Trust this folder?

         /Users/me/project

         Files here can run code without asking. Learn more: https://code.claude.com/docs/en/permissions

         ❯ No, exit
           Yes, I trust this folder

         enter to confirm · esc to cancel




























        """#, cursor: (1, 8))

    /// `/mcp`: servers under bold section headers, the first highlighted.
    static let mcp = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪MCP servers⟫
          ⟮23 servers⟯

            ⟪User MCPs⟮⟫ (/Users/me/.claude.json)⟯
          ❯ ✔ figma-remote                    ⟮60 tools⟯
            ✔ relay-actions                   ⟮14 tools⟯
            ✔ relay-app                       ⟮27 tools⟯
            ✔ relay-desktop                   ⟮12 tools⟯
            ✔ relay-orchestrator              ⟮24 tools⟯
            ✔ relay-vision                    ⟮2 tools⟯

            ⟪claude.ai⟫
            ✔ claude.ai Claude Docs           ⟮9 tools⟯
            ✔ claude.ai Gmail                 ⟮31 tools⟯
            ✔ claude.ai Google Calendar       ⟮9 tools⟯
            ✔ claude.ai Google Drive          ⟮15 tools⟯
            ⚠ claude.ai Granola               ⟮needs sign-in⟯
            ⚠ claude.ai Linear                ⟮needs sign-in⟯
            claude.ai Figma⟮ · ◯ hidden — same URL as your server 'figma-remote'⟯
              ⟮To use this connector instead, run ⟪claude mcp remove figma-remote⟯⟫

            ⟪Plugin MCPs⟮⟫ (/plugin to manage)⟯
            ✔ easel                           ⟮1 tool⟯
            ✔ plugin:claude-platform:docs     ⟮4 tools⟯
            ⚠ plugin:design:atlassian         ⟮needs sign-in⟯
            ⟮◯⟯ plugin:design:gmail             ⟮not configured⟯
            ⟮◯⟯ plugin:design:google calendar   ⟮not configured⟯
            ⚠ plugin:design:intercom          ⟮needs sign-in⟯
            ⚠ plugin:design:linear            ⟮needs sign-in⟯
            ⚠ plugin:design:notion            ⟮needs sign-in⟯
            ⚠ plugin:design:slack             ⟮needs sign-in⟯


            ⟮↓ 2 more⟯
          ⟮Learn more: https://code.claude.com/docs/en/mcp⟯

          ⟮↑/↓ to navigate · enter to view · n to close⟯
        """#, cursor: (2, 7))

    /// `/mcp` after Down.
    static let mcpSecond = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪MCP servers⟫
          ⟮23 servers⟯

            ⟪User MCPs⟮⟫ (/Users/me/.claude.json)⟯
            ✔ figma-remote                    ⟮60 tools⟯
          ❯ ✔ relay-actions                   ⟮14 tools⟯
            ✔ relay-app                       ⟮27 tools⟯
            ✔ relay-desktop                   ⟮12 tools⟯
            ✔ relay-orchestrator              ⟮24 tools⟯
            ✔ relay-vision                    ⟮2 tools⟯

            ⟪claude.ai⟫
            ✔ claude.ai Claude Docs           ⟮9 tools⟯
            ✔ claude.ai Gmail                 ⟮31 tools⟯
            ✔ claude.ai Google Calendar       ⟮9 tools⟯
            ✔ claude.ai Google Drive          ⟮15 tools⟯
            ⚠ claude.ai Granola               ⟮needs sign-in⟯
            ⚠ claude.ai Linear                ⟮needs sign-in⟯
            claude.ai Figma⟮ · ◯ hidden — same URL as your server 'figma-remote'⟯
              ⟮To use this connector instead, run ⟪claude mcp remove figma-remote⟯⟫

            ⟪Plugin MCPs⟮⟫ (/plugin to manage)⟯
            ✔ easel                           ⟮1 tool⟯
            ✔ plugin:claude-platform:docs     ⟮4 tools⟯
            ⚠ plugin:design:atlassian         ⟮needs sign-in⟯
            ⟮◯⟯ plugin:design:gmail             ⟮not configured⟯
            ⟮◯⟯ plugin:design:google calendar   ⟮not configured⟯
            ⚠ plugin:design:intercom          ⟮needs sign-in⟯
            ⚠ plugin:design:linear            ⟮needs sign-in⟯
            ⚠ plugin:design:notion            ⟮needs sign-in⟯
            ⚠ plugin:design:slack             ⟮needs sign-in⟯


            ⟮↓ 2 more⟯
          ⟮Learn more: https://code.claude.com/docs/en/mcp⟯

          ⟮↑/↓ to navigate · enter to view · n to close⟯
        """#, cursor: (2, 8))

    /// `/mcp` → Enter: one server's detail and its actions.
    static let mcpServer = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯


















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪relay-actions⟫
          ⟮MCP server⟯

          ⟪Status:⟫           ✔ connected
          ⟪Command:⟫          /Applications/Relay Runner.app/Contents/MacOS/relay-actions-mcp
          ⟪Config location:⟫  /Users/me/.claude.json
          ⟪Capabilities:⟫     14 tools

          ❯ View tools
            Reconnect
            Disable in this project
            Back

          ⟮↑/↓ to navigate · enter to select · n to go back⟯
        """#, cursor: (2, 34))

    /// `/mcp` server detail → Esc: the list again.
    static let mcpBack = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪MCP servers⟫
          ⟮23 servers⟯

            ⟪User MCPs⟮⟫ (/Users/me/.claude.json)⟯
            ✔ figma-remote                    ⟮60 tools⟯
          ❯ ✔ relay-actions                   ⟮14 tools⟯
            ✔ relay-app                       ⟮27 tools⟯
            ✔ relay-desktop                   ⟮12 tools⟯
            ✔ relay-orchestrator              ⟮24 tools⟯
            ✔ relay-vision                    ⟮2 tools⟯

            ⟪claude.ai⟫
            ✔ claude.ai Claude Docs           ⟮9 tools⟯
            ✔ claude.ai Gmail                 ⟮31 tools⟯
            ✔ claude.ai Google Calendar       ⟮9 tools⟯
            ✔ claude.ai Google Drive          ⟮15 tools⟯
            ⚠ claude.ai Granola               ⟮needs sign-in⟯
            ⚠ claude.ai Linear                ⟮needs sign-in⟯
            claude.ai Figma⟮ · ◯ hidden — same URL as your server 'figma-remote'⟯
              ⟮To use this connector instead, run ⟪claude mcp remove figma-remote⟯⟫

            ⟪Plugin MCPs⟮⟫ (/plugin to manage)⟯
            ✔ easel                           ⟮1 tool⟯
            ✔ plugin:claude-platform:docs     ⟮4 tools⟯
            ⚠ plugin:design:atlassian         ⟮needs sign-in⟯
            ⟮◯⟯ plugin:design:gmail             ⟮not configured⟯
            ⟮◯⟯ plugin:design:google calendar   ⟮not configured⟯
            ⚠ plugin:design:intercom          ⟮needs sign-in⟯
            ⚠ plugin:design:linear            ⟮needs sign-in⟯
            ⚠ plugin:design:notion            ⟮needs sign-in⟯
            ⚠ plugin:design:slack             ⟮needs sign-in⟯


            ⟮↓ 2 more⟯
          ⟮Learn more: https://code.claude.com/docs/en/mcp⟯

          ⟮↑/↓ to navigate · enter to view · n to close⟯
        """#, cursor: (2, 8))

    /// `/mcp` list → Esc: the prompt is back.
    static let mcpClosed = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿⟯ ⟮ SessionStart:startup⟯ ⟮says:⟯ ⟮ℹ️ Warp⟯ ⟮plugin⟯ ⟮installed⟯ ⟮but⟯ ⟮you're⟯ ⟮not⟯ ⟮running⟯ ⟮in⟯ ⟮Warp⟯ ⟮terminal.⟯ ⟮Install⟯ ⟮Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯





























        ⟮──────────────────────────────────────────────────────────────────────────────────────────────────────────────⟯
        ❯ 
        ⟮──────────────────────────────────────────────────────────────────────────────────────────────────────────────⟯
          ⟮⏸ manual mode on · ? for shortcuts⟯
        """#, cursor: (2, 37))

    /// `/permissions` as it opens: the Allow tab, the tab bar focused (filled).
    static let permissions = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯














        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Permissions⟫  Recently blocked  ⟪⟦ Allow ⟫⟧  Ask   Deny   Auto mode   Workspace

          Claude Code won't ask before using allowed tools.

          ⟮⌕ type to search⟯

          ⟮❯⟯ Add a new rule…
            mcp__computer-use__app_ax_find
            mcp__computer-use__app_batch
            mcp__computer-use__app_click
            mcp__computer-use__app_drag
            mcp__computer-use__app_focus
            mcp__computer-use__app_key
            mcp__computer-use__app_list_windows
            mcp__computer-use__app_menu
            ⟮↓ 32 more⟯

          ⟮↓ to navigate · ←/→ to switch · / to search · n to close⟯
        """#, cursor: (34, 22))

    /// `/permissions` → Right: the Ask tab.
    static let permissionsAsk = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Permissions⟫  Recently blocked   Allow  ⟪⟦ Ask ⟫⟧  Deny   Auto mode   Workspace

          Claude Code will always ask for confirmation before using these tools.

          ⟮⌕ type to search⟯

          ⟮❯⟯ Add a new rule…

          ⟮↓ to navigate · ←/→ to switch · / to search · n to close⟯
        """#, cursor: (42, 31))

    /// `/permissions` → Down: the list focused, its tab in inverse video.
    static let permissionsList = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯














        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Permissions⟫  Recently blocked  ⟪« Allow ⟫»  Ask   Deny   Auto mode   Workspace

          Claude Code won't ask before using allowed tools.

          ⟮⌕ type to search⟯

          ❯ Add a new rule…
            mcp__computer-use__app_ax_find
            mcp__computer-use__app_batch
            mcp__computer-use__app_click
            mcp__computer-use__app_drag
            mcp__computer-use__app_focus
            mcp__computer-use__app_key
            mcp__computer-use__app_list_windows
            mcp__computer-use__app_menu
            ⟮↓ 32 more⟯

          ⟮↑/↓ to navigate · ←/→ to switch · / to search · enter to select · n to close⟯
        """#, cursor: (2, 28))

    /// `/permissions` → Enter on “Add a new rule…”: a text field.
    static let permissionsAddRule = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Add allow permission rule⟫

          Permission rules are a tool name, optionally followed by a specifier in parentheses.

          Rule
          ⟮>⟯
          ⟮e.g., WebFetch or Bash(ls *)⟯

          ⟮enter to continue⟯
        """#, cursor: (4, 36))

    /// The rule field after typing.
    static let permissionsAddRuleTyped = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Add allow permission rule⟫

          Permission rules are a tool name, optionally followed by a specifier in parentheses.

          Rule
          ⟮>⟯ Bash(npm test)
          ⟮e.g., WebFetch or Bash(ls *)⟯

          ⟮enter to continue⟯
        """#, cursor: (18, 36))

    /// The rule field → Esc: the list again.
    static let permissionsAddRuleCancelled = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯














        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Permissions⟫  Recently blocked  ⟪« Allow ⟫»  Ask   Deny   Auto mode   Workspace

          Claude Code won't ask before using allowed tools.

          ⟮⌕ type to search⟯

          ❯ Add a new rule…
            mcp__computer-use__app_ax_find
            mcp__computer-use__app_batch
            mcp__computer-use__app_click
            mcp__computer-use__app_drag
            mcp__computer-use__app_focus
            mcp__computer-use__app_key
            mcp__computer-use__app_list_windows
            mcp__computer-use__app_menu
            ⟮↓ 32 more⟯

          ⟮↑/↓ to navigate · ←/→ to switch · / to search · enter to select · n to close⟯
        """#, cursor: (2, 28))

    /// `/hooks`: events as bold headers over their hooks.
    static let hooks = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯






        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Hooks⟫
          ⟮6 hooks on 6 events⟯

          ⟮This menu is read-only. To add or change a hook, edit settings.json or ask Claude. Learn more⟯

            ⟪PostToolUse⟮⟫  after tool execution⟯
          ❯ ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-post-tool-use…   ⟮warp@claude-code-warp · command⟯

            ⟪Notification⟮⟫  when notifications are sent⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-notification.…   ⟮warp@claude-code-warp · idle_prompt · command⟯

            ⟪UserPromptSubmit⟮⟫  when the user submits a prompt⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-prompt-submit…   ⟮warp@claude-code-warp · command⟯

            ⟪SessionStart⟮⟫  when a new session is started⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-session-start…   ⟮warp@claude-code-warp · startup · command⟯

            ⟪Stop⟮⟫  right before Claude concludes its response⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-stop.sh          ⟮warp@claude-code-warp · command⟯

            ⟪PermissionRequest⟮⟫  when a permission dialog is displayed⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-permission-re…   ⟮warp@claude-code-warp · command⟯

            All events

          ⟮↑/↓ to navigate · enter to view · n to close⟯
        """#, cursor: (2, 20))

    /// `/hooks` after Down.
    static let hooksSecond = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯






        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Hooks⟫
          ⟮6 hooks on 6 events⟯

          ⟮This menu is read-only. To add or change a hook, edit settings.json or ask Claude. Learn more⟯

            ⟪PostToolUse⟮⟫  after tool execution⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-post-tool-use…   ⟮warp@claude-code-warp · command⟯

            ⟪Notification⟮⟫  when notifications are sent⟯
          ❯ ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-notification.…   ⟮warp@claude-code-warp · idle_prompt · command⟯

            ⟪UserPromptSubmit⟮⟫  when the user submits a prompt⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-prompt-submit…   ⟮warp@claude-code-warp · command⟯

            ⟪SessionStart⟮⟫  when a new session is started⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-session-start…   ⟮warp@claude-code-warp · startup · command⟯

            ⟪Stop⟮⟫  right before Claude concludes its response⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-stop.sh          ⟮warp@claude-code-warp · command⟯

            ⟪PermissionRequest⟮⟫  when a permission dialog is displayed⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-permission-re…   ⟮warp@claude-code-warp · command⟯

            All events

          ⟮↑/↓ to navigate · enter to view · n to close⟯
        """#, cursor: (2, 23))

    /// `/hooks` → Enter: one hook, read-only.
    static let hooksDetail = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯


















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Command hook⟫
          ⟮Notification · idle_prompt⟯

          ⟪Source:⟫  Plugin hooks (~/.claude/plugins/*/hooks/hooks.json)
          ⟪Plugin:⟫  warp@claude-code-warp

          ⟮Command⟯
          ⟮╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌⟯
           ${CLAUDE_PLUGIN_ROOT}/scripts/on-notification.sh
          ⟮╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌⟯

          ⟮This hook comes from the warp@claude-code-warp plugin and stops running when that plugin is off (/plugin).⟯

          ⟮n to go back⟯
        """#, cursor: (0, 39))

    /// `/hooks` detail → Esc: the list again.
    static let hooksBack = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯






        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Hooks⟫
          ⟮6 hooks on 6 events⟯

          ⟮This menu is read-only. To add or change a hook, edit settings.json or ask Claude. Learn more⟯

            ⟪PostToolUse⟮⟫  after tool execution⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-post-tool-use…   ⟮warp@claude-code-warp · command⟯

            ⟪Notification⟮⟫  when notifications are sent⟯
          ❯ ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-notification.…   ⟮warp@claude-code-warp · idle_prompt · command⟯

            ⟪UserPromptSubmit⟮⟫  when the user submits a prompt⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-prompt-submit…   ⟮warp@claude-code-warp · command⟯

            ⟪SessionStart⟮⟫  when a new session is started⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-session-start…   ⟮warp@claude-code-warp · startup · command⟯

            ⟪Stop⟮⟫  right before Claude concludes its response⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-stop.sh          ⟮warp@claude-code-warp · command⟯

            ⟪PermissionRequest⟮⟫  when a permission dialog is displayed⟯
            ⟮[Plugin]⟯ ${CLAUDE_PLUGIN_ROOT}/scripts/on-permission-re…   ⟮warp@claude-code-warp · command⟯

            All events

          ⟮↑/↓ to navigate · enter to view · n to close⟯
        """#, cursor: (2, 23))

    /// `/effort`: a slider over five levels.
    static let effort = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Effort⟫

                                Faster                             Smarter
                                ⟮──────────⟯⟪▲⟮⟫───────────────────────────────⟯      ⟪Ultracode⟫  ⟮off⟯
                                ⟮low⟯     ⟪medium⟫     ⟮high⟯     ⟮xhigh⟯      ⟮max⟯      ⟮tab to toggle⟯


          ⟮←/→ to adjust · s to use this session only · enter to save · n to cancel⟯
        """#, cursor: (0, 39))

    /// `/effort` → Right.
    static let effortHigh = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Effort⟫

                                Faster                             Smarter
                                ⟮────────────────────⟯⟪▲⟮⟫─────────────────────⟯      ⟪Ultracode⟫  ⟮off⟯
                                ⟮low⟯     ⟮medium⟯     ⟪high⟫     ⟮xhigh⟯      ⟮max⟯      ⟮tab to toggle⟯


          ⟮←/→ to adjust · s to use this session only · enter to save · n to cancel⟯
        """#, cursor: (0, 39))

    /// `/effort` → Esc: cancelled, the prompt is back.
    static let effortCancelled = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿⟯ ⟮ SessionStart:startup⟯ ⟮says:⟯ ⟮ℹ️ Warp⟯ ⟮plugin⟯ ⟮installed⟯ ⟮but⟯ ⟮you're⟯ ⟮not⟯ ⟮running⟯ ⟮in⟯ ⟮Warp⟯ ⟮terminal.⟯ ⟮Install⟯ ⟮Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯

        ⟮⟦❯⟯ /effort                                                                                                     ⟧
        ⟮  ⎿  ⟯Cancelled


























        ⟮──────────────────────────────────────────────────────────────────────────────────────────────────────────────⟯
        ❯ 
        ⟮──────────────────────────────────────────────────────────────────────────────────────────────────────────────⟯
          ⟮⏸ manual mode on · ? for shortcuts⟯
        """#, cursor: (2, 37))

    /// `/resume`: sessions with a muted detail line each.
    static let resume = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯




        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Resume session⟫

          ⟮⌕ type to search⟯
            ⟮project⟯

          ❯ Ok reply
            ⟮7 minutes ago · master · 468.3KB⟯

            Status line setup
            ⟮7 minutes ago · master · 476.5KB⟯

            /plugin
            ⟮9 minutes ago · master · 6.1KB⟯

            /theme
            ⟮9 minutes ago · master · 6.1KB⟯

            /output-style
            ⟮9 minutes ago · master · 6.5KB⟯

            /agents
            ⟮9 minutes ago · master · 6.4KB⟯

            /effort
            ⟮11 minutes ago · master · 6.8KB⟯

          ⟮space to preview · enter to resume · ctrl+a to show all projects · ctrl+b to only show current branch · ⟯
          ⟮ctrl+r to rename · ctrl+e to archive · esc to close⟯
        """#, cursor: (2, 17))

    /// `/resume` after typing “eff” into its search.
    static let resumeSearch = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Resume session⟫

          ⌕ eff

          ⟮❯⟯ /effort
            ⟮11 minutes ago · master · 6.8KB⟯

          ⟮↓ to navigate · esc to clear⟯
        """#, cursor: (7, 34))

    /// `/resume` search → Esc.
    static let resumeCleared = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯






        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Resume session⟫

          ⌕ ⟮type to search⟯

            Ok reply
            ⟮7 minutes ago · master · 468.3KB⟯

            Status line setup
            ⟮7 minutes ago · master · 476.5KB⟯

            /plugin
            ⟮9 minutes ago · master · 6.1KB⟯

            /theme
            ⟮9 minutes ago · master · 6.1KB⟯

            /output-style
            ⟮9 minutes ago · master · 6.5KB⟯

            /agents
            ⟮9 minutes ago · master · 6.4KB⟯

          ⟮❯⟯ /effort
            ⟮11 minutes ago · master · 6.8KB⟯

          ⟮↓ to navigate · esc to go back⟯
        """#, cursor: (4, 16))

    /// `/plugin`: the Discover tab, checkbox rows with descriptions.
    static let plugin = screen(#"""

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Plugins⟫ ⟪« Discover ⟫»  Installed   Built-in   Marketplaces   Errors   Stats

          ⟮⌕ Search plugins…⟯

           ⟪All 6034⟮⟫ · Anthropic Directory 5954 · claude-plugins-official 312  (ctrl+s to filter by marketplace)⟯

          ❯ [ ] frontend-design                                      ⟮Anthropic Directory · 1.3M installs⟯
                ⟮Frontend design skill for UI/UX implementation⟯
            [ ] Superpowers                                          ⟮Anthropic Directory · 1.2M installs⟯
                ⟮Core skills library for Claude Code: TDD, debugging, collaboration patterns, and proven techniqu…⟯
            [ ] code-review                                          ⟮Anthropic Directory · 483.2K installs⟯
                ⟮Automated code review for pull requests using multiple specialized agents with confidence-based …⟯
            [ ] context7                                             ⟮Anthropic Directory · 445.8K installs⟯
                ⟮Upstash Context7 MCP server for up-to-date documentation lookup. Connects to Context7's hosted r…⟯
            [ ] skill-creator                                        ⟮Anthropic Directory · 433.8K installs⟯
                ⟮Create new skills, improve existing skills, and measure skill performance. Use when users want t…⟯
            [ ] code-simplifier                                      ⟮Anthropic Directory · 374.2K installs⟯
                ⟮Agent that simplifies and refines code for clarity, consistency, and maintainability while prese…⟯
            [ ] playwright                                           ⟮Anthropic Directory · 368.9K installs⟯
                ⟮Browser automation and end-to-end testing MCP server by Microsoft. Enables Claude to interact wi…⟯
            [ ] github                                               ⟮Anthropic Directory · 347.7K installs⟯
                ⟮Official GitHub MCP server for repository management. Create issues, manage pull requests, revie…⟯
            [ ] Vercel                                               ⟮Anthropic Directory · 339.3K installs⟯
                ⟮Build and deploy web apps and agents⟯
            [ ] claude-md-management                                 ⟮Anthropic Directory · 316.9K installs⟯
                ⟮Tools to maintain and improve CLAUDE.md files - audit quality, capture session learnings, and ke…⟯
            [ ] Security Guidance                                    ⟮Anthropic Directory · 276.4K installs⟯
                ⟮Security review for Claude-generated code. Pattern-based warnings on edits, LLM-powered diff rev…⟯
            [ ] feature-dev                                          ⟮Anthropic Directory · 271.5K installs⟯
                ⟮Comprehensive feature development workflow with specialized agents for codebase exploration, arc…⟯
            [ ] typescript-lsp                                       ⟮claude-plugins-official · 239.1K installs⟯
                ⟮TypeScript/JavaScript language server for enhanced code intelligence⟯

            ⟮↓ 6021 more⟯

          ⟮↑/↓ to navigate · ←/→ to switch · space to toggle · / to search · enter to select · n to close⟯
        """#, cursor: (2, 10))

    /// `/plugin` after Down.
    static let pluginSecond = screen(#"""

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Plugins⟫ ⟪« Discover ⟫»  Installed   Built-in   Marketplaces   Errors   Stats

          ⟮⌕ Search plugins…⟯

           ⟪All 6034⟮⟫ · Anthropic Directory 5954 · claude-plugins-official 312  (ctrl+s to filter by marketplace)⟯

            [ ] frontend-design                                      ⟮Anthropic Directory · 1.3M installs⟯
                ⟮Frontend design skill for UI/UX implementation⟯
          ❯ [ ] Superpowers                                          ⟮Anthropic Directory · 1.2M installs⟯
                ⟮Core skills library for Claude Code: TDD, debugging, collaboration patterns, and proven techniqu…⟯
            [ ] code-review                                          ⟮Anthropic Directory · 483.2K installs⟯
                ⟮Automated code review for pull requests using multiple specialized agents with confidence-based …⟯
            [ ] context7                                             ⟮Anthropic Directory · 445.8K installs⟯
                ⟮Upstash Context7 MCP server for up-to-date documentation lookup. Connects to Context7's hosted r…⟯
            [ ] skill-creator                                        ⟮Anthropic Directory · 433.8K installs⟯
                ⟮Create new skills, improve existing skills, and measure skill performance. Use when users want t…⟯
            [ ] code-simplifier                                      ⟮Anthropic Directory · 374.2K installs⟯
                ⟮Agent that simplifies and refines code for clarity, consistency, and maintainability while prese…⟯
            [ ] playwright                                           ⟮Anthropic Directory · 368.9K installs⟯
                ⟮Browser automation and end-to-end testing MCP server by Microsoft. Enables Claude to interact wi…⟯
            [ ] github                                               ⟮Anthropic Directory · 347.7K installs⟯
                ⟮Official GitHub MCP server for repository management. Create issues, manage pull requests, revie…⟯
            [ ] Vercel                                               ⟮Anthropic Directory · 339.3K installs⟯
                ⟮Build and deploy web apps and agents⟯
            [ ] claude-md-management                                 ⟮Anthropic Directory · 316.9K installs⟯
                ⟮Tools to maintain and improve CLAUDE.md files - audit quality, capture session learnings, and ke…⟯
            [ ] Security Guidance                                    ⟮Anthropic Directory · 276.4K installs⟯
                ⟮Security review for Claude-generated code. Pattern-based warnings on edits, LLM-powered diff rev…⟯
            [ ] feature-dev                                          ⟮Anthropic Directory · 271.5K installs⟯
                ⟮Comprehensive feature development workflow with specialized agents for codebase exploration, arc…⟯
            [ ] typescript-lsp                                       ⟮claude-plugins-official · 239.1K installs⟯
                ⟮TypeScript/JavaScript language server for enhanced code intelligence⟯

            ⟮↓ 6021 more⟯

          ⟮↑/↓ to navigate · ←/→ to switch · space to toggle · / to search · enter to select · n to close⟯
        """#, cursor: (2, 12))

    /// `/plugin` → Enter: one plugin and its install choices.
    static let pluginDetail = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯



        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Plugins⟫ ⟪« Discover ⟫»  Installed   Built-in   Marketplaces   Errors   Stats

          ⟪Superpowers⟫

          ⟪Marketplace:⟫  Anthropic Directory
                        Also listed in claude-plugins-official
          ⟪Version:⟫      7.1.0
          ⟮Repository: obra/superpowers⟯
          ⟮Installs exactly commit 522986d, the commit the Anthropic Directory lists⟯

          Core skills library for Claude Code: TDD, debugging, collaboration patterns, and proven techniques

          ⟪Will install:⟫
          ⟮Component summary not available for remote plugin⟯

          ⚠ Plugins can run code on your computer, with access to your files and shell.⟮ Make sure you trust a plugin⟯
            ⟮before installing, updating, or using it. Anthropic does not control what MCP servers, files, or other ⟯
            ⟮software are included in plugins and cannot verify that they will work as intended or that they won't ⟯
            ⟮change. See each plugin's homepage for more information.⟯

          ⟮Installs superpowers@anthropic-plugin-directory⟯
          ❯ Install for you (user scope)
            Install for all collaborators on this repository (project scope)
            Install for you, in this repo only (local scope)
            Open homepage
            View repository
            Not now

          ⟮↑/↓ to navigate · ←/→ to switch · enter to select · n to go back⟯
        """#, cursor: (2, 32))

    /// `/memory`: a muted marker on the auto-memory row, the list's own below it.
    static let memory = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯



















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Memory⟫

          ⟮❯⟯ Auto-memory  on
            ⟮for every project on this computer that has no setting of its own⟯

          ❯ User instructions      ⟮Saved in ~/.claude/CLAUDE.md⟯
            Project instructions   ⟮Checked in at ./CLAUDE.md⟯
            Open auto-memory folder
            Turn on cloud memory for local sessions

          ⟮Learn more: https://code.claude.com/docs/en/memory⟯

          ⟮↑/↓ to navigate · enter to select · n to close⟯
        """#, cursor: (2, 32))

    /// `/memory` after Down.
    static let memorySecond = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯



















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Memory⟫

          ⟮❯⟯ Auto-memory  on
            ⟮for every project on this computer that has no setting of its own⟯

            User instructions      ⟮Saved in ~/.claude/CLAUDE.md⟯
          ❯ Project instructions   ⟮Checked in at ./CLAUDE.md⟯
            Open auto-memory folder
            Turn on cloud memory for local sessions

          ⟮Learn more: https://code.claude.com/docs/en/memory⟯

          ⟮↑/↓ to navigate · enter to select · n to close⟯
        """#, cursor: (2, 33))

    /// `/theme`: the current theme ticked, and a preview.
    static let theme = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿⟯ ⟮ SessionStart:startup⟯ ⟮says:⟯ ⟮ℹ️ Warp⟯ ⟮plugin⟯ ⟮installed⟯ ⟮but⟯ ⟮you're⟯ ⟮not⟯ ⟮running⟯ ⟮in⟯ ⟮Warp⟯ ⟮terminal.⟯ ⟮Install⟯ ⟮Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯











        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Theme⟫
          ⟮Choose the text style that looks best with your terminal⟯

              Auto (match terminal)
          ❯ ✔ Dark mode
              Light mode
              Dark mode (colorblind-friendly)
              Light mode (colorblind-friendly)
              Dark mode (ANSI colors only)
              Light mode (ANSI colors only)
              New custom theme…

          ⟮╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌⟯
          ⟮ 1 ⟯ function greet() {
          ⟦ 2 -  console.log("Hello, World!");                                                                       ⟧
          ⟦ 2 +  console.log("Hello, Claude!");                                                                      ⟧
          ⟮ 3 ⟯ }
          ⟮╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌⟯
          ⟮ Syntax theme: Monokai Extended (ctrl+t to disable)⟯

          ⟮↑/↓ to navigate · enter to select · n to cancel⟯
        """#, cursor: (2, 23))

    /// `/theme` after Down.
    static let themeSecond = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿⟯ ⟮ SessionStart:startup⟯ ⟮says:⟯ ⟮ℹ️ Warp⟯ ⟮plugin⟯ ⟮installed⟯ ⟮but⟯ ⟮you're⟯ ⟮not⟯ ⟮running⟯ ⟮in⟯ ⟮Warp⟯ ⟮terminal.⟯ ⟮Install⟯ ⟮Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯











        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Theme⟫
          ⟮Choose the text style that looks best with your terminal⟯

              Auto (match terminal)
            ✔ Dark mode
          ❯   Light mode
              Dark mode (colorblind-friendly)
              Light mode (colorblind-friendly)
              Dark mode (ANSI colors only)
              Light mode (ANSI colors only)
              New custom theme…

          ⟮╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌⟯
          ⟮ 1 ⟯ function greet() {
          ⟦ 2 -  console.log("Hello, World!");                                                                       ⟧
          ⟦ 2 +  console.log("Hello, Claude!");                                                                      ⟧
          ⟮ 3 ⟯ }
          ⟮╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌⟯
          ⟮ Syntax theme: GitHub (ctrl+t to disable)⟯

          ⟮↑/↓ to navigate · enter to select · n to cancel⟯
        """#, cursor: (2, 24))

    /// `/status`: the Settings panel's Status tab, read-only.
    static let status = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Settings⟫ ⟪⟦ Status ⟫⟧  Config   Usage   Stats

          ⟮Version:⟯           2.1.353
          ⟮Session name:⟯      ⟮/rename to add a name⟯
          ⟮Session ID:⟯        00000000-0000-0000-0000-000000000000
          ⟮Session kind:⟯      interactive
          ⟮Peer address:⟯      uds:/tmp/cc-socks/12345.sock
          ⟮cwd:⟯               /Users/me/project
          ⟮Login method:⟯      Claude Max account
          ⟮Organization:⟯      me@example.com's Organization
          ⟮Email:⟯             me@example.com
          ⟮Cloud sessions:⟯    GitHub connected
          ⟮ ⟯
          ⟮Model:⟯             fable (claude-fable-5-2)
          ⟮MCP servers:⟯       13 connected, 7 need auth, ⟮1 disabled⟯, 2 failed ⟮· /mcp⟯
          ⟮Setting sources:⟯   User settings
          ⟮Auto mode server:⟯  Disabled

          ⟪System diagnostics⟫
          ⚠ plugin:design:intercom needs sign-in · /mcp
          ⚠ plugin:design:notion needs sign-in · /mcp
          ⚠ plugin:design:atlassian needs sign-in · /mcp
          ⚠ plugin:design:linear needs sign-in · /mcp
          ⚠ plugin:design:slack needs sign-in · /mcp
          ⚠ Native installation exists but ~/.local/bin is not in your PATH. Run:
            ⟮echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc⟯
          ⚠ Keybindings: Unknown action "app:toggleTeammatePreview" for "ctrl+shift+o" in Global — this binding is
            ignored · Valid "app:" actions: app:interrupt, app:exit, app:toggleTodos, app:toggleTranscript,
            app:toggleBrief, app:toggleReplTab, app:toggleDiffNoiseFilter, app:diffFileListUp,…
          ⚠ Keybindings: Unknown action "confirm:toggleExplanation" for "ctrl+e" in Confirmation — this binding is
            ignored · Valid "confirm:" actions: confirm:yes, confirm:no, confirm:previous, confirm:next,
            confirm:nextField, confirm:previousField, confirm:cycleMode, confirm:toggle

          ⟮←/→ to switch · esc to close⟯



        """#, cursor: (12, 3))

    /// `/status` → Right: the Config tab.
    static let statusConfig = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Settings⟫  Status  ⟪⟦ Config ⟫⟧  Usage   Stats

          ⟮⌕ Search settings…⟯

          ⟮❯⟯ Auto-compact                                    ⟮on⟯
            ⟮Auto-compact window⟯                             ⟮500k tokens⟯
            Idle compaction                                 ⟮on⟯
            Continue automatically at usage limit           ⟮on⟯
            Switch models when a message is flagged         ⟮Not asked yet ›⟯
            Show tips                                       ⟮on⟯
            Reduce motion                                   ⟮off⟯
            Show Clawd carrying files                       ⟮off⟯
            ⟮Thinking mode⟯                                   ⟮on⟯
            Prompt suggestions                              ⟮on⟯
            Session recap                                   ⟮on⟯
            Rewind code (checkpoints)                       ⟮on⟯
            Dynamic workflows                               ⟮on⟯
            Ultracode keyword trigger                       ⟮on⟯
            Dynamic workflow size                           ⟮medium (default)⟯
            Artifacts                                       ⟮on⟯
            Verbose output                                  ⟮off⟯
            Terminal progress bar                           ⟮on⟯
            Show turn duration                              ⟮on⟯
            Precompute compaction                           ⟮on⟯
            Time format                                     ⟮auto ›⟯
            Default permission mode                         ⟮Manual⟯
            Worktree base ref                               ⟮fresh⟯
            Use auto mode during plan                       ⟮on⟯
            Respect .gitignore in file picker               ⟮on⟯
            Skip the /copy picker                           ⟮off⟯
            Copy on select                                  ⟮on⟯
            Auto-scroll                                     ⟮on⟯
            Open agents view by default                     ⟮off⟯
            ← opens agents                                  ⟮on⟯
            ⟮↓ 22 more⟯

          ⟮↓ to navigate · ←/→ to switch · esc to close⟯
        """#, cursor: (21, 3))

    /// `/status` → Right twice: the Usage tab.
    static let statusUsage = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Settings⟫  Status   Config  ⟪⟦ Usage ⟫⟧  Stats

          ⟪Current session⟫
          ⟦███┃███████                                       ⟧ 22% used
          ⟮Resets 3:30pm (UTC) · 22m of 5h⟯

          ⟪Current week (all models)⟫
          ⟦███▌                 ┃                            ⟧ 7% used
          ⟮Resets Dec 23 at 12pm (UTC) · day 3 of 7⟯

          ⟪Current week (Fable)⟫
          ⟦▌                    ┃                            ⟧ 1% used
          ⟮Resets Dec 23 at 12pm (UTC)⟯

          ⟪What's contributing to your usage?⟫
          ⟮Approximate · sessions on this computer only⟯

          ✽ Scanning local sessions…

          ⟪Usage credits⟫
          ⟮Usage credits are off · /usage-credits to turn them on⟯

          ⟪Session⟫
          ⟪Estimated cost:⟫         $0.0000
          ⟪Total duration (API):⟫   0s
          ⟪Total duration (wall):⟫  14s
          ⟪Total code changes:⟫     0 lines added, 0 lines removed
          ⟪Usage:⟫                  0 input, 0 output, 0 cache read, 0 cache write

          ⟮←/→ to switch · n to close⟯







        """#, cursor: (30, 3))

    /// `/status` → Right three times: the Stats tab.
    static let statusStats = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Settings⟫  Status   Config   Usage  ⟪⟦ Stats ⟫⟧

          · Loading your Claude Code stats…

          ⟮←/→ to switch⟯ ⟮·⟯ ⟮n to close⟯
































        """#, cursor: (38, 3))

    /// `/usage`: the Settings panel's Usage tab.
    static let usage = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Settings⟫  Status   Config  ⟪⟦ Usage ⟫⟧  Stats

          ⟪Current⟫ ⟪session⟫
          ⟦███┃███████                                       ⟧ 22% used
          ⟮Resets 3:30pm (UTC) · 22m of 5h⟯

          ⟪Current week (all models)⟫
          ⟦███▌                 ┃                            ⟧ 7% used
          ⟮Resets Dec 23 at 12pm (UTC) · day 3 of 7⟯

          ⟪Current week (Fable)⟫
          ⟦▌                    ┃                            ⟧ 1% used
          ⟮Resets Dec 23 at 12pm (UTC)⟯

          ⟪What's contributing to your usage?⟫
          ⟮Approximate · sessions on this computer only⟯

          ✻ Scanning local sessions…

          ⟪Usage credits⟫
          ⟮Usage credits are off · /usage-credits to turn them on⟯

          ⟪Session⟫
          ⟪Estimated cost:⟫         $0.0000
          ⟪Total duration (API):⟫   0s
          ⟪Total duration (wall):⟫  10s
          ⟪Total code changes:⟫     0 lines added, 0 lines removed
          ⟪Usage:⟫                  0 input, 0 output, 0 cache read, 0 cache write

          ⟮←/→ to switch · n to close⟯







        """#, cursor: (30, 3))

    /// `/help`: the General tab.
    static let help = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Help⟫ ⟪⟦ General ⟫⟧  Commands   Custom commands

          Claude understands your codebase, makes edits with your permission, and runs commands — right from your
          terminal.

          ⟪Shortcuts⟫
          ! for shell mode        esc twice to clear input           ctrl+shift+- to undo
          / for commands          shift+tab to cycle modes           ctrl+z to suspend
          @ for file paths        shift+↑/↓ to change effort         ctrl+v to paste images
          /btw for side question  ctrl+o to see full transcript      opt+p to switch model
          shift+← to select text  ctrl+t to toggle tasks             ctrl+s to stash prompt
          ctrl+] to open the      \ then enter to add a line         ctrl+g to edit in $EDITOR
          link at the cursor                                         /keybindings to customize

          For more help: https://code.claude.com/docs/en/overview

          ⟮←/→ to switch · esc to close⟯
        """#, cursor: (8, 23))

    /// `/help` → Right: the Commands tab, a searchable list.
    static let helpCommands = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Help⟫  General  ⟪⟦ Commands ⟫⟧  Custom commands

          ⟮⌕⟯ ⟮type⟯ ⟮to⟯ ⟮search⟯

          ⟮❯⟯ /access                     ⟮View the verification programs your account is in⟯
            /add-dir                    ⟮Add a working directory⟯
            /advisor                    ⟮Let Claude consult a stronger model at key moments⟯
            /artifacts                  ⟮Browse your published and shared artifacts⟯
            /auto-mode-setup            ⟮Teach auto mode about your environment⟯
            /autocompact                ⟮Set how full the context gets before auto-summarizing⟯
            /autofix-pr                 ⟮Monitor and autofix any issues with the current PR⟯
            /background                 ⟮Send this session to the background and free the terminal⟯
            /batch                      ⟮Plan a large change; background agents each open a PR⟯
            /branch                     ⟮Create a branch of the current conversation at this point⟯
            /btw                        ⟮Ask a side question without interrupting Claude⟯
            /buddy                      ⟮See your buddies and pick one to sit by the prompt⟯
            /bug                        ⟮Report a bug or share your session⟯
            /cd                         ⟮Move this session to a new working directory⟯
            /chrome                     ⟮Open Claude in Chrome settings⟯
            /claude-api                 ⟮Build and debug apps that use the Claude API⟯
            /claude-approvals           ⟮Edit, explain, or tune a Claude Approvals policy file or classifier⟯
            /clear                      ⟮Start a new session with empty context; loops carry over, and the old on…⟯
            /code-review                ⟮Review the current diff or a PR for bugs⟯
            /color                      ⟮Set the prompt bar color for this session⟯
            /compact                    ⟮Free up context by summarizing the conversation so far⟯
            /computer-use               ⟮Let Claude work in the apps on your Mac⟯
            /config                     ⟮Open settings⟯
            /context                    ⟮Show what fills the context⟯
            /copy                       ⟮Copy the last response to clipboard (/copy 2 for the one before)⟯
            /dataviz                    ⟮Chart and dashboard design guidance⟯
            /debug                      ⟮Turn on debug logging and investigate problems⟯
            /deep-research              ⟮Deep research harness — fan-out web searches, fetch sources, adversarial…⟯
            ⟮↓ 87 more⟯

          For more help: https://code.claude.com/docs/en/overview

          ⟮↓ to navigate · ←/→ to switch · esc to close⟯
        """#, cursor: (18, 3))

    /// `/privacy-settings`: two choices, the current one ticked.
    static let privacy = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯






















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Data privacy⟫

          Review and manage your privacy settings at https://claude.ai/settings/data-privacy-controls

          Allow the use of your chats and coding sessions to train and improve Anthropic AI models.

          ❯ Help improve our AI models: ON ✔
            Help improve our AI models: OFF

          ⟮enter to confirm · n to cancel⟯
        """#, cursor: (2, 36))

    /// `/privacy-settings` after Down.
    static let privacySecond = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯






















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Data privacy⟫

          Review and manage your privacy settings at https://claude.ai/settings/data-privacy-controls

          Allow the use of your chats and coding sessions to train and improve Anthropic AI models.

            Help improve our AI models: ON ✔
          ❯ Help improve our AI models: OFF

          ⟮enter to confirm · n to cancel⟯
        """#, cursor: (2, 37))

    /// `/rewind` after one message: the message, its muted note, and “(current)”.
    static let rewind = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯

        ⟮⟦❯ Reply with only the word OK.⟯                                                                                ⟧

        ⟮⏺⟯ OK

        ⟮✻⟯ ⟮Worked for 4s · done 10:52 AM⟯














        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Rewind⟫

          Restore the code and/or conversation to the point before…

            Reply with only the word OK.
            ⟮No code changes⟯

          ❯ (current)



          ⟮↑/↓ to navigate · enter to continue · n to cancel⟯
        """#, cursor: (2, 35))

    /// `/rewind` after Up.
    static let rewindUp = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯

        ⟮⟦❯ Reply with only the word OK.⟯                                                                                ⟧

        ⟮⏺⟯ OK

        ⟮✻⟯ ⟮Worked for 4s · done 10:52 AM⟯














        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Rewind⟫

          Restore the code and/or conversation to the point before…

          ❯ Reply with only the word OK.
            ⟮No code changes⟯

            (current)



          ⟮↑/↓ to navigate · enter to continue · n to cancel⟯
        """#, cursor: (2, 32))

    /// `/tasks`: no background work.
    static let tasks = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯

























        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Background⟫

          ⟮No tasks currently running⟯

          ❯ Earlier in this session (0)

          ⟮n to close⟯
        """#, cursor: (2, 37))

    /// `/skills`: a searchable list.
    static let skills = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Skills⟫
          ⟮87 skills⟯

          ⟮⌕ Search skills…⟯

          ❯ ✔ android-widget-builder             ⟮claude.ai sync · ~260 tokens⟯
            ✔ anthropic-skills:computer-use      ⟮claude.ai sync · ~320 tokens⟯
            ✔ anthropic-skills:deep-research     ⟮claude.ai sync · ~200 tokens⟯
            ✔ built-in-browser                   ⟮claude.ai sync · ~280 tokens⟯
            ✔ chrome-browser                     ⟮claude.ai sync · ~260 tokens⟯
            ✔ design:accessibility-review        ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:design-critique             ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:design-handoff              ⟮locked by plugin · claude.ai sync · ~90 tokens⟯
            ✔ design:design-system               ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:research-synthesis          ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:user-research               ⟮locked by plugin · claude.ai sync · ~90 tokens⟯
            ✔ design:ux-copy                     ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ docs                               ⟮claude.ai sync · ~340 tokens⟯
            ✔ docx                               ⟮claude.ai sync · ~320 tokens⟯
            ✔ google-workspace                   ⟮claude.ai sync · ~330 tokens⟯
            ✔ import-memory                      ⟮claude.ai sync · ~60 tokens⟯
            ✔ iphone-widget-builder              ⟮claude.ai sync · ~280 tokens⟯
            ✔ morning                            ⟮claude.ai sync · ~120 tokens⟯
            ✔ pdf                                ⟮claude.ai sync · ~150 tokens⟯
            ✔ pptx                               ⟮claude.ai sync · ~330 tokens⟯
            ✔ skill-creator                      ⟮claude.ai sync · ~120 tokens⟯
            ✔ xlsx                               ⟮claude.ai sync · ~320 tokens⟯
            ✔ animate                            ⟮user · ~160 tokens⟯
            ✔ animate-expo                       ⟮user · ~180 tokens⟯
            ✔ animation-performance              ⟮user · ~190 tokens⟯
            ⟮↓ 62 more⟯

          ⟮Plugin skills are managed via /plugin⟯

          ⟮/computer-use and /deep-research are taken by other commands, so they don't run your claude.ai skills.⟯

          ⟮↑/↓ to navigate · space to change · / to search · t to sort · esc to close⟯
        """#, cursor: (2, 8))

    /// `/skills` after Down.
    static let skillsSecond = screen(#"""
        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Skills⟫
          ⟮87 skills⟯

          ⟮⌕ Search skills…⟯

            ✔ android-widget-builder             ⟮claude.ai sync · ~260 tokens⟯
          ❯ ✔ anthropic-skills:computer-use      ⟮claude.ai sync · ~320 tokens⟯
            ✔ anthropic-skills:deep-research     ⟮claude.ai sync · ~200 tokens⟯
            ✔ built-in-browser                   ⟮claude.ai sync · ~280 tokens⟯
            ✔ chrome-browser                     ⟮claude.ai sync · ~260 tokens⟯
            ✔ design:accessibility-review        ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:design-critique             ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:design-handoff              ⟮locked by plugin · claude.ai sync · ~90 tokens⟯
            ✔ design:design-system               ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:research-synthesis          ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ design:user-research               ⟮locked by plugin · claude.ai sync · ~90 tokens⟯
            ✔ design:ux-copy                     ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
            ✔ docs                               ⟮claude.ai sync · ~340 tokens⟯
            ✔ docx                               ⟮claude.ai sync · ~320 tokens⟯
            ✔ google-workspace                   ⟮claude.ai sync · ~330 tokens⟯
            ✔ import-memory                      ⟮claude.ai sync · ~60 tokens⟯
            ✔ iphone-widget-builder              ⟮claude.ai sync · ~280 tokens⟯
            ✔ morning                            ⟮claude.ai sync · ~120 tokens⟯
            ✔ pdf                                ⟮claude.ai sync · ~150 tokens⟯
            ✔ pptx                               ⟮claude.ai sync · ~330 tokens⟯
            ✔ skill-creator                      ⟮claude.ai sync · ~120 tokens⟯
            ✔ xlsx                               ⟮claude.ai sync · ~320 tokens⟯
            ✔ animate                            ⟮user · ~160 tokens⟯
            ✔ animate-expo                       ⟮user · ~180 tokens⟯
            ✔ animation-performance              ⟮user · ~190 tokens⟯
            ⟮↓ 62 more⟯

          ⟮Plugin skills are managed via /plugin⟯

          ⟮/computer-use and /deep-research are taken by other commands, so they don't run your claude.ai skills.⟯

          ⟮↑/↓ to navigate · space to change · / to search · t to sort · esc to close⟯
        """#, cursor: (2, 9))

    /// `/skills` after typing “doc”.
    static let skillsSearch = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯














        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Skills⟫
          ⟮7 of 87 skills⟯

          ⌕ doc

            ✔ design:design-system     ⟮locked by plugin · claude.ai sync · ~100 tokens⟯
          ⟮❯⟯ ✔ docs                     ⟮claude.ai sync · ~340 tokens⟯
            ✔ docx                     ⟮claude.ai sync · ~320 tokens⟯
            ✔ google-workspace         ⟮claude.ai sync · ~330 tokens⟯
            ✔ xlsx                     ⟮claude.ai sync · ~320 tokens⟯
            ✔ create-design-md         ⟮user · ~130 tokens⟯
            ✔ figma-generate-library   ⟮user · ~150 tokens⟯

          ⟮Plugin skills are managed via /plugin⟯

          ⟮/computer-use and /deep-research are taken by other commands, so they don't run your claude.ai skills.⟯

          ⟮↓ to navigate · esc to clear⟯
        """#, cursor: (7, 25))

    /// `/model`.
    static let model = screen(#"""

         ▐⟦▛███▛█⟧   ⟮⟪Claude⟯ ⟮Code⟯⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable 5.2 with medium effort · Claude Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project · ⟯/rc

        ⟮ ⟯ ⟮⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯



















        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Select model⟫
          ⟮Your pick is the default for new sessions. For other models, use --model.⟯

            ⟮1.  ⟯Default (recommended)  ⟮Opus 5.5 · For complex work and everyday tasks⟯
            ⟮2.  ⟯Opus 5.5               ⟮For complex work and everyday tasks⟯
          ❯ ⟮3.  ⟯Fable 5.2 ✔            ⟮For your toughest challenges⟯
            ⟮4.  ⟯Sonnet 5.5             ⟮Most efficient for simpler tasks⟯
            ⟮5.  ⟯Haiku 5.5              ⟮Fastest for quick answers⟯
            ⟮▸   ⟯More models            ⟮ ⟯

          ◐⟮ Medium effort (default) ←/→ to adjust⟯

          ⟮↑/↓ to navigate · s to use this session only · enter to save · esc to cancel⟯
        """#, cursor: (2, 32))

    /// `/config`: the Settings panel's Config tab, its search focused.
    static let config = screen(#"""

        ⟮  ⎿  Kept⟯ ⟮model⟯ ⟮as⟯ Fable 5.2
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          ⟪Settings⟫  Status  ⟪« Config ⟫»  Usage   Stats

          ⌕ ⟮Search settings…⟯

          ⟮❯⟯ Auto-compact                                    ⟮on⟯
            ⟮Auto-compact window⟯                             ⟮500k tokens⟯
            Idle compaction                                 ⟮on⟯
            Continue automatically at usage limit           ⟮on⟯
            Switch models when a message is flagged         ⟮Not asked yet ›⟯
            Show tips                                       ⟮on⟯
            Reduce motion                                   ⟮off⟯
            Show Clawd carrying files                       ⟮off⟯
            ⟮Thinking mode⟯                                   ⟮on⟯
            Prompt suggestions                              ⟮on⟯
            Session recap                                   ⟮on⟯
            Rewind code (checkpoints)                       ⟮on⟯
            Dynamic workflows                               ⟮on⟯
            Ultracode keyword trigger                       ⟮on⟯
            Dynamic workflow size                           ⟮medium (default)⟯
            Artifacts                                       ⟮on⟯
            Verbose output                                  ⟮off⟯
            Terminal progress bar                           ⟮on⟯
            Show turn duration                              ⟮on⟯
            Precompute compaction                           ⟮on⟯
            Time format                                     ⟮auto ›⟯
            Default permission mode                         ⟮Manual⟯
            Worktree base ref                               ⟮fresh⟯
            Use auto mode during plan                       ⟮on⟯
            Respect .gitignore in file picker               ⟮on⟯
            Skip the /copy picker                           ⟮off⟯
            Copy on select                                  ⟮on⟯
            Auto-scroll                                     ⟮on⟯
            Open agents view by default                     ⟮off⟯
            ← opens agents                                  ⟮on⟯
            ⟮↓ 22 more⟯

          ⟮↓ to navigate · ↑ to switch tabs · esc to go back⟯
        """#, cursor: (4, 5))

    /// `/model` in Claude Code's classic renderer, which draws a rule, not an edge, over its panels.
    static let modelClassic = screen(#"""
        Claude Code's fullscreen renderer didn't finish starting last time on this machine, so this launch is using th
        e classic renderer. It will try fullscreen again next launch; /tui classic keeps the classic renderer.
         ▐⟦▛███▛█⟧   ⟪Claude⟫ ⟪Code⟫ ⟮v2.1.353⟯
        ▝▜⟦█████⟧█▀  ⟮Fable⟯ ⟮5.2⟯ ⟮with⟯ ⟮medium⟯ ⟮effort⟯ ⟮·⟯ ⟮Claude⟯ ⟮Max⟯
         ▝▝   ▝▝   ⟮/Users/me/project⟯

        ⟮ ⟯ ⟮⎿⟯ ⟮ SessionStart:startup⟯ ⟮says:⟯ ⟮ℹ️ Warp⟯ ⟮plugin⟯ ⟮installed⟯ ⟮but⟯ ⟮you're⟯ ⟮not⟯ ⟮running⟯ ⟮in⟯ ⟮Warp⟯ ⟮terminal.⟯ ⟮Install⟯ ⟮Warp⟯
             ⟮(https://warp.dev) to get native notifications when Claude completes tasks or needs input.⟯

        ⟮⟦❯ ⟯/model                                                                                                      ⟧

        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
          ⟪Select model⟫
          ⟮Your pick is the default⟯ ⟮for⟯ ⟮new⟯ ⟮sessions.⟯ ⟮For other models, use --model.⟯

            ⟮1.  ⟯Default (recommended)  ⟮Opus⟯ ⟮5.5⟯ ⟮·⟯ ⟮For⟯ ⟮complex work and everyday tasks⟯
            ⟮2.  ⟯Opus 5.5               ⟮For complex work and everyday tasks⟯
          ❯ ⟮3.  ⟯Fable 5.2 ✔            ⟮For⟯ ⟮your⟯ ⟮toughest challenges⟯
            ⟮4.  ⟯Sonnet 5.5             ⟮Most⟯ ⟮efficient⟯ ⟮for simpler⟯ ⟮tasks⟯
            ⟮5.  ⟯Haiku 5.5              ⟮Fastest⟯ ⟮for⟯ ⟮quick answers⟯
            ⟮▸   ⟯More models            ⟮ ⟯

          ◐⟮ Medium effort (default) ←/→ to adjust⟯

          ⟮↑/↓ to navigate · s to use this session only · enter to save · esc to cancel⟯















        """#, cursor: (2, 17))

    /// `/agents`: 2.1.353 prints that its wizard is gone; no panel.
    static let agents = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ v2.1.353
        ▝▜⟦█████⟧█▀  Fable 5.2 with medium effort · Claude Max
         ▝▝   ▝▝   /Users/me/project · /rc

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp
             (https://warp.dev) to get native notifications when Claude completes tasks or needs input.

        ⟦❯ /agents                                                                                                     ⟧
          ⎿  The /agents wizard has been removed.

             Ask Claude to create or update subagents for you (e.g. "create a code-reviewer subagent that ..."),
             or edit the files directly:
               • .claude/agents/       (this project)
               • ~/.claude/agents/     (all projects)

             Docs: https://code.claude.com/docs/en/sub-agents



















        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ 
        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · ? for shortcuts · ← for agents
        """#, cursor: (2, 37))

    /// `/output-style`: printed, no panel.
    static let outputStyle = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ v2.1.353
        ▝▜⟦█████⟧█▀  Fable 5.2 with medium effort · Claude Max
         ▝▝   ▝▝   /Users/me/project · /rc

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp
             (https://warp.dev) to get native notifications when Claude completes tasks or needs input.

        ⟦❯ /output-style                                                                                               ⟧
          ⎿  Output style: default

             Available styles:
             - default (current)
             - Proactive: Claude executes immediately, minimizes interruptions, and prefers action over planning
             - Concise: Claude responds tersely, leading with results and skipping preamble and narration
             - Explanatory: Claude explains its implementation choices and codebase patterns
             - Learning: Claude pauses and asks you to write small pieces of code for hands-on practice

             Usage: /output-style <style>

















        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ 
        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · ? for shortcuts
        """#, cursor: (2, 37))

    /// `/todos`: an unknown command in 2.1.353.
    static let todos = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ v2.1.353
        ▝▜⟦█████⟧█▀  Fable 5.2 with medium effort · Claude Max
         ▝▝   ▝▝   /Users/me/project · /rc

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp
             (https://warp.dev) to get native notifications when Claude completes tasks or needs input.

        ∷ Unknown command: /todos



























        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ 
        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · ? for shortcuts · ← for agents
        """#, cursor: (2, 37))

    /// `/keybindings`: starts a turn; no panel.
    static let keybindings = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ v2.1.353
        ▝▜⟦█████⟧█▀  Fable 5.2 with medium effort · Claude Max
         ▝▝   ▝▝   /Users/me/project · /rc

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp
             (https://warp.dev) to get native notifications when Claude completes tasks or needs input.

        ⟦❯ /keybindings                                                                                                ⟧

























        ✢ Combobulating…

        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ 
        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · esc to interrupt · ← for agents
        """#, cursor: (2, 37))

    /// `/statusline`: starts its setup agent; no panel.
    static let statusline = screen(#"""

         ▐⟦▛███▛█⟧   ⟪Claude Code⟫ v2.1.353
        ▝▜⟦█████⟧█▀  Fable 5.2 with medium effort · Claude Max
         ▝▝   ▝▝   /Users/me/project · /rc

          ⎿  SessionStart:startup says: ℹ️ Warp plugin installed but you're not running in Warp terminal. Install Warp
             (https://warp.dev) to get native notifications when Claude completes tasks or needs input.

        ⟦❯ /statusline                                                                                                 ⟧

        ⏺ Configure statusline from PS1




















        ✶ Jitterbugging… (3s · ↓ 125 tokens)

        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯ 
        ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
          ⏸ manual mode on · esc to interrupt · ↓ to manage

          ⟪⏺ main⟫
          ◯ statusline-setup  Configure statusline from PS1                                       1s · ↓ 9.0k tokens
        """#, cursor: (2, 34))
}
