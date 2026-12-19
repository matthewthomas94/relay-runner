import Foundation

/// RR-642: printed command output recorded for the report parser. The Claude
/// Code output was recorded from Claude Code 2.1.353 in a 110 x 45
/// pseudo-terminal and rendered with pyte: `/context` as its session file
/// keeps it, the Settings panel `/cost` and `/stats` open and the changelog
/// `/release-notes` opens as screen rows, from the row above the panel's edge.
/// Only the `/context all` lists and the changelog were shortened. The Codex
/// output is not recorded (Codex was not run): `/status` is Codex's own
/// snapshot at rust-v0.167.0 (openai/codex
/// 086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a,
/// `tui/src/status/snapshots/…includes_credits_and_limits.snap`), and `/diff`
/// follows the pager Codex opens for it at that commit
/// (`tui/src/app/event_dispatch.rs`, titled "D I F F", drawn like
/// `…static_overlay_snapshot_basic.snap`) around a sample `git diff`.
enum AgentChatCommandFixtures {
    /// `/context`, as Claude Code 2.1.353 writes it to its session file.
    static let contextSessionContent = "<local-command-stdout> \u{1B}[1mContext usage\u{1B}[22m\n\u{1B}[38;5;244m⛁ \u{1B}[38;5;248m⛁ ⛁ ⛀ \u{1B}[38;5;37m⛁ ⛀ \u{1B}[38;5;35m⛁ \u{1B}[38;5;174m⛀ \u{1B}[38;5;220m⛁ ⛁ \u{1B}[39m  Fable 5.2\n\u{1B}[38;5;140m⛁ \u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;248mclaude-fable-5-2\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;248m49.9k/500k tokens (10%)\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;248mEstimated tokens by category\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;244m⛁\u{1B}[39m System prompt: \u{1B}[38;5;248m4.5k (0.9%)\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;248m⛁\u{1B}[39m System tools: \u{1B}[38;5;248m13k (3%)\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;37m⛁\u{1B}[39m MCP tools: \u{1B}[38;5;248m7.7k (2%)\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ \u{1B}[39m  \u{1B}[38;5;35m⛁\u{1B}[39m MCP server instructions: \u{1B}[38;5;248m7.4k (1%)\u{1B}[39m\n\u{1B}[38;5;248m⛶ ⛶ ⛶ ⛝ ⛝ ⛝ ⛝ ⛝ ⛝ ⛝ \u{1B}[39m  \u{1B}[38;5;174m⛁\u{1B}[39m Memory files: \u{1B}[38;5;248m877 (0.2%)\u{1B}[39m\n                      \u{1B}[38;5;220m⛁\u{1B}[39m Skills: \u{1B}[38;5;248m10k (2%)\u{1B}[39m\n                      \u{1B}[38;5;140m⛁\u{1B}[39m Messages: \u{1B}[38;5;248m6.4k (1%)\u{1B}[39m\n                      \u{1B}[38;5;248m⛶\u{1B}[39m Free space: \u{1B}[38;5;248m417.1k (83%)\u{1B}[39m\n                      \u{1B}[38;5;248m⛝\u{1B}[39m \u{1B}[38;5;248mAutocompact buffer: 33k (7%)\u{1B}[39m\n\n\u{1B}[1mAuto-compact window:\u{1B}[22m  500k tokens\n\n\u{1B}[38;5;248m264 MCP tools (loaded on-demand) · 118 skills\u{1B}[39m\n\u{1B}[38;5;248m/context all to expand\u{1B}[39m</local-command-stdout>"

    /// `/context all`, after `localCommand`: each list cut to two items.
    static let contextAll = #"""
    Context usage
    ⛁ ⛁ ⛁ ⛀ ⛁ ⛀ ⛁ ⛀ ⛁ ⛁   Fable 5.2
    ⛁ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   claude-fable-5-2
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   49.9k/500k tokens (10%)
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ 
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   Estimated tokens by category
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ System prompt: 4.5k (0.9%)
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ System tools: 13k (3%)
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ MCP tools: 7.7k (2%)
    ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ MCP server instructions: 7.4k (1%)
    ⛶ ⛶ ⛶ ⛝ ⛝ ⛝ ⛝ ⛝ ⛝ ⛝   ⛁ Memory files: 877 (0.2%)
                          ⛁ Skills: 10k (2%)
                          ⛁ Messages: 6.4k (1%)
                          ⛶ Free space: 417.1k (83%)
                          ⛝ Autocompact buffer: 33k (7%)

    Auto-compact window:  500k tokens

    MCP tools · /mcp (loaded on-demand)

    Loaded
    ├ mcp__claude_ai_Claude_Docs__batch: 150 tokens
    ├ mcp__claude_ai_Claude_Docs__guide: 215 tokens

    Available
    ├ mcp__claude_ai_Claude_Docs__create
    ├ mcp__claude_ai_Claude_Docs__delete

    Skills · /skills

    User
    ├ content-clip-generator: ~250 tokens
    ├ choreograph: ~250 tokens

    claude.ai sync
    ├ android-widget-builder: ~70 tokens
    ├ iphone-widget-builder: ~70 tokens

