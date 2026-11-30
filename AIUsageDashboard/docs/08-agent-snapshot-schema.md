# 08 · Agent snapshot schema + `tokei` helper (#57)

Tokei exposes the quota data it already computes to orchestrating agents so they
can route work to an exact provider account without guessing from a label or path.
The v1 surface is read-only: the app atomically writes a snapshot and the bundled
`tokei` helper reads it.

## 1. Snapshot file

- **Path:** `~/Library/Application Support/AIUsageDashboard/agent-snapshot.json`
- **Writer:** `AgentSnapshotWriter`, after each `SyncEngine.refreshAll()` cycle.
- **Write contract:** atomic replacement; a reader sees the old complete file or the
  new complete file, never a torn intermediate file. `SecureFileWriter` creates the directory
  with mode 0700 and replaces files with mode 0600; JSON is compact.
- **Schema version:** `1`. The account additions are optional additive fields, not a
  breaking shape change.

### Security invariant

The file may contain percentages, token counts, timestamps, bounded status codes,
opaque account IDs, human labels, local profile paths, and allowlisted process
environment selectors. It must never contain a credential, token, cookie, bearer,
email address, raw provider identity, arbitrary diagnostic, or provider response.

`accountID` is a SHA-256-derived opaque provider-scoped key. A selector is addressing
data such as `{"env":{"CODEX_HOME":"/Users/me/.codex"}}`, not a shell program.

## 2. Two-account example

This is the account-aware subset of the two-Claude-account contract fixture from
the WP-6 research (`artifacts/t03/schema-after.json`); shown values are exact and
unrelated unchanged fields are omitted. IDs and values are deterministic synthetic
fixture data, not a claim about the current machine.

```jsonc
{
  "schemaVersion": 1,
  "generatedAt": "2026-09-17T02:16:40Z",
  "aggregateUtilizationPercent": 56,
  "providers": [
    {
      "id": "claude_code",
      "displayName": "Claude Code",
      "lastUpdated": "2026-09-17T02:16:39Z",
      "tokensToday": 553069448,
      "windows": [
        {
          "type": "session",
          "usedPercent": 9,
          "confidence": "official",
          "source": "api.anthropic.com/api/oauth/usage",
          "observedAt": "2026-09-17T02:14:00Z",
          "resetsAt": "2026-09-17T03:40:00Z"
        },
        {
          "type": "weekly",
          "usedPercent": 81,
          "confidence": "official",
          "source": "api.anthropic.com/api/oauth/usage",
          "observedAt": "2026-09-17T02:14:00Z",
          "resetsAt": "2026-09-21T01:59:59Z"
        },
        {
          "type": "perModel",
          "usedPercent": 81,
          "confidence": "official",
          "source": "api.anthropic.com/api/oauth/usage",
          "observedAt": "2026-09-17T02:14:00Z",
          "resetsAt": "2026-09-21T01:59:59Z"
        }
      ],
      "accounts": [
        {
          "id": "/Users/abhayp/.claude",
          "accountID": "claude_code:c99dd9a2310dcd8ac8bf64432cf3e2b91b51e9488e15ccffbdcc681be8792ec2",
          "label": "default",
          "selector": {
            "env": { "CLAUDE_CONFIG_DIR": "/Users/abhayp/.claude" }
          },
          "windows": [],
          "tokensToday": 0,
          "quota": {
            "status": "unknown",
            "reasonCode": "no_quota_reading"
          }
        },
        {
          "id": "/Users/abhayp/.claude-account-1",
          "accountID": "claude_code:41b5e8112aea16297b2abf8229b1c429ead077faecea1ea4f904ea26ee76a2e4",
          "label": "account-1",
          "selector": {
            "env": { "CLAUDE_CONFIG_DIR": "/Users/abhayp/.claude-account-1" }
          },
          "windows": [
            {
              "type": "session",
              "usedPercent": 9,
              "confidence": "official",
              "source": "api.anthropic.com/api/oauth/usage",
              "observedAt": "2026-09-17T02:14:00Z",
              "resetsAt": "2026-09-17T03:40:00Z"
            },
            {
              "type": "weekly",
              "usedPercent": 81,
              "confidence": "official",
              "source": "api.anthropic.com/api/oauth/usage",
              "observedAt": "2026-09-17T02:14:00Z",
              "resetsAt": "2026-09-21T01:59:59Z"
            },
            {
              "type": "perModel",
              "usedPercent": 81,
              "confidence": "official",
              "source": "api.anthropic.com/api/oauth/usage",
              "observedAt": "2026-09-17T02:14:00Z",
              "resetsAt": "2026-09-21T01:59:59Z"
            }
          ],
          "tokensToday": 553069448,
          "quota": {
            "status": "eligible",
            "usedPercent": 81,
            "headroomPercent": 19,
            "bindingWindowIndex": 1,
            "validUntil": "2026-09-17T02:26:40Z"
          }
        }
      ],
      "headlineAccountID": "claude_code:41b5e8112aea16297b2abf8229b1c429ead077faecea1ea4f904ea26ee76a2e4"
    },
    {
      "id": "codex",
      "displayName": "OpenAI Codex",
      "windows": [
        {
          "type": "weekly",
          "usedPercent": 31,
          "confidence": "official",
          "source": "Codex CLI rate_limits (pro plan, weekly window)",
          "observedAt": "2026-09-17T02:14:00Z",
          "resetsAt": "2026-09-21T05:26:47Z"
        }
      ],
      "accounts": [
        {
          "id": "/Users/abhayp/.codex",
          "accountID": "codex:a0aba5417af6496ff20d401d87bfb39c579039a08de804bbfe225a18e8c41e25",
          "label": "default",
          "selector": { "env": { "CODEX_HOME": "/Users/abhayp/.codex" } },
          "windows": [
            {
              "type": "weekly",
              "usedPercent": 31,
              "confidence": "official",
              "source": "Codex CLI rate_limits (pro plan, weekly window)",
              "observedAt": "2026-09-17T02:14:00Z",
              "resetsAt": "2026-09-21T05:26:47Z"
            }
          ],
          "tokensToday": 121521151,
          "quota": {
            "status": "eligible",
            "usedPercent": 31,
            "headroomPercent": 69,
            "bindingWindowIndex": 0,
            "validUntil": "2026-09-17T02:26:40Z"
          }
        }
      ],
      "headlineAccountID": "codex:a0aba5417af6496ff20d401d87bfb39c579039a08de804bbfe225a18e8c41e25"
    }
  ],
  "recommendation": {
    "routeTo": "codex",
    "avoid": [],
    "reason": "route to OpenAI Codex (tightest window 31%)",
    "target": {
      "provider": "codex",
      "accountID": "codex:a0aba5417af6496ff20d401d87bfb39c579039a08de804bbfe225a18e8c41e25",
      "selector": { "env": { "CODEX_HOME": "/Users/abhayp/.codex" } }
    },
    "avoidAccounts": [],
    "validUntil": "2026-09-17T02:26:40Z"
  }
}
```

