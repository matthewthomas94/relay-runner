import Foundation
@testable import relay_runner

/// RR-643: Codex's slash-command views as its TUI draws them at
/// rust-v0.167.0 (openai/codex 086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a,
/// tag object cb41599ccbe371272892f156286a236aa097bada). No live Codex
/// session was available, so each screen is built from that commit's insta
/// snapshots (named on each fixture, under `codex-rs/tui/src/**/snapshots`)
/// and the styles its render code gives them: a bold title, dim subtitle,
/// search placeholder, descriptions and footer, a bold highlighted row, and a
/// dim "›" in front of the person's own messages in the history. Marks as in
/// `AgentPanelFixtures`: ⟪⟫ bold, ⟮⟯ muted (dim or grey).
enum CodexPanelFixtures {
    /// The history Codex leaves above its bottom pane.
    private static let history = #"""
        ⟪•⟫ Looked at the parser and the tests.

        ⟮›⟯ Run the tests again

        • Ran swift test --filter AgentPanelTests
          ⟮└ Executed 14 tests, with 0 failures⟯

        """#

    /// A screen with `panel` at the bottom, under the history unless the
    /// view takes the whole screen; `cursor` is counted from the panel's top.
    private static func codex(_ panel: String, history: Bool = true, cursor: (col: Int, row: Int) = (0, 0))
        -> AgentPromptScreen {
        let above = history ? Self.history + "\n" : ""
        let offset = above.components(separatedBy: "\n").count - 1
        return AgentPromptFixtures.screen(above + panel, cursor: (cursor.col, cursor.row + offset))
    }

    /// `/model`: the models, the current one last and highlighted (`model_selection_popup`).
    static let model = codex(#"""
          ⟪Select Model and Effort⟫

        ↑
          2. GPT-6-Astra        ⟮Frontier intelligence for the most demanding work.⟯
          3. GPT-6-Sol          ⟮Previous generation workhorse model.⟯
          4. GPT-6-Luna         ⟮Fast and affordable model for easier tasks.⟯
          5. GPT-5.6-Sol        ⟮Older generation workhorse model.⟯
          6. GPT-6.1 Terra      ⟮GPT-6.1 Terra Codex model.⟯
          7. GPT-5.6-Terra      ⟮Older balanced model for straightforward work.⟯
          8. GPT-5.6-Luna       ⟮Older fast and efficient model.⟯
        ⟪› 9. GPT-5.5 (current)⟫  Legacy coding model.

          ⟮enter select · esc back⟯
        """#)

    /// `/model` after Up: GPT-5.6-Luna highlighted.
    static let modelUp = codex(#"""
          ⟪Select Model and Effort⟫

        ↑
          2. GPT-6-Astra        ⟮Frontier intelligence for the most demanding work.⟯
          3. GPT-6-Sol          ⟮Previous generation workhorse model.⟯
          4. GPT-6-Luna         ⟮Fast and affordable model for easier tasks.⟯
          5. GPT-5.6-Sol        ⟮Older generation workhorse model.⟯
          6. GPT-6.1 Terra      ⟮GPT-6.1 Terra Codex model.⟯
          7. GPT-5.6-Terra      ⟮Older balanced model for straightforward work.⟯
        ⟪› 8. GPT-5.6-Luna⟫       Older fast and efficient model.
          9. GPT-5.5 (current)  ⟮Legacy coding model.⟯

          ⟮enter select · esc back⟯
        """#)

    /// `/model`'s second step, the reasoning levels (`model_reasoning_selection_popup`).
    static let modelReasoning = codex(#"""
          ⟪Select Reasoning Level for GPT-5.5⟫


          1. Low               ⟮Fast responses with lighter reasoning⟯
          2. Medium (default)  ⟮Balances speed and reasoning depth for everyday tasks⟯
        ⟪› 3. High (current)⟫    Greater reasoning depth for complex problems
          4. Extra high        ⟮Extra high reasoning depth for complex problems⟯
          5. Persistent        ⟮Continue working until put to sleep⟯
          6. More reasoning…   ⟮Max and Ultra consume usage limits faster⟯

