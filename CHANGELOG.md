# Changelog

All notable changes to Tokei (`ai.padzy.tokei`). Format loosely follows
[Keep a Changelog](https://keepachangelog.com/). Dates are ISO-8601.

## [0.15.0] — 2026-12-07

Build 15. Faster cached relaunches, a clearer dashboard and more honest plan readings. Parser-schema keys
protect saved parse results (#130); compact retained state and compressed payloads reduce their memory and
disk cost (#132). Design passes A and B improve contrast, provider identity, chart readouts and setup (#131,
#134). This candidate combines the unreleased changes on main (#88–#93) with dev; release record
`tasks/reports/release-2026-12-07.md`. Signing and publication are pending.

### Added
- **Plan limits for agents** (#88–#90): `tokei limits --json` exports versioned account quota windows from
  the local snapshot, with observation times, stale markers and an exit code indicating current availability.
  Cursor reads monthly Auto, API and Total limits through its CLI sign-in; Antigravity reads local model
  limits when available. Gemini subscription limits are explicitly unsupported.
- **Claude plan usage through Claude Code’s status line** (#93): opt-in setup for the default profile,
  preserving the existing status line. Five-hour and weekly plan windows expire at their own resets. Local
  token totals still cover detected accounts. This replaces the borrowed OAuth usage client.
- **An opt-in developer widget** (#105): a separate Debug project, outside the standard release build.
  The medium widget has been proven with live tokens, estimated cost, seven daily bars and the top model.
  Small and medium empty states have been captured; live small-widget, live refresh, stale and failure
  states remain unproven. The widget is not included in the standard release artifact.

### Changed
- **Claude plan quota** (#93): Users updating from 0.14 with Claude live quota enabled will see no Claude
  plan quota until they choose Settings › Live quota › Claude Code › Turn on plan usage.
- **Saved parser state** (#128, #130, #132): unchanged Claude and Codex logs can reuse per-file results
  after relaunch. Schema, calendar and integrity checks reject incompatible caches. Retained records keep
  usage fields rather than whole decoded messages; disk payloads use compression. No conversation text
  is stored. These changes do not establish the performance budget (#121) or close the memory issue (#127).
- **Readable provider identity and chart details** (#109, #131, #134): per-provider daily stacks with a
  legend and an accessible day readout; the selected-day shelf clears the axes and bars, and dates end at
  Today. Contrast tokens improve legibility, permitted provider artwork or documented monograms identify
  rows, and Claude Code uses CC. Settings connection rows gain provider icons; pace copy is shown once.
- **Failure, stale and empty states** (#113): failed refreshes retain prior figures and their original age.
  Provider rows explain sign-in, retry and cooldown states; failure rows remain reachable, and an unknown
  today count is not shown as zero. The Updated line appears only when the data is stale.
- **Settings and accessibility** (#99, #110, #115): the version comes from the bundle; short menu-bar
  picker labels fit without shrinking, with full spoken names. Quota rows keep native button roles and
  refresh completion has an announcement. Keyboard support is partial (#97); the full live keyboard and
  VoiceOver path remains unproven, and the Tab-focus crash (#123) is still open.

### Fixed
- **Cost follows 7D, 30D and 90D** (#116): the headline, trend, subtitle and provider figures share the
  selected range. Older cost snapshots without dated charges wait for fresh source data rather than
  showing an all-time amount in a rolling window.
- **Cache reads no longer inflate usage headlines** (#91): app and CLI counts exclude cache reads and
  show them separately. Cost, API-equivalent value, Burn goals and quota calculations keep all token kinds.
- **SuperGrok detail readings** (#92): linked Grok and Cursor Super details use the available shared-pool
  reading, including its confidence, while totals and agent exports count the pool once.
- **Release sign-in storage** (#94): protected Keychain storage on this Mac while unlocked, with explicit
  store selection when migrating older sign-ins. The service name stays unchanged.
- **Parser and test reliability** (#95, #103): Cline accepts large configured read limits without trapping;
  the overlapping-refresh regression checks that one cancellable file deadline survives. MCP negotiation
  behavior is preserved. The notarization retry helper (#101) handles simulated crash and stall recovery;
  its release-script hookup remains an owner-reviewed step.

## [0.14.0] — 2026-11-24

Build 14. "Sign-ins": the SuperGrok pool shows up once, Copilot and OpenCode Go can be read from their official
APIs with a key you paste, and parser warnings stop carrying folder paths. Merged on `dev` as PRs #72, #73 and #74;
release record `tasks/reports/release-2026-11-24.md`.

### Added
- **Grok provider: the SuperGrok pool.** Opt-in (Settings › Live quota › Grok). Reads the Grok CLI's own billing
  call (`cli-chat-proxy.grok.com/v1/billing?format=credits`) with the login the CLI already saved in
  `~/.grok/auth.json`, and shows one weekly "SuperGrok pool" window. Tokei never writes, refreshes or copies that
  login; an expired one (about 6 hours) says "run `grok` once" and sends no request. A 429 records a cooldown.
- **Shared pools counted once** (`SharedQuotaPool`): when Grok and a Cursor Super plan report the same pool, totals,
  route, burn, alerts and the agent snapshot count it once (Grok's reading wins, else the freshest).
- **Copilot via GitHub billing (opt-in).** Paste a fine-grained token with Plan: Read-only in Settings › Live quota ›
  Copilot. Shows premium-request and AI-credit counts and billed dollars for the month; no invented percent, so
  alerts, pace and routing ignore these meters. 401, 403 (missing permission or an org/enterprise seat), empty
  personal billing and GitHub's rate limit are each said plainly.
- **OpenCode Go usage (opt-in).** Paste your OpenCode Go API key; Tokei reads the 5-hour, weekly and monthly windows
  from `opencode.ai/inference/go/v1/usage`.

### Changed
- Cursor 3.x encrypts its sign-in at rest. Tokei does not read other apps' keychain items, so it now makes no request
  and says why, and on a Super plan points to the Grok row. A readable Super plan is tagged as the SuperGrok pool.
- `Keychain.save` updates an existing item instead of failing on a duplicate.

### Security
- Pasted keys live only in Tokei's own Keychain (`github.billing.token`, `opencode.go.apiKey`), are never shown
  again, logged, or written to preferences, files or the agent snapshot; Remove deletes them. Requests use the
  no-cache, same-host-redirect-only session and log status codes only. Server error text is shown only when short
  and free of anything key- or email-shaped.
- Parser warnings (Antigravity, Cline, Codex, Cursor, OpenCode, SQLite copies) no longer include directory paths;
  OpenCode malformed-JSON warnings are counts only (#72).

### Internal
- `make-dmg.sh` falls back to the saved window layout and `hdiutil` when Finder does not answer (a locked screen
  stopped the unattended 0.13.0 disk image step).

## [0.13.0] — 2026-11-15

Build 13. "Route": Tokei ranks your plans and says where the next task should go, gives coding agents the same
answer over MCP and the CLI, and refreshes only what changed. Audit trail: `tasks/patch-bibles/2026-11-15.md`
(Abhay's overnight answers, four work packages plus a polish lane), `tasks/herd/2026-11-15/` (briefs, results,
every review round, journal), `tasks/reports/release-2026-11-15.md`. Every package was reviewed by a different
model family than its author; every CHANGES verdict led to a fix round with failing-first tests.

### Added: send work here next
- **One ranking rule** (`RoutePlan`): capacity about to reset unused comes first (only when the plan's tightest
  window still has 25% or more left), then the most room relative to pace; 85% used or more is "avoid" and goes
  last; stale or unconfirmed readings are listed as unknown. Pay-per-token agents are never recommended and
  nothing points at credits or overage.
- **Menu bar and Overview**: a "Send work here next" row with the plan, the window and the reason, and the next
  two on demand. Real copy for one plan, no plans, stale readings and everything nearly used up. The Overview
  and drill-in chips mark the same plan, and keep their quieting rule for near-equal plans.
- **MCP `get_route`** (optional `for`) and **`tokei route [--json] [--for <agent>]`**: the same ranked list for
  agents and scripts; exit 0 with a recommendation, 1 when every plan is used up, 69 when the data is missing or
  stale. The agent snapshot gains an additive `route` block. Existing tools, inputs, shapes and exit codes are
  unchanged; the shipped `get_route_recommendation` now follows the same rule.

### Changed: lighter
- **Targeted refresh**: a file event under one agent's folder refreshes that agent only. With no window or
  popover visible, a continuously written agent refreshes at most once per 15 s (the menu bar label can lag by
  that much); showing the popover or window catches up at once, including agents that have no watched folder.
- Unchanged Cline files and unchanged SQLite databases (and their `-wal`) are not re-read; quota subprocesses are
  not started by file events more often than their own cadence; a manual Refresh clears a failed sign-in probe.
- **Measured** with the new `scripts/perf-bench.sh` (Release, synthetic home, one agent writing every second, no
  window, median of three 120 s runs, one Apple silicon Mac): CPU 1.583% → 0.478%; mean physical footprint
  66.9 MB (no memory claim: peak footprint was 2.9 MB higher in one diagnostic run). `perf-budget.json` holds the
  CPU budget at 1.0%.
- Countdown timers stop while the dashboard is off screen.

### Fixed
- Plans that report their own window length are ranked by their real pace (`Utilization.windowDuration`, additive).
- `tokei version` and the MCP server version come from `MARKETING_VERSION` at build time; the staged Release
  bundle's helper is checked before launch (#61).

- A Codex individual spending cap now limits how much room Codex is given in the ranking, is never treated as
  capacity about to reset, and a reading with only that cap is never recommended (caught by the full suite at
  integration; one rule now feeds the row, the chips, `get_recommendation`, `tokei status` and `tokei guard`).

### Security
- Text that reaches an agent or terminal from the snapshot file is rebuilt from fixed sentences or checked clause
  by clause; labels are bounded by length in Unicode scalars (non-Latin scripts still pass).
- A stray `TOKEI_PERF_PROBE` in the environment no longer stops a normal launch; the benchmark script runs Python
  in isolated mode.

### Internal
- Debug-only demo data for publishable screenshots (`-TokeiProofFixture demo`); compiled out of Release.

## [0.12.0] — 2026-11-14

Build 12. "Burn": Tokei turns the plans you already pay for into a game, tells you before unused capacity
expires, connects to your agents in one click, and gets lighter on the main thread. Audit trail:
`tasks/patch-bibles/2026-11-14.md` (Abhay's overnight answers, contract, four work packages, §7 burn
eligibility), `tasks/herd/2026-11-14/` (briefs, results, every review round, journal),
`tasks/reports/release-2026-11-14.md`. Every package was reviewed by a different model family than its
author (Codex ↔ Claude), two rounds each; every CHANGES verdict led to a fix round with failing-first tests.

### Added — the burn game
- **Burn tab** (⌘2; Value and Agents move to ⌘3 and ⌘4): today's burn ring against a daily goal (break-even
  pace: your plans' monthly cost spread over the month's days; without plan prices, your usual day's tokens),
  a second lap past 1×, a streak of goal days, use-it-or-lose-it windows, this week's agents ranked, records
  (best day, best week, best month multiple, longest streak), 13 badges with one plain rule each, and "left on
  the table" from windows that reset in the last 7 days.
- **Menu bar burn strip**: the ring, today's plan burn, the streak and the soonest expiring window.
- **Celebrations** for a new badge, a broken record or a tier up (Goblin mode gets the biggest); one shot,
  never while the Burn tab is covered, a static highlight under Reduce Motion.
- **Share my week**: a 1200×630 card (week's value, multiple, tier, streak, top agent; no account names, emails
  or paths) to copy or save.
- **Use it or lose it nudges**: a quiet notification when a plan window resets soon with 40 % or more left, plus
  badge and record moments, at most 2 a day, once per window; Settings › Burn nudges turns them off.
- Burn counts **plan usage only**: agents with a plan price set, or (with none set) Claude Code, Codex, Cursor,
  Antigravity and Copilot. Pay-per-token keys (Cline, opencode, Gemini) never count, and nudges never point at
  credits or overage. Known limit: Claude extra-usage tokens sit inside Claude Code's logs and cannot be split out.

### Added — agents
- **Settings › Connect agents**: one-click Connect/Disconnect of Tokei's MCP server for Claude Code, Codex and
  Cursor, and "Install the tokei command" (`~/.local/bin/tokei`).
- `tokei mcp install|uninstall [--client claude|codex|cursor|all] [--dry-run]`, `tokei install [--force]`,
  `tokei burn` (one screen: expiring windows, streak, today).
- MCP: new `get_burn_opportunities` ("Use it or lose it": plan windows to spend first, with one advice line
  each); `get_usage` takes `detail: "summary"` (81.7 % smaller text on the audited Mac); the agent snapshot gains
  an additive `burn` block (expiring windows, streak, today). Existing tools, inputs and shapes are unchanged.
- Registration never clobbers a user's config: a different existing `tokei` entry is refused, symlinked
  dotfiles stay links, a backup keeps the original bytes, and a temporary app location (DMG, App Translocation)
  is refused.

### Changed — smoother
- The menu bar item redraws only when its label changes, and the Value view computes its scorecard once per
  render instead of about fifteen times. Measured on the audited Mac (Release, same rig, back to back): idle CPU
  with the window closed 3.68 % → 2.17 %, open 6.20 % → 4.95 %; cold launch to window 335 → 293 ms; main-thread
  stalls over 16.7 ms in a 40 s session 58 → 38 (longest 72 → 59 ms). Tab-switch hitches showed no measurable
  change at this sample size.
- Tab switches, drill-ins and the Settings drawers share one spring; instant under Reduce Motion.

### Security
- Provider window labels reach the terminal and agents only as short plain text.

## [0.11.0] — 2026-10-29

Build 11. Accurate numbers, dollars on the main screen, a lighter footprint, safer network calls and a
richer agent surface. Audit trail: `tasks/patch-bibles/2026-10-28.md` (measurements, five work
packages, Abhay's overnight answers), `tasks/reports/2026-10-28-wp{1,2,3,4}.result.md`,
`tasks/reports/2026-10-29-wp5.result.md`, `tasks/reports/release-2026-10-29.md`. Research:
`tasks/research/2026-10-28-{t3-delta,public-survey,repo-audit}.md`. Every package was reviewed by a
different model family than its author (Codex ↔ Claude), two to three rounds each.

### Fixed — numbers
- **Codex compressed logs were invisible.** Recent Codex CLIs store older rollouts as `.jsonl.zst`;
  Tokei read only `.jsonl`, so Codex tokens and value were undercounted (audited Mac: October showed
  $190 instead of about $2,048). A bounded pure-Swift port of zstd's BSD educational decoder reads them
  (1,649 real files byte-identical to `zstd -dc`; October within 0.03 % of an independent recount).
  The first sync after launch takes longer while it decodes; later refreshes are unchanged.
- **Claude 1-hour cache writes** are priced at their real rate (2x input) instead of the 5-minute 1.25x
  (audited Mac: +$885.77 this month).
- **Fast / priority tiers** (Codex `service_tier`, Claude `usage.speed`) are priced at their tier rates.
- Copilot's dotted Claude ids (`claude-sonnet-4.6`) price correctly.

### Added
- **Cost view on Overview**: today's API-equivalent value, a daily dollar chart over 7/30/90 days,
  dollars per agent. Unpriced days are gaps, never $0; a change is shown only when both periods are
  fully priced. Per-model history now covers a rolling 92 days.
- **Run-out forecast** on every quota gauge ("Runs out ~3:40 PM, 6 h before reset" / "Lasts to reset").
- **Antigravity token counts and value** from its local conversation databases.
- **GitHub Copilot CLI token counts** from its session logs (a resumed session counts once).
- **Claude extra usage** (overage budget) in the drill-in and on Value; never counted as quota.
- **Cursor model allowances** shown as separate windows ("Cursor models" / "Other models").
- **Settings**: alert levels per tool, a warning before a quota runs out, Gemini quota switch, Open at login.
- **Keyboard**: ⌘1/⌘2/⌘3 tabs, ⌘[ and Esc back, ⌘R sync, all in the menus.
- **Agents**: MCP protocol negotiation (2025-06-18 / 2025-03-26 / 2024-11-05), tool titles and read-only
  annotations, `outputSchema` + `structuredContent`, compact text, a `provider` filter on `get_usage`,
  pace and run-out forecast on every snapshot window; `tokei guard [--provider P] [--min-headroom N]`
  (exit 0 room, 1 below, 69 no fresh reading).

### Changed
- Launch shows the last saved numbers at once, with their age, instead of a blank page while logs load.
- No eyebrow text: no small uppercase or letter-spaced labels anywhere in the app (a test fails on one).
- Overview folds agents with no usage into one line and compares like for like.
- Quota rows say why they have no reading instead of "FETCHING…"; one definition of "tightest quota".
- Gemini quota is checked at most every 10 minutes and backs off on 429 (still on by default).

### Performance and files
- Cursor's state database is no longer copied on every refresh when unchanged (up to ~28 GB/h of temp
  writes while active on the audited Mac).
- Saved files are rewritten only when their contents change; quota history is compact and per account.
- Low Power Mode stretches the idle refresh to 30 minutes; file changes still refresh at once.

### Security
- Tokei's files are 0600 in a 0700 folder, hardened at launch; symlinks are not followed.
- Network sessions keep no disk cache and refuse redirects to another host or port.
- SQLite copies open in defensive mode and refuse virtual tables; stored cooldowns are clamped.
- Third-party notices (T3 Code MIT, CodexBar MIT, zstd BSD) ship inside the app.

## [0.10.0] — 2026-10-20

Build 10. Adopts T3 Code v2's usage-measurement techniques where Tokei's own numbers were off.
Audit trail: `tasks/patch-bibles/2026-10-20.md` (measurement table, three work packages),
`tasks/checkpoints/2026-10-20-t3-parity-checkpoint.md`, `tasks/reports/2026-10-20-wp{1,2,3}.result.md`
and `tasks/reports/release-2026-10-20.md`. Every package was reviewed by a different model than its
author (Codex ↔ Claude); every CHANGES verdict led to a fix round and a delta review.

### Fixed — what your plan is worth
- **Value was priced as if every token came from one model.** Claude was priced entirely at
  `claude-sonnet-4-6` (+10 % on the audited Mac, where 78 % of tokens are `claude-opus-5-5`) and
  Codex at `gpt-5` (−36 %). Each record now keeps the model that served it (Claude
  `message.model`; Codex carries the latest `turn_context` model, kept across incremental appends),
  and month-to-date value is priced per model per day. On the audited Mac the running app's
  per-model tokens and dollars equal an independent recount of the logs exactly
  (Claude $9,168.69, Codex $322.11 month to date).
- **`<synthetic>` Claude records no longer count as usage.**
- **Prices:** exact model rates from the LiteLLM table with an offline seed for current models
  (`claude-opus-5-5`, `claude-opus-5`, `claude-fable-5-1`, `claude-sonnet-5-5`, `claude-haiku-5-5`,
  `gpt-6.1-sol`, `gpt-6-astra`, `gpt-6-sol`); `[1m]` and date suffixes normalised; an exact slug
  always wins over a family prefix; a model with no public rate stays unpriced and says so.

### Added
- **Live Codex quota.** Tokei asks your installed `codex` CLI (`codex app-server`,
  `account/rateLimits/read`) for the account's real windows instead of trusting the newest log
  line, which could be an hour old and so not routable. A fresh reading makes the account
  `eligible` for agents that read Tokei's snapshot. At most one probe per account every 5 minutes,
  a hard 5 s timeout, the whole process tree killed on every exit, bounded output; Tokei still
  never reads Codex credentials. A failed probe keeps the last good reading until the logs are
  newer, and never hides a tighter limit the logs report (spend caps). **On by default**: it runs
  your Codex CLI, which talks to OpenAI with your ChatGPT sign-in. Turn it off in Settings → Codex.
- **Quota refresh every 5 minutes** while Tokei runs, coalesced with file-event refreshes; a
  change that lands mid-refresh triggers exactly one more.
- **Pace on every quota gauge.** Used share against the share of the window that has passed: an
  elapsed tick on each bar; "room to use" or "ahead of the clock" in words in Overview, the drill-in
  and the popover headline; a small state arrow on each menu-bar row. No pace when the window
  length, reset time or reported usage is unknown.
- **Value by model** in the Claude and Codex drill-ins: model, tokens and API-equivalent $ this month.

### Performance
- **Less CPU while your agents are busy.** Each Claude record's day and hour are now computed once,
  when it is parsed, instead of for all ~142k records on every refresh. Release build, window
  closed, one log line every 5 s: 10.5 % CPU vs 13.1 % for 0.9.0 (−20 %). With no agent activity:
  0.5 % (0.9.0: 0.2 %; the difference is the new 5-minute quota refresh). The live Codex probe runs
  the CLI for about 0.8 s at most once per account every 5 minutes; that process is not in these numbers.

### Security (release review, all low)
- A broken or planted `codex` can no longer crash Tokei with non-finite numbers, absurd reset
  dates or huge credit counts; a hostile price row can no longer overflow costs to infinity
  (rates are capped at $100,000 per million tokens).
- Accepted: the `codex` binary is resolved from your user-writable install folders (fnm, nvm,
  npm, bun, `~/.local/bin`) before Homebrew; an attacker who can write there already runs as you.

### Known
- A Tokei launched hidden (for example a login item set to hide) does not start syncing until its
  window or menu-bar popover is first shown. Pre-existing; follow-up.
- In the narrow drill-in column the pace sentence can truncate ("room to…"); the full sentence is
  in the tooltip and the accessibility label.
- Follow-ups: Antigravity token counts from its conversation databases, Codex priority-tier
  pricing, reported cost for Cline/opencode in the value engine, pace in the MCP snapshot.

## [0.9.0] — 2026-09-17 (release candidate)

On `dev`; **not yet merged to `main` or tagged.** Build 9. Audit trail:
`tasks/patch-bibles/2026-09-17.md` (four research audits → six work packages → reviews on a
different seat than each author; every finding, fix round and verdict is logged in §8 and in
herd run `20260917-0209-eb`). Automated QA: 618 Core tests green; the Debug app was launched
against the live corpus and the account-aware snapshot read back through the new helper.
Manual click-through of every SwiftUI state was not performed.

### Fixed — the numbers
- **Nested Claude Code subagent logs were never counted.** Discovery looked one directory
  deep; 206 nested session files on this machine were invisible. On the audited corpus that was
  −70 M tokens for one account's day and −761 M lifetime across accounts. Discovery is now a
  recursive regular-file walk.
- **The same session file living under two Claude config directories was counted twice**
  (363 messages, 159.5 M tokens in week/month/lifetime). Dedupe is now provider-wide with a
  deterministic per-account allocation and an explicit ambiguity warning; provider totals are
  unique, account rows are disjoint and sum to them.
- **A message whose output count grew across records kept its first, smaller value.** Records
  are reconciled (subtract previous, add updated); identical copies still dedupe.
- **Append cache could freeze a wrong total:** an unfinished trailing JSON line was consumed and
  the offset advanced past it; a same-size rewrite took the append path and kept the old
  aggregate. The tail is retained until complete and appends require inode + tail continuity.
- **Today's window had no upper bound**, so a clock-skewed record dated tomorrow counted today.
- **Codex counted repeated telemetry snapshots as new usage** (+242 K on the audit day, +78 M
  over history): an unchanged cumulative usage vector adds zero tokens; resets and resumed
  sessions are handled explicitly.
- **Cursor "accepted lines" leaked into token charts** in the offline path. Unknown token
  history is now unavailable rather than a different metric wearing the wrong label.
- **opencode read only the main SQLite file and missed committed WAL rows** (305 K tokens on the
  frozen fixture). Reads are coherent (online backup, WAL-aware) and cached for unchanged inputs.
- **"This week" was seven rolling days; "month" was a calendar month while the chart was 30
  days.** Labels say "Last 7 days"; month is the trailing 30 days everywhere.
- **The menu-bar total ignored "show in totals"; a today headline carried a 30-day delta.**

### Changed — CPU and memory
Whole-app, same machine, same live corpus, cold launch, 8-minute settle:
**peak physical footprint 7,683 MB → 645 MB; RSS after settle 3.0 GB → 0.3 GB; CPU to first
sync 6 min 20 s → 3 min 31 s; steady-state CPU 16.6 % → 12.1 % of a core (Debug build vs the
0.8.0 Release build).** Parser-level, independently re-measured by a reviewer on frozen copies:
Codex 826 files 121.6 s / 3.0 GB → 36–40 s / 176–185 MiB; Claude 1,722 files cold peak 2.2 GB →
107–121 MiB, warm refresh 330 ms → 3–60 ms. Mechanisms: chunk-scoped autorelease in both stream
loops, linear tail scanning, a cached reconciled allocation, discovery-time file metadata, no
opencode reparse when nothing changed, memoized Codex model detection, one SQLite snapshot per
refresh, and the status strip stops ticking while the window is hidden.

### Added — accounts are first-class, for any provider
- **`ProviderAccount`**: identity key `provider:sha256(provider ∥ quotaIdentity)` (local-root
  fallback when a provider exposes no identity), discovery on every refresh (new root, removed
  root, identity switch), Claude and **Codex** adapters (`CODEX_HOME` roots, identity from
  `tokens.account_id`, per-root cache isolation, per-session-file ownership across a re-login).
- **One quota decision** (trusted + fresh + complete coverage, peak-first) shared by the
  provider headline and the recommendation; the three copies of that logic are gone.
- **Agent snapshot / CLI / MCP (additive, `schemaVersion` still 1):** `accounts[].accountID`,
  `selector.env` (`CLAUDE_CONFIG_DIR` / `CODEX_HOME` as a literal environment map — never a
  shell string), `quota{status, usedPercent, headroomPercent, bindingWindowIndex, validUntil}`
  with bounded reason codes (`expiredCredentials`, `cooldown`, …), provider `headlineAccountID`,
  `recommendation.target{provider, accountID, selector}`, `avoidAccounts`, `validUntil`. The
  helper drops an expired recommendation on read and says why; `tokei status` lists every
  account and its quota state. Docs 06/08/09 and the README describe the shape; ship the helper
  and the app together (an old helper in front of a new app is a lossy proxy).
- **MCP transport**: JSON-RPC error classes are right (−32700 only for malformed JSON, −32600
  invalid request, −32601 unknown method, −32602 unknown tool / bad arguments — validated before
  any disk read); notifications are silent; batches are rejected explicitly.
- **Live numbers roll.** Every figure that changes on refresh transitions with a 220 ms
  numeric roll; bars interpolate; Reduce Motion snaps.

### Removed — UI
Pressure banner, circular gauge, usage donut, weekday bars, activity heatmap, sparkline,
duplicate breadcrumb/last-sync/capability/badge text, Value insight box and TOTAL row, Settings
theme row / feedback placeholder / agents shortcut, coloured status dots, the raw malformed-file
banner on every tab (warnings are a collapsed disclosure on the drill-in, bounded to 8 × 200
chars). Net −1.4 k lines of UI.

### Known
- The default Claude account on the author's machine has an expired OAuth token; Tokei never
  refreshes tokens (that would race the CLI's own rotation). Its row reads `expiredCredentials`
  until `claude` is run once from that directory.
- A Codex session that straddles a re-login within one file is attributed to the identity it
  started under.
- Strict SwiftLint is still red globally (360 violations, down from 380 in 0.8.0).

## [0.8.0] — 2026-07-29 (release candidate)

On `dev`, PR dev → main (#64); **not yet merged to `main` or tagged.** Build 8.
Audit trail: `tasks/patch-bibles/2026-07-27.md` + `tasks/patch-bibles/2026-07-28.md`.
Security review clean (one candidate finding raised and refuted on verification —
see the release notes). **Manual QA: functional/CLI/MCP paths verified live against
the real corpus and the real Claude Code client; the SwiftUI surfaces were exercised
by running the dev build, not by a full click-through of every state.**

### Added
- **Multi-account Claude Code tracking.** Tokei reads every Claude config directory on
  the machine (`~/.claude`, `~/.claude-account-1`, …), not just the default one, and
  keys accounts on the **Anthropic identity** each directory is signed into — so one
  identity signed in from two directories is one account with one quota, and two
  identities that took turns in a single directory are not fused into one. Token counts
  sum across accounts; the headline gauge is the single account with the most headroom,
  and the drill-in now says which account that is instead of leaving a 50% card next to
  an 88% account unexplained.
- **Per-account usage over time.** The Accounts section draws one line per account on a
  shared scale (per-account peaks would answer the wrong question), with each account's
  own tokens, share, and quota underneath, plus a notice naming any directory that
  exists but could not be read this refresh.
- **`accounts[]` in the agent snapshot, CLI and MCP.** `get_usage` and
  `tokei status --json` now carry one row per signed-in account — id (the path to
  export as `CLAUDE_CONFIG_DIR`), label, tokens, and that account's own quota windows
  with their `observedAt`. Additive; `schemaVersion` stays 1.

### Fixed
- **Work was being routed to quota readings Tokei could not confirm.** A stale or
  locally-estimated 0% could beat a confirmed 75% and win `routeTo`. Routing now
  requires trusted readings on both sides, names the exclusion in its reason, and still
  lists an untrusted provider under `avoid` when it is at or over the line — the
  asymmetry is deliberate: "don't send work here" needs less certainty than "send work
  here".
- **One core pegged, ~800 MB re-parsed every 2 seconds.** The Claude parse cache evicted
  down to the calling account's slice, so with more than one account every account missed
  the cache on every refresh. Measured after the fix on the real 668 MB corpus: 100%
  cache hits, 0 bytes re-read, and the app converges to 90 MB RSS and ~0% of a core idle
  (3.6–8% under continuous log writes).
- **14.6M tokens misattributed across two forked sessions.** A cached per-file aggregate
  was added to a running total that another file had already contributed to. Month and
  lifetime figures were wrong wherever two sessions shared message IDs.
- **Staleness is structural now.** `observedAt` rides on every quota window, a
  partially-expired cache reports nothing rather than the loosest window it still holds,
  the max stale interval dropped from 7 days to 2 hours, and a future-dated `observedAt`
  is treated as suspect rather than infinitely fresh.
- **Cursor retry storm.** A `Retry-After` past the retry ceiling now ends the attempt
  instead of sleeping through repeated 30s retries, and 429/401/non-2xx are logged
  (status codes and intervals only) where the fetch path previously logged nothing.
- **The Release-config app could not launch.** Hardened runtime was being combined with
  ad-hoc signing, which passes `codesign --verify` and then dies at load with mismatched
  Team IDs. Each signing mode gets its own derived-data tree, and `verify-app.sh` is now
  a real launch gate rather than a silence check.
- **A Claude account with no log directory reported "not installed"** while its usage was
  being parsed correctly, and a merged identity's live quota is now read from whichever
  of its directories holds usable credentials.
- **A stale account could make the whole Claude provider unroutable.** The headline quota
  picked the account with the most headroom without weighing how trustworthy each reading
  was, so a stale estimate at 10% beat a confirmed 50% — and since only the winning
  account's windows reach the snapshot, routing then rejected Claude outright while the
  confirmed account sat unpublished. Confidence now outranks headroom, using the router's
  own definition of a routable reading.
- **A quota window with no measured value printed a confident "0%"** over an empty bar,
  reading as measured headroom. It shows "—" now, like every other unmeasured value.
- **The token-split bar left out reasoning tokens** while the total counted them, so on
  Codex the other four segments were inflated shares of a number that was not the day's
  total.

### Changed
- The provider publishes which account the headline quota came from
  (`ProviderSnapshot.headlineAccountID`) instead of the drill-in re-deriving the rule.
- The provider drill-in is split into section files; `ClaudeJSONLParser` gained
  `TOKEI_PARSE_DEBUG=1` cache accounting on stderr.

### Known issues
- Cross-account dedup does not happen (`seenIDs` is per parse call). Unreachable today
  because Claude does not share message IDs across accounts — recorded as **untested**,
  not safe.
- Sync starts when a Tokei surface appears, not at launch: with the dashboard window
  closed and the menu bar never opened, the snapshot the CLI/MCP read goes stale.
- SwiftLint reports 361 violations under `--strict` (`main` carries 370). Long-standing
  repo-wide debt, mostly in tests; no error-level violations in the surfaces this release
  touched.

## [0.7.1] — 2026-07-26

Published (signed appcast, Sparkle feed updated) but never written up here. Full notes:
`tasks/reports/release-notes-0.7.1.md`.

### Fixed
- **MCP server rejected every current client.** `claude mcp add tokei …` reported success
  and then failed with `Unsupported protocol version 2025-11-25`; the server errored
  instead of replying with the version it does support. Verified against the real client.
- **`tokei version` printed the wrong version** (0.7.0 from a 0.7.1 build). A gate now
  fails when the CLI string and `MARKETING_VERSION` disagree.

## [0.7.0] — 2026-07-24 (release candidate)

Prepared via the newly-restructured `/morning-patch` → herdr dispatch → auto-collect →
`/dev-approved` pipeline (first live run — see
`tasks/reports/morning-patch-dryrun-hindrances-2026-07-24.md` for the full pipeline
assessment). On `dev`, PR dev → main (#58); **not yet merged to `main` or tagged.**
Audit trail: `tasks/patch-bibles/2026-07-24.md`. Security review clean (no findings).
Build 6. **Manual QA: functional/CLI paths independently verified live (see below);
the SwiftUI menu bar/dashboard UI itself was checked by a delegated Codex agent via
real accessibility automation + screenshots, not by the user yet.**

### Added
- **Agent-facing quota snapshot + `tokei` CLI/MCP server (#57).** Tokei now writes a
  versioned, world-readable `agent-snapshot.json` after every refresh
  (percentages/counts/timestamps only — audited + test-guarded against secrets). A
  bundled read-only `tokei` helper (`Tokei.app/Contents/Helpers/tokei`) exposes it via
  `tokei status [--json]` and a dependency-free stdio MCP server (`tokei mcp`, two
  tools: `get_usage`, `get_route_recommendation`) so orchestrating agents (Claude Code,
  Codex CLI) can route work away from a near-exhausted provider. Never serves stale
  data silently — verified live end-to-end via raw JSON-RPC, including the missing-file
  and stale-data paths. Settings "Agent Access" registration UI is a follow-up, not yet
  built.
- **GitHub Copilot provider detection (#26, Copilot half).** Detects local Copilot
  installs (CLI/config markers, VS Code/Cursor extension dirs, Copilot for Xcode)
  without ever reading credentials. Copilot has no documented local usage/quota record,
  so it honestly reports unavailable metrics rather than a guessed number (Gemini and
  OpenCode, the other #26 targets, already shipped earlier). Verified live in the
  running app.

### Fixed
- **Robustness batch (#19, Core slice).** Cline messages parser caps reads at 16MB
  (configurable) to prevent unbounded memory growth on a huge/symlinked session file.
  `UsageStore.persist()` now writes atomically via `replaceItemAt` (previously a
  non-atomic delete-then-move) and creates new store files `0600` (existing files are
  never retroactively chmod'd). Claude parser warning strings no longer leak full
  filesystem paths (filename only).

### Known issues
- **macOS release archive is signed but not yet notarized.** Notarization submission
  failed on Sparkle's nested helper binaries (Updater.app, Autoupdate, the XPC
  services) — "not signed with a valid Developer ID certificate" / "signature does not
  include a secure timestamp." Confirmed **not caused by this patch**: 0.6.1 notarized
  cleanly yesterday with no Sparkle changes since. Root cause suspected to be SPM
  dependency drift — `Sparkle` is pinned only to `majorVersion: 2.6.0` (currently
  resolves to 2.9.4) and `Package.resolved` isn't committed, so the exact Sparkle
  version floats between builds. Needs a dedicated investigation (pin the exact
  Sparkle version that notarizes cleanly, or an explicit re-sign pass on Sparkle's
  nested binaries) before this can ship as a distributable — tracked separately, not
  blocking this dev→main promotion.
- Repo-wide lint/format tooling was run for real for the first time this session
  (`swiftlint`/`swiftformat` were never installed before). Surfaced ~400 pre-existing
  lint violations and a 137/162-file formatting backlog across the whole codebase,
  unrelated to this patch — today's own diff is confirmed lint-clean (verified via
  `git blame` on every violation), but the backlog itself is untouched and tracked
  separately.

## [0.6.1] — 2026-07-23 (release candidate)

Prepared via `/dev-approved`. On `dev`, PR dev → main; **not yet merged to `main` or
tagged.** Supersedes the unshipped 0.6.0 RC (never merged/tagged) — all of 0.6.0 ships as
part of 0.6.1. Audit trail: `tasks/patch-bibles/2026-07-22.md`. **Manual QA completed**
against the `dev` Debug build — the overheat fix verified live (idle CPU 0%). Security
review + /simplify pass clean. Build 5.

### Fixed
- **P0 — app no longer overheats the machine (the dominant cause).** A CPU sampler on
  the running build put the entire idle burn in **SwiftUI ViewGraph rendering**, not
  parsing: the dashboard is a `Window` scene whose view graph is retained when the window
  closes, so its live content (per-second countdown `TimelineView`s, Swift Charts, a
  `repeatForever` status-dot pulse, a content-width `GeometryReader`) kept re-rendering
  forever — ~20–24% CPU as a background menu-bar app with no window open. `DashboardView`
  now gates its whole content on `NSApplication.occlusionState` (new `WindowVisibilityMonitor`):
  off screen it collapses to a static fill and tears down the graph. **Measured: idle
  (window closed) ~20% → 0%; window-open ~11%.**
- **P0 (secondary) — parser CPU on large actively-written logs.** Both JSONL parsers now
  cache per-file aggregates and stop full-re-parsing large logs every sync.
  - *Claude* (`000f393`): per-file cache keyed by mtime+size; grown files resume from the
    last byte offset via `FileHandle.seek`; rotated/truncated files fall back to a full parse.
  - *Codex* (#55): same pattern plus inode + a 4 KiB continuity-tail check to detect
    same-inode rewrites; additive delta/daily/hourly sums with timestamp "latest-wins"
    re-derived at combine time for per-session final totals and rate-limit snapshots.
    Steady-state syncs do zero content reads when mtime+size+inode match. (CPU before ~11%;
    after-sample to be captured in manual QA.)
- **Cursor cooldown keyed by durable account id (#49).** The per-cookie usage cooldown now
  hashes the stable WorkOS `userId` instead of the full cookie/JWT, so a refreshed token for
  the same account reuses its cooldown file and one account's 429 never blocks another. Raw
  cookie never touches disk or logs. Legacy global cooldown file honored then migrated.

### Added
- **Plan-cost presets + best-effort detection (#51).** Settings plan-cost rows gain a
  known-plan preset picker (published per-provider prices) and a badged, un-persisted
  "detected" suggestion (Cursor wired from its reported plan label; other providers stubbed
  to `nil`). Detection never overwrites a user-entered value and never fabricates `$0`.

### Documented
- **Gemini one-time CLI sign-in (#54).** README + provider-spec now cover enabling Gemini
  (`~/.gemini/oauth_creds.json`), the "not signed in" empty state, and the re-run-`gemini`
  token-refresh recovery (the OAuth client secret is intentionally unbundled). A matching
  provider-row hint replaces the misleading "LOCAL LOGS ONLY" state for Gemini.

### Website (separate repo, not in this app build)
- Versioned the previously-untracked `website/` (baseline `bc9fd31`) and landed an
  Awwwards-direction narrative + texture pass on `rebuild/awwwards` (not pushed/deployed).

## [0.6.0] — 2026-07-21 (release candidate)

Prepared via `/dev-approved`. On `dev`, PR dev → main; **not yet merged to `main` or
tagged.** Audit trail: `tasks/patch-bibles/2026-07-19.md`. Manual QA completed against the
`dev` Debug build. **Supersedes the 0.5.0 RC (PR #50) — all of 0.5.0 (Gemini connector,
LiteLLM pricing, menu-bar fixes; see below) ships as part of 0.6.0.**

### Fixed (provider connections — 2026-07-21 audit, live-verified)
- **opencode database now reads.** Large hot WAL databases intermittently failed with
  "unable to open database file"; the copied DB is now opened `immutable=1`, ignoring
  mismatched WAL sidecars. Verified reading 165.9M lifetime tokens where it previously
  errored.
- **Claude auth state honest.** `authStatus` reported `.unknown` ("not signed in") even
  while live quota flowed; now `.authenticated` on a successful live-quota fetch.

### Changed
- **New brand identity.** Rebranded to the red/black split-square + white swoosh mark:
  regenerated app icon (all sizes, Big Sur grid, transparent corners), `BrandMark` /
  `BrandWordmark` assets, in-app logo, and a dynamic menu-bar mark that fills
  black→accent as the tightest quota window burns (0→100%). Palette unchanged
  (`#131316` / `#FF3B70` / `#FAFAF8` already matched the app theme).
- **Overview quota/heatmap/hover fixes (re-QA).** Heatmap now follows the 7/30/90-day
  range control (was folding all-time). The Quota lens shows used% + %-remaining per
  agent instead of tokens. Every provider with live quota enabled now appears in the
  quota view with an honest state (fetching / connect / local-only) — previously a
  provider whose fetch was transiently down (cooldown/auth) silently vanished. Menu-bar
  quota bars animate-fill and show a red pace notch vs the previous period. Trend graph
  and heatmap gained hover callouts (date · total · top agent).
- **Full dashboard redesign — sidebar removed.** The 10-row sidebar is gone: Overview
  and Value are in-content tab pills (doubling as the KPI row), each provider is a chip
  in a strip with a trailing `+` (Add agent) and drills into a unified detail view,
  Settings and Add-agent are right-hand drawers (gear icon / `+`). Overview condensed
  6 cards → 4 with an hour-tinted activity heatmap; Value rebuilt around an 84pt hero
  multiple + tier chip + hairline rows; Agents tab is per-agent management cards; the
  menu-bar popover was rebuilt (tokens hero + plan value + tightest quota + top agents).
  ~900 lines of dead code removed. Real Cline/opencode brand marks. Fixes 3 aggregate
  bugs (hidden agents feeding the hero, merged-confidence reading UNAVAILABLE over a real
  total, StatCard dropping date captions).

### Added
- **Value pane (#23).** "Am I using the tokens I pay for" — headline plan-value multiple
  (API-equivalent USD ÷ configured monthly plan cost) with Maxxer tier (idle / warming /
  break-even / maxxing / goblin mode), dense per-agent table (plan $, API-equiv $,
  multiple, confidence), real empty/loading/error states. Totals are paired-only: a
  provider without a configured plan cost never inflates the headline multiple.
- **Plan costs in Settings (#23).** Per-provider monthly USD entry (blank = unset, never
  $0), persisted to `maxxer.planCost.<providerID>`.
- **Lifetime usage (#41).** "X tokens all-time" stat with confidence badge (reported
  lifetime preferred, daily-totals floor as fallback) + fourth menu-bar display mode
  showing all-time tokens.

### Fixed
- **QuotaSeriesStore retention now per-series (#48)** — a high-frequency series can no
  longer evict another series' history (cap 2 000/series, global 20k backstop).
- **Cursor cooldown scoped per account (#49)** — cooldown files keyed by SHA-256 hash of
  the session cookie; a 429 on one account no longer gates another. Legacy global
  cooldown honored for its remaining duration, then removed.

## [0.5.0] — 2026-07-13 (release candidate)

Prepared via `/dev-approved`. On `dev`, PR [#50](https://github.com/abhaypadmanabhan/tokei-macos/pull/50);
**not yet merged to `main` or tagged.** Audit trail: `tasks/patch-bibles/2026-07-12.md`.
Manual QA completed against the `dev` Debug build (menu-bar item verified rendering).

### Added
- **Gemini connector (#26).** New provider surfacing Google Gemini CLI quota. Reads
  `~/.gemini/oauth_creds.json` **read-only**, refreshes via `oauth2.googleapis.com`, then
  queries cloudcode-pa `loadCodeAssist` → `retrieveUserQuota` for per-window used%/reset.
  `.providerReported` confidence; degrades to a clean empty state when gemini-cli is absent
  or not signed in. TLS uses default validation; the OAuth token is never logged or placed
  in a URL. Only the **public** gemini-cli client id is bundled — no client secret.
- **Live model pricing (LiteLLM).** Replaced the frozen ~15-model static price snapshot with
  a resilient `PricingService`: fresh <24h disk cache → live LiteLLM fetch (async, off the UI
  path) → stale cache → bundled seed, resolving ~2.5k models. Costs for previously-known
  models are unchanged. Built on the existing `Core/Pricing` engine/seed.

### Fixed
- **Menu-bar battery drain.** The status item held an always-on `Timer.publish(0.15s)` that
  woke the main runloop ~6.6×/s for the app's whole lifetime. The spinner now ticks only
  during an active sync (via a `.task(id:)` loop) — nothing at idle.
- **Menu-bar item render regression.** A first cut of the battery fix put a `TimelineView`
  inside the `MenuBarExtra` label, which SwiftUI snapshots into the status-item image — that
  broke the render and the item disappeared. Restored via a `@State`-backed `Image`.

### Changed
- **Internal dedup (#45).** Extracted the duplicated SQLite `-wal`/`-shm` sidecar-copy loop
  (3 DB parsers) into one `SQLiteSidecarCopy` helper, and the RFC-1123 Retry-After /
  cooldown-persistence logic (2 network clients) into one `CooldownStore`. Cooldown-write
  failures are now logged instead of silently dropped (was causing repeat 429s across
  relaunch). Behavior-preserving.

### Known limitations
- **Gemini expired-token refresh** needs the gemini-cli OAuth client secret, which is
  deliberately not bundled. A valid token works fully; an expired one degrades to a "run
  `gemini` to refresh" nudge until re-authed. (Greptile P1 — accepted for this release.)
- **First-sync live pricing:** a model that exists only in the live LiteLLM table (not the
  bundled seed) may show cost unavailable on the very first sync that triggers the background
  refresh; it resolves on the next sync. (Greptile P2 — accepted.)
- **Gemini live quota schema** modeled on the 2026-07-06 cloudcode-pa capture; unverified
  against a live authed machine. Degrades to empty cleanly if Google's shape differs.
- `mark_gemini` menu asset not yet added — the Gemini row falls back to an SF Symbol.

## [Unreleased] — dev (release candidate 2026-07-06)

Prepared via `/dev-approved`. On `dev`, **not yet merged to `main` or tagged.**
Suggested version for this release: **0.2.0** (feature release over the 0.1.0 MVP) —
bump `MARKETING_VERSION` in `AIUsageDashboard/project.yml` at merge if adopted.

### Added
- **Antigravity — live Model Quota (opt-in).** New `AntigravityQuotaClient` reads the
  real per-model-group weekly + 5-hour limits (Gemini / Claude&GPT) with reset countdowns
  from the running Antigravity app's **local** `language_server` connect-rpc
  (`RetrieveUserQuotaSummary`, csrf-authed over 127.0.0.1-scoped TLS) — the Google `ya29`
  OAuth token is never read, sent, or stored. Gated behind `@AppStorage("antigravityOnlineQuotaEnabled")`
  (default OFF); degrades silently to local data when the app is closed. Rendered as grouped
  gauges + live countdowns, `.providerReported` confidence. Verified end-to-end against live
  data (91.5%/87.6% Gemini, 100%/100% Claude&GPT).
- **Cursor — accurate plan label.** Opt-in `full_stripe_profile` fetch (same Bearer JWT) adds
  an honest plan label (`Pro · monthly · auto-billing on`); no fabricated gauge for uncapped
  accounts.
- **OpenAI Codex — estimated USD cost.** Static, dated per-model pricing table
  (`CodexPricing`) multiplies parsed token components into an estimated cost shown
  next to Codex, at `.estimated` confidence. Newer model slugs (`gpt-5.5`,
  `gpt-5.4`, `gpt-5.3-codex`) price under the verified `gpt-5` base rate via
  boundary-aligned family fallback; a slug with no known base family shows no cost
  (never a fabricated number).
- **Cursor connector (A offline + B network toggle).** A: reads `state.vscdb` (read-only
  temp copy) for plan/tier (`stripeMembershipType`/`stripeSubscriptionStatus`) and
  accepted-code-lines/day (`aiCodeTracking.dailyStats`) — the local DB has NO token counts,
  so token usage is honestly `.unavailable` offline. B: opt-in `@AppStorage("cursorNetworkUsageEnabled")`
  (default OFF) → one authenticated `GET api2.cursor.sh/auth/usage` (JWT as Bearer over TLS only)
  for real quota at `.providerReported`; defensive decode falls back to A on any drift, never crashes.
- **Antigravity connector — offline protobuf.** Zero-dependency `MiniProtobufReader` decodes
  `state.vscdb` `userStatusProtoBinaryBase64` (plan "Pro" + raw quota fields) and `modelCredits`
  (available/min) via read-only SQLite `json_extract` — the `apiKey`/OAuth token never enters
  Swift memory. Surfaces plan + a `.credits` quota window at `.localParsed`. Fully offline.
- **In-app Settings pane.** Settings now render inside the dashboard window's right
  pane, reached from a bottom-pinned `SETTINGS` entry in the provider sidebar (and the
  menu-bar `SETTINGS` button). Sections: `QUOTA ALERTS`, `REFRESH INTERVAL`, `ABOUT`.
  The separate macOS Settings (⌘,) dialog was removed.
- Reusable `SurfaceStateView` — real loading / empty / error states across dashboard
  and menu bar.
- **Value engine (internal, no UI yet).** New `Core/Pricing` layer — `PricingEngine`
  turns `(model, token counts)` into API-equivalent USD for *every* provider (not just
  Cline's provider-supplied `$`), pricing input / cache-creation / cache-read / output at
  distinct rates, folding reasoning into output. Dated bundled offline `PricingSeed`
  (Anthropic / OpenAI-Codex / curated Cursor·Kimi·Cline·GLM overrides), boundary-prefix
  fuzzy model matcher, and an `APIEquivalentCost` value type carrying `MetricConfidence`
  plus an unpriced-token coverage flag. Unknown slugs yield `nil`, never a guessed number.
  A `refresh()` seam is stubbed for a future daily LiteLLM pull (no network this cycle).
  Not yet surfaced in the UI (the "value multiple" hero lands with #23). (#22)
- **Utilization spine (internal, no UI yet).** New `Core/Utilization` layer — a unified
  `Utilization` / `AggregateUtilization` contract and a pure `UtilizationEngine` that maps
  the snapshots Tokei already collects to a live-quota `usedPercent` per window (omitting,
  never zero-filling, providers with no computable quota) plus a single "today's
  utilization across plans" aggregate (mean of each provider's peak window). Ships a fully
  tested `UtilizationCache` actor (TTL expiring early at the next reset, a **global** 429
  cooldown marker, and a token-free last-good sidecar) — the robustness primitives the
  Claude live fetch (#5) will reuse. `DashboardViewModel` gains read-only `utilization` /
  `aggregateUtilization` accessors. Not yet wired to any fetch path or view. (#21)
- **Cursor — real token usage + live quota (opt-in, user-visible).** Re-pointed the
  Cursor connector off `api2.cursor.sh` (which returns only a request count, empty for
  uncapped Pro) onto the `cursor.com` dashboard endpoints, authenticating with the WorkOS
  session cookie: `export-usage-events-csv?strategy=tokens` → per-event token usage parsed
  into today / week / month (input / cache-read / cache-write / output split) + daily
  totals; `usage-summary` → plan utilisation % (reset = billing-cycle end). Cookie userId
  is derived from the JWT `sub` (normalized like the Cursor CLI); the token is never logged
  or persisted. Gated behind `cursorNetworkUsageEnabled` (default OFF); any failure falls
  back to the offline code-line read. Verified live: today 1.38M tokens, quota 7%
  "Pro (active)". Closes the "Cursor detection-only" gap in #13. (#3)

### Changed
- **Padzy "aitracker" design-system compliance:** accent reserved to state/action only
  (cost + sparklines render in ink, not accent), all numeric data in DM Mono, dark-mode
  locked on all surfaces, hairline structure, radius ≤ 4px.
- About copy drops the misleading "TELEMETRY" wording → "LOCAL-FIRST AI USAGE · nothing
  leaves your machine"; version read live from the bundle.
- `no-secret` gate no longer self-matches its own pattern literals (excludes only
  `no-secret.sh`; every other file — including other gate scripts — stays scanned).

### Fixed
- Codex cost previously showed nothing on machines running `gpt-5.x` models (unpriced).
- Settings were unreachable (a menu-bar-extra app has no ⌘, app menu).

### Known issues
- Cursor token metrics are unavailable where `state.vscdb` holds only local code-line
  stats (no token counters). Antigravity remains a non-interactive skeleton.
- Codex cost prices the whole lifetime aggregate under the most-recent model (no
  per-model token bucketing yet).
- UI error state is wired but not yet reachable live (no Core path sets `errorMessage`).
- Menu-bar *label* total is not monospaced (lives in `App/`, deferred).
- Distribution not configured: adhoc/unsigned, not notarized (see release doc).

## [0.1.0] — 2026-07-06 (MVP)
- Claude Code, OpenAI Codex, and Cline/Cline Pass local adapters; multi-provider
  dashboard, menu-bar extra, FSEvents auto-refresh, JSON persistence, quota
  notifications. See `AIUsageDashboard/README.md`.
