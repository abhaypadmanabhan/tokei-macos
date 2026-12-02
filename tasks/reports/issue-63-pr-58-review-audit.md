# Issue #63: PR #58 CodeRabbit re-audit

CodeRabbit correctly identified that Tokei echoed unsupported MCP versions. Its proposed
fix rejected them, which broke Claude Code in 0.7.0. The published MCP lifecycle requires
the server to return the requested revision when it supports it, or offer a revision it
does support. The client decides whether to continue. Tokei added that fallback in
0.7.1 and later added support for older revisions alongside its current default.
[Original finding][mcp-finding] · [2024-11-05 spec][mcp-spec] · [2025-11-25 spec][mcp-new-spec]

## The 12 findings applied in `03cddb4`

The audit compares the [original review][review] against `03cddb4^` and checks what the
[fix commit][fix] actually changed. The 12 groups below cover 13 inline comments.
The commit grouped the two fallback comments as one fix. The single fixture comment
covered two test methods. A [second CodeRabbit review][second-review] flagged
the Cline integer-limit and Kimi recovery gaps that this audit fixes.

| Finding | Evidence and disposition |
| --- | --- |
| Copy-paste fallback in `/dev-reject` and `/morning-patch` (two comments) | Real workflow defect in both commands. The old recovery command promised immediate collection after printing a prompt even though it had no completion signal. Step 9 also assumed every worktree could be collected, including packages outside the completion poll. Keep the explicit commit confirmation. The recovery condition now names Kimi as a fallback. |
| Antigravity, Kimi, and GLM dispatch | Real workflow gap. Antigravity had no lifecycle status and needed a completion marker. Kimi had no verified flag and could be sent down the wrong path. GLM already had a fallback. Keep the table, route Kimi and GLM to fallback, and require the same marker in Antigravity's prompt and polling instructions. |
| Idle status as proof of completion | Real workflow defect. The dry run recorded Codex stopping on a scope question while herdr showed `idle`. Keep the pane-output check before collection. |
| Cline size-check/read race | Real parser defect. The pre-change code called `attributesOfItem` before an unrestricted `Data(contentsOf:)`. A file could grow between calls. Keep the bounded `FileHandle` read. The conversion for its extra byte trapped at both `UInt64(Int.max)` and `UInt64.max`. This audit fixes that with a regression test and tightens the symlink test to require the size warning. |
| Command-fence language labels | Real Markdown lint defect. The two shell command blocks lacked their language tag (MD040). Keep `sh` on both. |
| Copilot missing from the provider list | Real documentation defect. Copilot was registered for detection while the top-level inventory omitted it. Gemini and opencode were also registered and missing. Keep the inventory corrections at their historical capabilities. |
| Suppressed parser fixture errors | Real test defects. Claude's missing input could produce the same filename-only warning as a directory read error. The Cline symlink test could pass with a generic warning and zero tokens after fixture setup failed. Keep the throwing setup calls in both tests. |
| MCP `initialize` version mismatch | Real defect, wrong remedy. `03cddb4^` used `clientVersion ?? Self.protocolVersion`. `03cddb4` removed the echo and added the `-32602` rejection. The [2024-11-05 lifecycle][mcp-spec] also illustrates a version error under Error Handling, while its explicit Version Negotiation rule requires offering a supported revision when the client proposes another one. The original PR contains a [Macroscope comment][macroscope] proposing that fallback. Keep the fallback from `6e58d4a` and the later revision support from `6fe61e0`. |
| Shipped-issue accounting | Real documentation defect. The original count of four, six listed IDs, and recommendation to close seven disagreed. There were three newly confirmed, six confirmed across runs, and two still to verify. The Patch Bible and relay record now agree on the evidence. |
| WP-2 UI scope exception | Real documentation defect. The completion record documents approval for four UI switch arms required by the new Copilot enum case. The initial scope said no UI and the merge rationale still described WP-2 as provider files only. The scope and merge rationale now point to the recorded exception. |
| Relay and patch branch models | Real workflow documentation defect. `BATON.md` gave standing `main`-based relay instructions alongside a `dev`-based patch entry. Keep the distinction and the pointer to the patch-specific workflow. |
| Machine-local plan link | Real portability defect. The old todo pointed to a plan outside the repo on one Mac. Keep the in-repo summary and links to the recorded workflow. |

## Deferred decisions

- **Shared Patch Bible writes: defer the legacy workflow redesign.** The template and
  worker prompts still direct multiple agents to edit one completion log. Sharing the
  integration file exposes concurrent edits to lost updates. Writing the same tracked
  section in separate worktrees can instead create merge conflicts. The July 24 run
  recorded no collision. If this workflow is used for a future parallel run, switch to
  one worktree-local completion report per package and let the collector alone update
  the integration log. Require a two-package test that preserves both reports. This was
  an [outside-diff finding][review], separate from the 14 inline comments.
- **0.6.1 release notes: decline.** The [published 0.6.1 release][release-061] predates
  the [published 0.7.0 release][release-070]. The suggested MCP, snapshot, Copilot,
  and parser additions describe the latter's scope. Keep the historical notes for each
  release as published.

## Reproduction and prevention

The CLI built at `03cddb4^`, `03cddb4`, and `6e58d4a` received the same JSON-RPC
`initialize` request over standard input, with `protocolVersion` set to `2025-11-25`.
The replies were `2025-11-25`, `-32602`, and `2024-11-05`, respectively.
The issue and July 26 lesson had the pre-change state wrong. The commit before the bot fix
echoed the request. The 0.7.1 fix advertised its own supported version.

[#59][issue-59] was closed with regression coverage for an unsupported newer request.
[#60][issue-60] was closed after adding supported revisions. The current binary returns
each requested supported revision (`2024-11-05`, `2025-03-26`, `2025-06-18`) and offers
`2025-06-18` in response to `2025-11-25`. Keep these tests in the Core scheme and use the
[standing review rule](../../.claude/README.md#review-bot-findings) for future wire changes.

The new Cline XCTest crashed on the old code at `UInt64(Int.max)`. The same test
passed with both `UInt64(Int.max)` and `UInt64.max` after the fix. The Core scheme ran
30 targeted tests covering the Cline parser, Claude filename warnings, and MCP
initialization and routing. The unsigned Debug app build also passed.

[review]: https://github.com/abhaypadmanabhan/tokei-macos/pull/58#pullrequestreview-4776247408
[fix]: https://github.com/abhaypadmanabhan/tokei-macos/commit/03cddb45265b1ba52f6fa84b65ce4920354f35a5
[mcp-finding]: https://github.com/abhaypadmanabhan/tokei-macos/pull/58#discussion_r3647778428
[macroscope]: https://github.com/abhaypadmanabhan/tokei-macos/pull/58#discussion_r3647116322
[mcp-spec]: https://modelcontextprotocol.io/specification/2024-11-05/basic/lifecycle#version-negotiation
[mcp-new-spec]: https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle#version-negotiation
[release-061]: https://github.com/abhaypadmanabhan/tokei-macos/releases/tag/v0.6.1
[release-070]: https://github.com/abhaypadmanabhan/tokei-macos/releases/tag/v0.7.0
[issue-59]: https://github.com/abhaypadmanabhan/tokei-macos/issues/59
[issue-60]: https://github.com/abhaypadmanabhan/tokei-macos/issues/60
[second-review]: https://github.com/abhaypadmanabhan/tokei-macos/pull/58#pullrequestreview-4776772652
