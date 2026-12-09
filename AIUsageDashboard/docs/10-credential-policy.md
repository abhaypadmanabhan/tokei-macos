# 10 — Credential-handling policy

Applies to every connector that touches a credential: a key the person pastes into
Settings, or another app's session token that Tokei reads (Gemini or Grok CLI credentials,
a Cursor CLI sign-in, or Antigravity's local CSRF token). A new connector
that reads or sends a credential must meet every rule below before it merges. Issue #14.

## Rules

1. **Where a credential may live.** In memory for the length of one request, or in Tokei's
   own Keychain service (`Keychain.service`) through `SecretStore`. Never in
   `usage-store.json`, any cache file, UserDefaults, the agent snapshot, CLI or MCP output,
   share cards, or logs. Another app's token is read where that app keeps it, on each
   refresh, and is not copied into Tokei's Keychain.
2. **How Tokei's Keychain stores it.** `Keychain.save` writes to the data-protection
   keychain (`kSecUseDataProtectionKeychain`), which enforces
   `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`; it upserts (add, or update on
   `errSecDuplicateItem`) and writes the attribute on both paths. A sign-in saved earlier in
   the login keychain is read as a fallback, copied to the data-protection keychain, and
   deleted from the login keychain after the copy succeeds. If the Mac blocks the copy,
   Tokei keeps the older entry and waits for a successful move before using it.
   Lookups never filter on accessibility. Never set `kSecAttrSynchronizable`.
   Signed release builds require the protected Keychain. Ad-hoc development builds
   can use the login Keychain when macOS reports a missing entitlement.
   `KeychainPolicyTests` exercises save, replace, move and delete in a throwaway service.
3. **Where it may be sent.** Only to the provider's own HTTPS host, as a fixed URL in code,
   through `UsageHTTPSession` (ephemeral, no URL or cookie cache, redirects only to the same
   HTTPS host and port), with the server's certificate pinned. Pinning means the session's
   trust check accepts only a listed SHA-256 hash of the server's public key (SPKI), with at
   least one backup pin for the provider's next key, on top of normal system trust; a host
   that is merely valid for a system-trusted CA is not enough. A connector that sends
   another app's token may not merge without pins and a test that a wrong key is refused.
   No third-party relays, no hosts read from config. A network read that sends a
   credential stays behind a Settings switch. The switch is off by default unless
   `ProviderMetadata.networkDefaultsOn` lists it (today only Gemini); a new entry there is
   a product decision for Abhay, not a connector detail.
4. **What may be logged.** Nothing token-adjacent: not the token, a prefix of it, its length,
   the `Authorization` or `Cookie` header, the request body, or a response body that echoes
   either. Warnings say which provider failed and why in words, never with the value.
5. **Release requirements.** Credential-reading builds ship only hardened-runtime,
   Developer ID signed and notarized (Release config, `project.yml`), so another process
   cannot inject a library and read tokens Tokei holds. A passing build, test and lint gate
   does not show this; the release artifact itself must pass these checks before it is
   promoted to `main` or published:

   ```sh
   TOKEI_VERIFY_KEYCHAIN_PROFILE=1 bash scripts/verify-app.sh dist/Tokei.app   # every nested item: same Team ID, runtime, timestamp
   codesign -dvv dist/Tokei.app 2>&1 | grep -E 'flags=.*runtime|Authority=Developer ID Application|TeamIdentifier=A47GG9FV27'
   spctl -a -t exec -vv dist/Tokei.app         # expect: accepted, source=Notarized Developer ID
   ```

   All three lines of the `grep` must print. The privacy policy names each credential a
   shipped connector reads, where it is sent, and whether it is stored in the Keychain or kept only in memory.

## Known limits (checked 2026-12-01)

- **Developer ID provisioning.** Release signing requires the profile named
  `Tokei Developer ID` for bundle ID `ai.padzy.tokei` on team `A47GG9FV27`.
  Install the profile in Xcode and run `TOKEI_RELEASE=1 bash scripts/build-app.sh`.
  Xcode embeds the profile. The final signing pass preserves the app’s entitlements,
  and the release check verifies the profile and group. Ad-hoc tests cannot prove
  macOS enforces the accessibility class in a provisioned app.
- **Existing connectors are not pinned yet.** Cursor
  (`api2.cursor.sh`), Gemini (`oauth2.googleapis.com`, `cloudcode-pa.googleapis.com`), Grok
  (`cli-chat-proxy.grok.com`), GitHub (`api.github.com`) and OpenCode (`opencode.ai`)
  rely on fixed hosts, system trust and the redirect guard. They predate rule 3's pinning
  and must gain pins before any new token-reading connector ships. Antigravity talks to a
  local language server on `127.0.0.1` and needs its own rule.
- **Release check (2026-12-01).** The installed 0.14.0 build passes the `codesign` and
  `spctl` checks above. It predates the Keychain provisioning requirement (`flags=0x10000(runtime)`, Developer ID Application, Team
  A47GG9FV27, `source=Notarized Developer ID`).