    MCP
    ├ figma-remote:figma-generative-plugins: ~70 tokens
    ├ figma-remote:figma-add-prototyping: ~70 tokens

    Built-in
    ├ dataviz: ~480 tokens
    ├ code-review: ~480 tokens
    """#

    /// `/cost`: the Settings panel's Usage tab.
    static let costScreen = #"""
         /context all to expand
    ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
      Settings  Status   Config   Usage   Stats

      Session
      Estimated cost:         $0.0000
      Total duration (API):   0s
      Total duration (wall):  29s
      Total code changes:     0 lines added, 0 lines removed
      Usage:                  0 input, 0 output, 0 cache read, 0 cache write

      Current session
      █┃█                                                6% used
      Resets 3:30pm (Australia/Melbourne) · 8m of 5h

      Current week (all models)
      ██▌                  ┃                             5% used
      Resets Dec 23 at 12pm (Australia/Melbourne) · day 3 of 7

      Current week (Fable)
                           ┃                             0% used
      Resets Dec 23 at 12pm (Australia/Melbourne)

      What's contributing to your usage?
      Approximate · sessions on this computer only

      Last 24h · shares overlap

      92%  Start fresh when you switch tasks · run /clear
      85%  Check which models your subagents use · share covers whole sessions, not
           only subagents
      12%  Turn off figma-remote when you don't need it

      MCP servers             % of usage
      figma-remote                   12%
      relay-app                       1%
      relay-orchestrator              1%

      Usage credits
      Usage credits are off · /usage-credits to turn them on

      ←/→ to switch · d to show day · w to show week · n to close
    """#

    /// `/stats`: the Settings panel's Stats tab.
    static let statsScreen = #"""
         /context all to expand
    ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
      Settings  Status   Config   Usage   Stats

       Overview   Models


            Jan Feb Mar  Apr May  Jun Jul Aug  Sep Oct Nov  Dec
          ·····▒░▓█·······························█▒▓█▓▓█░██▓▓
      Mon ······▒·▒·······························▒▓▒▓▓░▒█▒█░█
          ·······█▒·······························▒░░▒░█▒░▓█░█
      Wed ········································▒·▓░█░░·▒██▓
          ·········································▓·░▒···█▒▓░
      Fri ····░·▒▓·································░█▓▒···█▒░▒
          ····▓·░█································▓·█▓▓░··▓▒░░

          Less ░ ▒ ▓ █ More

      All time · Last 7 days · Last 30 days

      Favorite model: Opus 5.5        Total tokens: 15.7b

      Sessions: 1.6k                  Longest session: 19d 5h 6m
      Active days: 84/331             Longest streak: 28 days
      Most active day: Oct 17         Current streak: 28 days
      Input 350.7k · Output 76.8m · Cache read 15.2b · Cache write 371.4m

      Your input and output are ~1978x the tokens in Animal Farm

      ↓ to navigate · ←/→ to switch · n to close
    """#

    /// `/release-notes`: the changelog, cut after 2.1.347.
    static let changelogScreen = #"""
         (https://warp.dev) to get native notifications when Claude completes tasks or needs input.
    ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
      Changelog

      ⌕ type to search

      ❯ Everything new   35 features · 221 fixes · 80 other changes
        2.1.353          14 features · 90 fixes · 33 other changes
        2.1.352          15 features · 73 fixes · 24 other changes
        2.1.351          bug fixes
        2.1.350          bug fixes
        2.1.349          6 features · 58 fixes · 23 other changes
        ──── You updated from 2.1.348
        ────────────────────────────────────────────────────────────────────────
        2.1.348          10 features · 71 fixes · 23 other changes
        2.1.347          19 features · 61 fixes · 29 other changes
        ↓ 432 more
    """#

    /// Codex `/status`, as its snapshot draws it (version set to the cited tag).
    static let codexStatusRows = #"""
    /status

      >_ OpenAI Codex (v0.167.0)

      Visit https://chatgpt.com/settings/usage for up-to-date
      information on rate limits and credits

      Model:           gpt-5.1-codex (reasoning none, summaries auto)
      Directory:       [[workspace]]
      Permissions:     Custom (workspace with network access, Ask for approval)
      Agents.md:       <none>
      Account:         user@example.com (Pro 200)

      Context window:  100% left (2.2K used / 272K)
      5h limit:        [███████████░░░░░░░░░] 55% left (resets 09:25)
      Weekly limit:    [██████████████░░░░░░] 70% left (resets 09:55)
      Credits:         Available
    """#

    /// Codex `/diff`: its pager around a sample `git diff`.
    static let codexDiffRows = #"""
    / D I F F / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / /
    diff --git a/README.md b/README.md
    index 3b18e51..a2c4f0d 100644
    --- a/README.md
    +++ b/README.md
    @@ -1,3 +1,4 @@
     # Demo
    -Old line
    +New line
    +Another line
     End
    ~
    ~
    ───────────────────────────────────────────────────────────────────────── 100% ─
     ↑/↓ to scroll · pgup/pgdn to page · home/end to jump
     q close
    """#
}