          ⟮enter default · s session · esc back⟯
        """#)

    /// The reasoning step after picking GPT-5.6-Luna.
    static let modelReasoningLuna = codex(#"""
          ⟪Select Reasoning Level for GPT-5.6-Luna⟫


          1. Low               ⟮Fast responses with lighter reasoning⟯
        ⟪› 2. Medium (default)⟫  Balances speed and reasoning depth for everyday tasks
          3. High              ⟮Greater reasoning depth for complex problems⟯

          ⟮enter default · s session · esc back⟯
        """#)

    /// `/permissions`: profiles whose descriptions wrap (`profile_permissions_selection_popup`, 80 columns).
    static let permissions = codex(#"""
          ⟪Update Model Permissions⟫


        ⟪› 1. Ask for approval (current)⟫  Read and edit workspace files and run commands,
                                         with approval required for internet access or
                                         edits outside the workspace
          2. Approve for me              ⟮Only ask for actions detected as potentially⟯
                                         ⟮unsafe⟯
          3. Full Access                 ⟮Use with caution: Codex can edit files outside⟯
                                         ⟮this workspace and access the internet without⟯
                                         ⟮approval⟯
          4. Read Only                   ⟮Read workspace files, with approval required⟯
                                         ⟮for edits or internet access⟯

          ⟮enter select · esc back⟯
        """#)

    /// `/approvals`, the older name, with two presets (`approvals_selection_popup`).
    static let approvals = codex(#"""
          ⟪Update Model Permissions⟫


        ⟪› 1. Ask for approval⟫  Read and edit workspace files and run commands, with
                               approval required for internet access or edits outside
                               the workspace
          2. Full Access       ⟮Use with caution: Codex can edit files outside this⟯
                               ⟮workspace and access the internet without approval⟯

          ⟮enter select · esc back⟯
        """#)

    /// `/experimental`: checkbox rows (`experimental_features_popup`).
    static let experimental = codex(#"""
          ⟪Experimental features⟫
          ⟮Checked features are configured on. Some experimental features take effect⟯
          ⟮only in new tasks or after restarting the Codex server.⟯


        ⟪› [ ] JavaScript REPL⟫      Enable a persistent Node-backed JavaScript REPL for
                                   interactive website debugging and other inline
                                   JavaScript execution capabilities.
          [x] Shell tool           ⟮Allow the model to run shell commands.⟯
          [ ] Voice conversations  ⟮Talk with Codex using /voice.⟯

          ⟮space toggle · enter save · esc save/close⟯
        """#)

    /// `/experimental` after Down: Shell tool highlighted.
    static let experimentalShell = codex(#"""
          ⟪Experimental features⟫
          ⟮Checked features are configured on. Some experimental features take effect⟯
          ⟮only in new tasks or after restarting the Codex server.⟯


          [ ] JavaScript REPL      ⟮Enable a persistent Node-backed JavaScript REPL for⟯
                                   ⟮interactive website debugging and other inline⟯
                                   ⟮JavaScript execution capabilities.⟯
        ⟪› [x] Shell tool⟫           Allow the model to run shell commands.
          [ ] Voice conversations  ⟮Talk with Codex using /voice.⟯

          ⟮space toggle · enter save · esc save/close⟯
        """#)

    /// `/experimental` after Space: Shell tool unchecked.
    static let experimentalShellOff = codex(#"""
          ⟪Experimental features⟫
          ⟮Checked features are configured on. Some experimental features take effect⟯
          ⟮only in new tasks or after restarting the Codex server.⟯


          [ ] JavaScript REPL      ⟮Enable a persistent Node-backed JavaScript REPL for⟯
                                   ⟮interactive website debugging and other inline⟯
                                   ⟮JavaScript execution capabilities.⟯
        ⟪› [ ] Shell tool⟫           Allow the model to run shell commands.
          [ ] Voice conversations  ⟮Talk with Codex using /voice.⟯

          ⟮space toggle · enter save · esc save/close⟯
        """#)

    /// `/feedback`: the categories (`feedback_selection_popup`).
    static let feedback = codex(#"""
          ⟪How was this?⟫


