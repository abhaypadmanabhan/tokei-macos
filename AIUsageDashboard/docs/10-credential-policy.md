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
2. **How Tokei's Keychain stores it.** `Keychain.save` upserts (add, or update on
   `errSecDuplicateItem`) and writes `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` on both
   paths, so an older item gains it on its next save. Lookups never filter on accessibility,
   so an older item stays readable and removable. Never set `kSecAttrSynchronizable`.
   Locked by `KeychainPolicyTests`.
3. **Where it may be sent.** Only to the provider's own HTTPS host, as a fixed URL in code,
   through `UsageHTTPSession` (ephemeral, no URL or cookie cache, redirects only to the same
   HTTPS host and port). No third-party relays, no hosts read from config. A network read
   that sends a credential stays behind a Settings switch. The switch is off by default
   unless `ProviderMetadata.networkDefaultsOn` lists it (today only Gemini); a new entry
   there is a product decision for Abhay, not a connector detail.
4. **What may be logged.** Nothing token-adjacent: not the token, a prefix of it, its length,
   the `Authorization` or `Cookie` header, the request body, or a response body that echoes
   either. Warnings say which provider failed and why in words, never with the value.
5. **Release requirements.** Credential-reading builds ship only hardened-runtime,
   Developer ID signed and notarized (Release config, `project.yml`), so another process
   cannot inject a library and read tokens Tokei holds. The privacy policy names each
   credential a shipped connector reads, where it is sent, and that it is not stored.

## Known limits (checked 2026-12-01)

- **Accessibility is not enforced yet.** Tokei has no entitlements file or provisioning
  profile, so it uses the file-based login keychain. On a throwaway item, that keychain
  accepted `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and returned no accessibility on
  read-back; the data-protection keychain refused the add with `errSecMissingEntitlement`
  (-34018). Today an item is guarded by the file keychain's per-app access list (another app
  must ask the person) and the login keychain does not sync to iCloud. Enforcing the rule
  needs a provisioning profile with an application identifier, then a move to the
  data-protection keychain with a one-time copy of existing items.
- **No certificate pinning.** Rule 3 relies on fixed hosts, system trust and the redirect
  guard. Pinning would break whenever a provider rotates its certificate chain.