## 3. Field reference

### Snapshot and provider

| Field | Meaning |
|---|---|
| `schemaVersion` | Wire shape version. Remains `1` for these optional additions. |
| `generatedAt` | When the app wrote the file, UTC ISO8601. |
| `providers[]` | Provider rows. |
| `aggregateUtilizationPercent` | Mean of applicable provider peaks; absent if none are computable. |
| `recommendation` | Shared routing decision; absent if no decision was publishable. |
| `providers[].id` | Stable provider ID such as `claude_code` or `codex`. |
| `displayName` | Human provider name. |
| `windows` | The provider headline account's public windows, or the provider windows when no account breakdown exists. |
| `tokensToday` | Tokens of new work today: input + output + cache writes + reasoning. Cache reads are **not** included (since issue #80; before, they were, and could make this 50x larger). For multi-account providers this is the sum. |
| `cacheReadTokensToday` | Cache-read tokens today, kept apart from `tokensToday`. Optional and additive: absent when unknown or from older apps. |
| `lastUpdated` | When that provider last synchronized. |
| `accounts` | Optional per-account rows. Providers without an account adapter omit it rather than emit an invented account. |
| `headlineAccountID` | Stable `accountID` whose trusted quota produced the provider headline. |

### Account

| Field | Meaning |
|---|---|
| `accounts[].id` | Legacy local locator, currently a profile path. It is retained for compatibility and is not a portable identity. |
| `accountID` | Opaque provider-scoped identity. Stable across machines when the adapter knows the provider identity; a `:local:` fallback is machine/path scoped. |
| `label` | Human label such as `default` or `account-1`; never use it as identity. |
| `windows` | This account's public quota windows. Empty means no computable window, not 0% use. |
| `tokensToday` | Tokens of new work attributed to this account today (cache reads excluded, as at provider level), when derivable. |
| `selector.env` | Allowlisted literal process environment map: one `CLAUDE_CONFIG_DIR` or `CODEX_HOME`. It may be absent. |
| `quota.status` | Bounded account state described below. |
| `quota.usedPercent` | Peak applicable window, even when an untrusted reading makes the decision unknown. |
| `quota.headroomPercent` | `100 - usedPercent`; emitted only for trusted, fresh, complete `eligible` decisions. |
| `quota.bindingWindowIndex` | Index into this account's emitted `windows` array that supplied `usedPercent`. |
| `quota.validUntil` | Latest instant at which this account decision may be used. Present only for eligible decisions. |
| `quota.reasonCode` | Bounded explanation for `unknown`: currently `no_quota_reading` or `untrusted_reading`. |

`quota.status` meanings:

| Code | Consumer meaning |
|---|---|
| `eligible` | Trusted, fresh, complete quota is usable until `validUntil`. |
| `expiredCredentials` | Credentials are known expired; reauthenticate with the provider CLI. |
| `cooldown` | Provider account is in a bounded cooldown state. |
| `disabled` | The account's quota path is disabled. |
| `requestFailed` | The most recent provider quota request failed. |
| `noQuotaSource` | This adapter has no supported account quota source. |
| `unknown` | No complete trusted decision is available; absence is not headroom. |

### Window

| Field | Meaning |
|---|---|
| `type` | `session`, `daily`, `weekly`, `fiveHour`, `monthly`, `credits`, `perModel`, or `lifetime`. |
| `usedPercent` | Used fraction, clamped to 0–100. |
| `resetsAt` | When the budget refills, if known. |
| `confidence` | `official`, `local_estimate`, or `unavailable`. |
| `source` | Bounded diagnostic source label. |
| `observedAt` | When the reading was taken; use this for reading freshness. |
| `label` | Optional provider display label for a bucket. |
| `bucketKey` | Optional stable identity separating multiple same-type buckets. |
| `windowSeconds` | Optional full duration, reported or inferred from a fixed-length window type. |
| `pace.state` | `ahead`, `onPace`, or `behind`, comparing used share with elapsed share. |
| `pace.elapsedPercent` | Elapsed share of the window, clamped to 0–100. |
| `pace.deltaPoints` | Used percent minus elapsed percent. Positive means faster consumption. |
| `forecast.kind` | String: writers emit `lastsToReset`, `runsOut`, `exhausted`, or `tooEarly`; readers preserve unknown future strings. |
| `forecast.runsOutAt` | UTC ISO8601 projection, present only for `runsOut`. |

Pace and forecast are computed at `generatedAt`; they do not refresh the provider reading.
Unknown duration/reset/used values omit both. A projection is `tooEarly` before 5% of
the window passes. Claude's `claude_extra_usage` credits are informational: never paced,
never an account's binding window, and excluded from routing, utilization totals/aggregates, and threshold alerts. Their bounded `source`
label carries USD, enabled/disabled and the recognized `out_of_credits` reason.

### Recommendation

| Field | Meaning |
|---|---|
| `routeTo` | Legacy provider projection of the target; absent or `null` means no target. |
| `avoid` | Provider IDs whose provider-level decision is over the avoid threshold. |
| `reason` | Human explanation, not an input for policy parsing. |
| `target.provider` | Provider ID for the exact account target. |
| `target.accountID` | Stable account identity to join against `providers[].accounts[]`. |
| `target.selector` | Verified literal process selector, when Tokei can publish one. |
| `avoidAccounts[]` | Exhausted sibling account references as `{provider, accountID}`. |
| `validUntil` | Expiry for `routeTo` and `target`. Consumers must reject the decision after it. |

To execute a target, pass `target.selector.env` as the environment dictionary to a
process-spawn API. Never concatenate a selector value into a shell command. A target
with no selector is advisory identity only; do not guess a path from its label.

## 4. Freshness and expiry

There are three different clocks:

1. `generatedAt` / reader-computed `ageSeconds`: file age.
2. `windows[].observedAt`: provider reading age.
3. `quota.validUntil` and `recommendation.validUntil`: decision expiry.

`SnapshotReader` always computes top-level `ageSeconds` and `stale` from its own
clock. File age over 600 seconds is stale; exactly 600 seconds is still fresh;
future clock skew clamps age to zero. It then applies the shared Foundation-only
recommendation validity helper. After `recommendation.validUntil`, the helper drops
`routeTo` and `target`, preserves historical windows/avoid data, and appends
`recommendation expired` to the reason. It never re-ranks.

The `get_route_recommendation` projection is always JSON and adds `generatedAt`,
`ageSeconds`, `validUntil`, and `stale`. Its `stale` is true if either the whole file
is stale or the recommendation has expired. `content[0].text` remains parseable JSON;
when the file itself is stale, `content[1]` may carry a human warning.

## 5. Compatibility and upgrades

- Optional fields are omitted when absent. Missing `accountID`, `selector`, `quota`,
  `headlineAccountID`, `target`, `avoidAccounts`, `validUntil`, `label`, or
  `bucketKey`, `windowSeconds`, `pace`, or `forecast` means unknown/unsupported, never a default value.
- Consumers must feature-detect `accountID` and `target`; `schemaVersion == 1` alone
  does not prove the producer is account-aware.
- `accounts[].id` keeps its legacy path meaning. Do not silently reinterpret it as an
  opaque identity.
- New readers accept legacy 0.8.0 snapshots with none of the additions and accept
  unknown fields from newer additive writers.
- Old Swift helpers decode new keys but discard them when they re-encode. An older
  helper in front of a newer app is therefore a **lossy proxy**.
- Ship the helper and app together. Updating only the app can make the raw file
  account-aware while MCP output from the old helper is not.

## 6. `tokei` helper and MCP

The standalone helper is bundled at `Tokei.app/Contents/Helpers/tokei`. It compiles
the shared Foundation-only schema/expiry source directly and does not link the app
framework.

```sh
tokei status
tokei status --json
tokei mcp
tokei guard --provider codex --min-headroom 15
tokei version
```

Missing, unreadable, and malformed snapshots exit 3, 4, and 5 respectively for
`status`; stale reads still exit 0 and identify themselves. `TOKEI_SNAPSHOT_PATH`
may point the helper at a fixture. `status --json` remains pretty-printed; the snapshot
file and MCP text are compact.

The newline-delimited JSON-RPC server exposes three read-only tools:

| Tool | Result in `content[0].text` |
|---|---|
| `get_usage` | Snapshot with reader-side `stale` and `ageSeconds`; optional `provider` filters to one known provider ID. Optional `detail: "summary"` returns metadata plus `providers: [{id, summary}]`, one plain line per provider. Omit `detail` for the full documented snapshot. |
| `get_route_recommendation` | Flat recommendation plus `generatedAt`, `ageSeconds`, `validUntil`, and `stale`. |
| `get_burn_opportunities` | `{available, generatedAt, stale, expiring}` with expiring-window fields and one `advice` line each, soonest first. No input arguments. Stale data returns an empty list. |

All tools publish a title and read-only, idempotent, closed-world annotations.
The handshake echoes a supported revision (`2025-06-18`, `2025-03-26`, `2024-11-05`),
otherwise selects `2025-06-18`. Only that newest revision publishes `outputSchema`
and successful `structuredContent`; the equivalent compact JSON text block remains
for all clients. Invalid provider IDs/types and extra arguments return `-32602`.
A filtered usage response omits the cross-provider aggregate, recommendation and game totals; its burn windows belong only to the selected provider.
Summary output is for quick reporting, not executable account routing. Use the full
snapshot or the recommendation tool to check account eligibility and validity.
Null optional fields are omitted. Required arrays (`providers`, `windows`, `avoid`,
`expiring`) stay present even when empty. Structured output duplicates the JSON text
on the newest protocol revision as required by the existing MCP contract.
The server performs no network or credential access, and closed stdout exits cleanly.
For compatibility, `tokei mcp` ignores extra arguments unless the first is `install` or
`uninstall`, which select the configuration commands.

`tokei guard [--provider P] [--min-headroom N]` prints one line and exits 0 for
fresh eligible headroom at least N (default 15), 1 below N, 69 for stale, missing,
expired, or unavailable quota, and 64 for bad arguments. Without `--provider` it
uses the recommended provider/account and requires an unexpired recommendation.
Providers with account rows use `quota.status == eligible`, unexpired `quota.validUntil`,
and a fresh official binding reading. Providers without account rows use their provider-level
rate windows: all must be official, observed within the snapshot's 600-second validity
(with up to 60 seconds of future clock skew), and not past a reported reset. Their headroom
is `100 - max(usedPercent)`. `claude_extra_usage` is informational and never binds the check.
Missing/stale/unconfirmed readings return 69 with the failed check named in the message.
The same rule applies to an explicit provider and a provider-only `recommendation.routeTo`.
The command never refreshes quota or contacts a provider.

## Burn signals (additive v1)

Feature-detect the optional `burn` block. Old v1 snapshots without it still decode.
The writer computes `burn.expiring` from `ExpiringHeadroomFinder`: trusted flat-rate
plan windows with at least 25% unused, resetting within 90 minutes (session/5-hour),
3 hours (daily), 24 hours (weekly), or 3 days (monthly). Known reading age must be at
most 30 minutes. Per-account providers contribute eligible accounts, without copying
the headline a second time. Credits, per-model and lifetime windows never qualify.

Each entry contains `provider`, `providerName`, optional opaque `accountID`, `type`,
optional `label`, `usedPercent`, `unusedPercent`, `resetAt`, and optional `observedAt`.
Entries are ordered by soonest reset. The helper removes passed resets and expired
readings before offering work; a stale snapshot offers no burn opportunities.
Unknown reading age remains unknown, as in the shared finder.
The burn tool's additive `available` flag is false when the snapshot has no burn block,
and true when the block exists, even if no window currently qualifies. Feature-detect
this field when using an older helper.

When the writer receives a `BurnSnapshot`, the block also contains
`streak: {current, todayHit}` and `today: {valueUSD?, goal?, progress?}`.
`goal` is `{unit: "usd" | "tokens", target}`. `valueUSD` is API-equivalent value,
not extra money spent. `progress` is a ratio (1 is the goal, 2 is double).
Without the game input, `streak` and `today` are absent; `expiring` is still present.

## 7. Registration

Open **Settings → Connect agents**. Each client row says whether it is detected
or connected; Connect and Disconnect use the same implementation as the commands
below. Install the client first if it is not detected. The command installer adds
a symlink in `~/.local/bin` and prints a shell PATH hint when needed.

```sh
/Applications/Tokei.app/Contents/Helpers/tokei install
tokei mcp install --client all --dry-run
tokei mcp install --client claude
tokei mcp install --client codex
tokei mcp install --client cursor
tokei mcp uninstall --client all
tokei burn
```

`--client` defaults to `all`, which skips undetected clients. A selected missing
client reports how to install it. `--dry-run` only prints the proposed command or
Cursor file change; it never runs a client or writes configuration.

The server name is `tokei`, running `<absolute path of the current helper> mcp`.
Claude Code uses `claude mcp add --scope user tokei -- <helper> mcp`; Codex uses
`codex mcp add tokei -- <helper> mcp`. Commands are found on PATH, in `~/.local/bin`,
`/opt/homebrew/bin`, or `/usr/local/bin`. A matching registration is left alone;
a different registration in Claude Code, Codex or Cursor is kept with a request to disconnect first.
Claude matching requires user scope. A local registration must be removed in its original
folder with `claude mcp remove tokei -s local` before connecting in user scope.
Tokei preserves the user's environment; it never invents CLAUDE_CONFIG_DIR or CODEX_HOME.
For GUI launches it adds the found client directory and fallback directories to the child PATH.
The client confirms each write before Tokei reports success. Uninstall removes
only the `tokei` server. Other servers stay in place.

Cursor merges `~/.cursor/mcp.json`, preserving all other servers and top-level
keys. Invalid JSON is refused. The original file is backed up once as `mcp.json.bak`,
and replacements are atomic with owner-only permissions. A symlinked mcp.json stays a
symlink: Tokei resolves its target, stages beside that target and renames there. The
backup is an independent copy of the original bytes, never a copied link. Repeated installs are
unchanged. This is the only client file Tokei edits directly.

Connect and command installation refuse a helper on a mounted volume or in App Translocation;
move Tokei to Applications, then retry. Settings omits shell PATH advice; the terminal
installer prints the hint when its directory is absent from PATH.

`tokei install --force` can replace an existing command file or symlink; it refuses
to replace a directory. Without `--force`, a different target is kept.
`tokei burn` prints up to eight expiring windows plus a count of any further windows,
and today's goal and streak when available. Old helpers/apps may lack burn signals;
that means unavailable information, never unused capacity.

## Out of scope

Write-back, per-agent run logging, a wake-the-app refresh, HTTP transport, and an
`.mcpb` bundle remain outside v1.