        ⟪› 1. bug⟫           Crash, error message, hang, or broken UI/behavior
          2. bad result    ⟮Output was off-target, incorrect, incomplete, or unhelpful⟯
          3. good result   ⟮Helpful, correct, high‑quality, or delightful result worth⟯
                           ⟮celebrating⟯
          4. safety check  ⟮Benign usage blocked due to safety checks or refusals⟯
          5. other         ⟮Slowness, feature suggestion, UX feedback, or anything else⟯

          ⟮enter select · esc back⟯
        """#)

    /// `/feedback`'s note after picking bug (`feedback_view_bug`), the cursor on its placeholder.
    static let feedbackNote = codex(#"""
        ▌ ⟪Tell us more (bug)⟫
        ▌
        ▌ ⟮Your feedback can be used to improve ChatGPT. Learn more.⟯
        ▌
        ▌ ⟮(optional) Write a short description to help us further⟯

        ⟮Press enter to submit or esc to cancel⟯
        """#, cursor: (2, 4))

    /// `/review`: the presets (`open_review_popup`).
    static let review = codex(#"""
          ⟪Select a review preset⟫


        ⟪› 1. Review against a base branch⟫  (PR Style)
          2. Review uncommitted changes
          3. Review a commit
          4. Custom review instructions

          ⟮enter select · esc back⟯
        """#)

    /// `/review`'s base branch: a searchable list (`show_review_branch_picker`).
    static let reviewBranch = codex(#"""
          ⟪Select a base branch⟫
          ⟮Current branch: relay/rr-643⟯

          ⟮Type to search branches⟯

        ⟪› main⟫
          relay/rr-641
          relay/rr-643

          ⟮Press enter to confirm or esc to go back⟯
        """#)

    /// The base branch list after typing "rr-64".
    static let reviewBranchTyped = codex(#"""
          ⟪Select a base branch⟫
          ⟮Current branch: relay/rr-643⟯

          rr-64

        ⟪› relay/rr-641⟫
          relay/rr-643

          ⟮Press enter to confirm or esc to go back⟯
        """#)

    /// `/agent`: the subagents (`path_backed_agent_picker`).
    static let agent = codex(#"""
          ⟪Subagents⟫
          ⟮Select an agent to watch. ⌥← previous, ⌥→ next.⟯


        ⟪› 1. • /root/review (needs approval)⟫  00000000-0000-0000-0000-000000000002
          2. • /root/worker (needs approval)  ⟮00000000-0000-0000-0000-000000000123⟯
          3. • Main [default] (current)       ⟮00000000-0000-0000-0000-000000000001⟯

          ⟮enter select · esc back⟯
        """#)

    /// `/skills`: the menu (`skills_menu_default_mentions_shortcut`).
    static let skills = codex(#"""
          ⟪Skills⟫
          ⟮Choose an action⟯


        ⟪› 1. List skills⟫            Tip: press $ to open this list directly
          2. Enable/Disable Skills  ⟮Enable or disable skills⟯

          ⟮enter select · esc back⟯
        """#)

    /// `/skills` → Enable/Disable Skills (`skills_toggle_basic`).
    static let skillsToggle = codex(#"""

          ⟪Enable/Disable Skills⟫
          ⟮Turn skills on or off. Your changes are saved automatically.⟯

          ⟮Type to search skills⟯

        ⟪› [x] Repo Scout⟫        Summarize the repo layout
          [ ] Changelog Writer  ⟮Draft release notes⟯



          ⟮space/enter toggle · esc close⟯
        """#)

    /// `/theme`: a searchable list with the code preview beside it from column 42 (`theme_picker`, 80 columns).
    static let theme = codex(#"""
          ⟪Select Syntax Theme⟫
          ⟮Move up/down to live preview themes⟯

          ⟮Type to filter themes...⟯

          ada
        ⟪› babbage (current)⟫
          curie                                   12  fn greet(name: &str) -> String {
          cushman                                 13 -    format!("Hello, {}!", name)
          dali                                    13 +    format!("Hello, {name}!")
          davinci                                 14  }

