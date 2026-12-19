# Tokei

Tokei is a Mac menu bar app that reads local AI tool logs and plan quotas, and tells you which paid plan is going to waste.

<!-- Walkthrough preview: TOK-270 owns the media and embed in this spot. -->

## Requirements and download

macOS 14 Sonoma or later ([project specification](AIUsageDashboard/project.yml)). Downloads target Apple silicon, M1 or newer ([release packaging](AIUsageDashboard/scripts/make-dmg.sh)); no Intel download is provided.

[Download the latest release](https://github.com/abhaypadmanabhan/tokei-macos/releases/latest).

## Supported providers

Quota is the allowance used before a plan resets. Local readings need readable history. Estimated cost is not your subscription bill.

| Provider | What Tokei reads | Sign-in needed? |
| --- | --- | --- |
| Claude Code | Local tokens; default-profile five-hour/weekly quota, blank until opted in. | No for logs; yes in Claude Code for quota. |
| OpenAI Codex | Local tokens, estimated cost, saved quota; live quota through Codex CLI. | No for logs; yes in Codex for live quota. |
| Cursor | Local plan; online tokens/quota when enabled. Encrypted desktop sign-in can block usage; CLI sign-in supplies monthly limits. | Yes for online readings. |
| Cline / Cline Pass | Local tokens and recorded cost; no live quota. | No. |
| Antigravity | Local tokens/estimated cost where available; model limits from the running app when enabled. | Yes in Antigravity for limits. |
| OpenCode / OpenCode Go | Local tokens/recorded cost; optional Go quota. | No for logs; Go API key for quota. |
| GitHub Copilot | Local session tokens/estimated cost; optional personal billing counts/dollars, no allowance percentage. Organization-paid billing unsupported. | No for logs; GitHub token for billing. |
| Grok / SuperGrok | Local tokens from completed Grok Build turns. Optional SuperGrok quota shared with Cursor Super is counted once. | Only for online quota. |
| Gemini | Detection only; no tokens/cost. Subscription limits unsupported. | No; sign-in cannot enable limits. |

## Get your first reading

1. Download the disk image, open it, copy Tokei to Applications, and open Tokei.
2. Use a supported tool once on this Mac. Click Tokei in the menu bar for usage; open the dashboard for details.
3. For Claude quota, open **Settings > Live quota > Claude Code > Turn on plan usage** and confirm. Send a message in Claude Code, then refresh Tokei. This adds a command to the default profile, preserving its user status line. **Turn off** restores it. Project or managed status lines can prevent updates.
4. Enable other providers in **Settings > Live quota** using their tool sign-in. Copilot needs a personal GitHub fine-grained token with **Plan: Read-only**; Go needs its API key. Save these in the matching row. Keep Antigravity running.

Blank quota is not zero usage. Follow the provider’s setup or sign-in message.

## Additional accounts

Open **Settings → Add account**. Choose Claude Code or Codex, enter the profile name and follow the instructions to scan an existing local profile. Claude Code shows live plan limits for the default profile. Additional Codex profiles use the limits saved in their session logs.

For Antigravity, select the profile’s **conversations** folder. Tokei combines local history without adding another online quota. Removing a folder from the list leaves the files on disk.

## Privacy

Tokei reads local logs, databases and usage counters. It saves usage totals, models, quota readings and parse caches on this Mac. No conversation text is stored.

Enabled online readers send credentials to their provider’s usage/billing service. Codex uses its CLI; Antigravity connects locally; Claude uses its status line. Pasted GitHub/Go keys stay in Tokei’s macOS Keychain; **Remove** deletes them. Other tools’ credentials stay in their source storage. Public model prices and GitHub updates also use the network. [Credential policy](AIUsageDashboard/docs/10-credential-policy.md).

## Command line

Install the bundled helper with `/Applications/Tokei.app/Contents/Helpers/tokei install` and follow its PATH instructions.
Run `tokei limits --json` for quota windows and freshness; it exits with code 69 when no current reading is available.

## Route parallel work

Connect an MCP client in Settings or start the bundled helper with `tokei mcp`. Call `get_route` with `{"workers":3}` to request three suggestions. Match `parallel.rowIDs` to the returned rows and queue `parallel.unassigned` tasks. Check the active account before starting a job. Tokei suggests one ready plan per provider and never reserves capacity or launches workers.

## Report a bug

[Open a GitHub issue](https://github.com/abhaypadmanabhan/tokei-macos/issues/new) with your macOS version, Tokei version, provider, and steps to reproduce. Leave out credentials and conversation text.
