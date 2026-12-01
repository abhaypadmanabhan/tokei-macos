# 10 — Credential-handling policy

Applies to every connector that touches a credential: a key the person pastes into
Settings, or another app's session token that Tokei reads (Claude's OAuth token, Gemini's
`oauth_creds.json`, Cursor's session JWT, Antigravity's local CSRF token). A new connector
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
   deleted from the login keychain only after the copy succeeds, so no sign-in is lost.
   Lookups never filter on accessibility. Never set `kSecAttrSynchronizable`. A build that
   lacks the keychain entitlement gets `errSecMissingEntitlement` (-34018) and keeps using
   the login keychain (see Known limits). Locked by `KeychainPolicyTests`, which save,
   replace, move and delete real items in a throwaway service.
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
   bash scripts/verify-app.sh dist/Tokei.app   # every nested item: same Team ID, runtime, timestamp
   codesign -dvv dist/Tokei.app 2>&1 | grep -E 'flags=.*runtime|Authority=Developer ID Application|TeamIdentifier=A47GG9FV27'
   spctl -a -t exec -vv dist/Tokei.app         # expect: accepted, source=Notarized Developer ID
   ```

   All three lines of the `grep` must print. The privacy policy names each credential a
   shipped connector reads, where it is sent, and that it is not stored.

## Known limits (checked 2026-12-01)

- **Accessibility is enforced only with an entitlement.** Tokei has no entitlements file or
  provisioning profile, so the data-protection keychain refuses it with
  `errSecMissingEntitlement` (-34018) and it keeps using the login keychain, which accepts
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and ignores it. Until then an item is
  guarded by the login keychain's per-app access list (another app must ask the person),
  and the login keychain does not sync to iCloud. The code already moves every sign-in
  over once the entitlement is present; adding it needs a provisioning profile with an
  application identifier and a `keychain-access-groups` entitlement in `project.yml`.
  `KeychainPolicyTests.testStoredItemIsWhenUnlockedThisDeviceOnly` skips until then.
- **Existing connectors are not pinned yet.** Claude (`api.anthropic.com`), Cursor
  (`cursor.com`), Gemini (`oauth2.googleapis.com`, `cloudcode-pa.googleapis.com`), Grok
  (`cli-chat-proxy.grok.com`), GitHub (`api.github.com`) and OpenCode (`opencode.ai`)
  rely on fixed hosts, system trust and the redirect guard. They predate rule 3's pinning
  and must gain pins before any new token-reading connector ships. Antigravity talks to a
  local language server on `127.0.0.1` and needs its own rule.
- **Release check (2026-12-01).** The installed 0.14.0 build passes the `codesign` and
  `spctl` checks above (`flags=0x10000(runtime)`, Developer ID Application, Team
  A47GG9FV27, `source=Notarized Developer ID`).