          ⟮Press enter to confirm or esc to go back⟯
        """#)

    /// `/statusline`: checkboxes, a rule under the pinned row, and a preview under the list (`status_line_setup_popup_mixed`).
    static let statusline = codex(#"""
          ⟪Configure Status Line⟫
          ⟮Select which items to display in the status line.⟯

          ⟮Type to search⟯

        ⟪› [x] Use theme colors⟫      Apply colors from the active /theme
          ⟮───────────────────────⟯
          [x] project-name          ⟮Project name (omitted when unavailable)⟯
          [x] git-branch            ⟮Current Git branch (omitted when unavailable)⟯
          [x] thread-title          ⟮Current thread title, or thread identifier when unnamed⟯
          [x] daybreak              ⟮Whether Daybreak is enabled for this thread⟯
          [ ] model                 ⟮Current model name⟯
          [ ] model-with-reasoning  ⟮Current model name with reasoning level⟯
        ↓
          my-project · feature/mixed-preview · Mixed preview thread · Daybreak on
          ⟮space toggle · ←/→ reorder · enter save · esc cancel⟯
        """#)

    /// `/resume`: the full-screen session picker, sessions with their age and folder under them (`compact_picker_keeps_metadata_and_labeled_primary_actions`, 80 columns).
    static let resume = codex(#"""
         ⟪Resume a previous session⟫

         ⟮Filter:⟯  Cwd  ⟪ All ⟫    ⟮Status:⟯  Active  Archived    ⟮Sort:⟯  Updated  Created

         ⟮Type to search⟯

          ⟪› Session 1⟫
            ⟮now            fcoury/contrast⟯

            Session 2
            ⟮2h ago         fcoury/contrast⟯

            Session 3
            ⟮1d ago         fcoury/contrast⟯


        ⟮─────────────────────────────────────────────────────────────── 1 / 3 · 100% ─⟯
         ⟪enter⟫⟮ resume   ⟯⟪⌃a⟫⟮ archive   ⟯⟪esc⟫⟮ new   ⟯⟪⌃c⟫⟮ quit   ⟯⟪tab⟫⟮ focus⟯
         ⟪⌃o⟫⟮ dense   ⟯⟪⌃t⟫⟮ preview   ⟯⟪⌃e⟫⟮ exp   ⟯⟪↑/↓⟫⟮ browse⟯
        """#, history: false)

    /// `/rename`: a text prompt, the cursor after its prefilled title (`slash_rename_prefilled_prompt`).
    static let rename = codex(#"""
          ⟪Rename thread⟫

        › Current project title

          ⟮enter submit · esc back⟯
        """#, cursor: (23, 2))

    /// `/mcp` prints its servers into the history and the composer is back (`mcp_inventory_connection_states`).
    static let mcp = codex(#"""
        ⟮›⟯ /mcp

        🔌  ⟪MCP Tools⟫

          • auth: authentication required (0 tools)
          • connected-empty: connected (0 tools)
          • failed: failed (0 tools)

          ⟮Use /mcp verbose for tools and resources.⟯

        › ⟮Ask Codex to do anything⟯

          ⟮? for shortcuts                                            100% context left⟯
        """#)

    /// Codex's composer, no view open.
    static let composer = codex(#"""
        › ⟮Ask Codex to do anything⟯

          ⟮? for shortcuts                                            100% context left⟯
        """#)

    /// Codex's composer while a turn runs.
    static let composerRunning = codex(#"""
        ⟮•⟯ Working (12s • esc to interrupt)

        › Run the linter too

          ⟮tab to queue message                                       100% context left⟯
        """#)

    /// `/feedback`'s log upload question, which asks rather than lists (`feedback_view_render`).
    static let feedbackConsent = codex(#"""
          ⟪Do you want to upload logs before reporting issue?⟫

          ⟮Logs may include the full conversation history of this Codex process⟯


        ⟪› 1. Yes⟫     Share the current Codex session logs and diagnostics with the team
                     for troubleshooting.
          2. No
          3. Cancel

          ⟮enter select · esc back⟯
        """#)
}
