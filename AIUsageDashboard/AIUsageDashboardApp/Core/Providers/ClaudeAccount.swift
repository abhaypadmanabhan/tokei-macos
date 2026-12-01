import Foundation

/// Small stamp cache for the nonsecret identity subset of Claude config files. Discovery still
/// enumerates roots on every refresh, but unchanged metadata does not cause config JSON rereads.
public final class ClaudeAccountMetadataCache: @unchecked Sendable {
    private let cache = FileMetadataCache<String>()

    public init() {}

    fileprivate func identity(at url: URL, fileManager: FileManager) -> String? {
        cache.value(at: url, fileManager: fileManager) {
            ClaudeAccount.accountUUID(inConfigAt: url, fileManager: fileManager)
        }
    }
}

/// One Claude Code account — one **Anthropic identity**, not one config directory.
///
/// Claude Code roots have separate session logs. Roots signed in to the same identity
/// are grouped by the account UUID from Claude Code's config metadata.
public struct ClaudeAccount: Sendable, Equatable, Identifiable, Hashable {
    /// The canonical `CLAUDE_CONFIG_DIR` for this identity — the value a caller exports to
    /// address it. When one identity owns several directories, `discover()` picks this one;
    /// see `canonicalDirectory(among:)` for the rule.
    public let configDirectory: URL
    /// The identity's other config directories. Their session logs count toward this account.
    public let additionalDirectories: [URL]
    /// `oauthAccount.accountUuid` from the config JSON — the Anthropic account this
    /// directory is signed in to. `nil` when it could not be read (never signed in, config
    /// absent or malformed), which is why an unreadable identity is **never** merged with
    /// another: unknown is not a value two directories can share.
    public let accountUUID: String?
    /// Whether the canonical directory is the default (`~/.claude`) one, which is the one
    /// addressed when `CLAUDE_CONFIG_DIR` is unset.
    public let isDefault: Bool

    public var id: String { configDirectory.path }

    /// Provider-scoped stable identity used by the public agent contract.
    public var accountID: String {
        if let accountUUID {
            return ProviderAccountNormalizer.stableID(
                providerID: .claudeCode,
                quotaIdentity: accountUUID
            )
        }
        return ProviderAccountNormalizer.localID(
            providerID: .claudeCode,
            canonicalRoot: configDirectory
        )
    }

    /// A selector from an actually present profile. The canonical path remains the legacy
    /// id even when a usable sibling is the only profile left on disk.
    public func selector(fileManager: FileManager = .default) -> AccountSelector? {
        configDirectories.compactMap {
            AccountSelector.verified(
                environmentKey: "CLAUDE_CONFIG_DIR",
                root: $0,
                fileManager: fileManager
            )
        }.first
    }

    public init(
        configDirectory: URL,
        additionalDirectories: [URL] = [],
        accountUUID: String? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.configDirectory = configDirectory.standardizedFileURL
        self.additionalDirectories = additionalDirectories.map(\.standardizedFileURL)
        self.accountUUID = accountUUID
        self.isDefault = self.configDirectory.path
            == home.appendingPathComponent(Self.defaultDirectoryName, isDirectory: true)
            .standardizedFileURL.path
    }

    /// Every config directory this identity owns, canonical first.
    public var configDirectories: [URL] { [configDirectory] + additionalDirectories }

    /// Short human label: `"default"`, or the suffix of a `.claude-*` directory
    /// (`.claude-account-2` → `"account-2"`). Falls back to the directory name. It names the
    /// **canonical** directory, so an identity signed in from two of them is labelled by the
    /// one you would export — `additionalDirectories` is where the rest are.
    public var label: String {
        isDefault ? "default" : Self.label(of: configDirectory)
    }

    /// Where this account's session logs live — one entry per config directory it owns,
    /// canonical first. Plural because an identity signed in from two directories did its
    /// work in both, and both sets of logs are its own.
    public var projectsDirectories: [URL] {
        configDirectories.map { $0.appendingPathComponent("projects", isDirectory: true) }
    }

    // MARK: - Discovery

    /// Every account on this machine, **deduplicated by identity**: the default directory,
    /// plus any sibling `~/.claude-*` directory that actually holds session logs, grouped so
    /// that directories signed in to the same Anthropic account come back as one entry.
    ///
    /// The `projects/` requirement is what distinguishes an account from the other
    /// `.claude-*` entries in a home directory — `~/.claude-worktrees` is a worktree
    /// scratch area, not a fourth account, and must not be counted as one.
    ///
    /// Grouping is by `oauthAccount.accountUuid`, read from disk. Directories whose identity
    /// cannot be read stay separate — see `accountUUID`. Order is the directory order the
    /// old discovery returned (default first, then siblings by label), taken from each
    /// group's first directory, so a machine with no duplicates sees exactly what it saw
    /// before.
    public static func discover(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        registeredRoots: [URL] = [],
        inheritedRoot: URL? = nil,
        fileManager: FileManager = .default,
        metadataCache: ClaudeAccountMetadataCache? = nil
    ) -> [ClaudeAccount] {
        let contents = (try? fileManager.contentsOfDirectory(
            at: home,
            includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []

        let siblings = contents
            .filter { url in
                let name = url.lastPathComponent
                guard name.hasPrefix(defaultDirectoryName + "-") else { return false }
                var isDirectory: ObjCBool = false
                let projects = url.appendingPathComponent("projects", isDirectory: true)
                guard fileManager.fileExists(atPath: projects.path, isDirectory: &isDirectory) else {
                    return false
                }
                return isDirectory.boolValue
            }
            .sorted { label(of: $0) < label(of: $1) }

        // The default directory is listed even when it does not exist. Explicit nondefault
        // roots are live registrations, not synthetic defaults, and disappear on refresh
        // once their directory is removed.
        let defaultRoot = home.appendingPathComponent(defaultDirectoryName, isDirectory: true)
        let explicitRoots = ([inheritedRoot].compactMap { $0 } + registeredRoots).filter { root in
            if root.standardizedFileURL.path == defaultRoot.standardizedFileURL.path { return true }
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
        let directories = [defaultRoot] + siblings + explicitRoots

        return group(
            directories,
            home: home,
            fileManager: fileManager,
            metadataCache: metadataCache
        )
    }

    /// Folds config directories into one account per identity, preserving input order.
    static func group(
        _ directories: [URL],
        home: URL,
        fileManager: FileManager = .default,
        metadataCache: ClaudeAccountMetadataCache? = nil
    ) -> [ClaudeAccount] {
        let normalized = ProviderAccountNormalizer.normalize(
            providerID: .claudeCode,
            candidates: directories.map { directory in
                ProviderAccountNormalizer.Candidate(
                    root: directory,
                    label: directory.standardizedFileURL.path
                        == home.appendingPathComponent(defaultDirectoryName).standardizedFileURL.path
                        ? "default"
                        : label(of: directory),
                    quotaIdentity: accountUUID(
                        of: directory,
                        fileManager: fileManager,
                        metadataCache: metadataCache
                    ),
                    selector: AccountSelector.verified(
                        environmentKey: "CLAUDE_CONFIG_DIR",
                        root: directory,
                        fileManager: fileManager
                    )
                )
            }
        )

        return normalized.map { descriptor in
            let group = descriptor.profiles.map(\.root)
            let canonical = canonicalDirectory(among: group, home: home)
            return ClaudeAccount(
                configDirectory: canonical,
                additionalDirectories: group.filter {
                    $0.standardizedFileURL.path != canonical.standardizedFileURL.path
                },
                accountUUID: group.compactMap {
                    accountUUID(
                        of: $0,
                        fileManager: fileManager,
                        metadataCache: metadataCache
                    )
                }.first,
                home: home
            )
        }
    }

    /// Which of an identity's directories a caller should export as `CLAUDE_CONFIG_DIR`.
    ///
    /// `~/.claude` when it is a member: it is the directory Claude Code uses with no
    /// environment variable set, so it addresses this account from any shell, including ones
    /// that never learned about the others. Otherwise the **first directory in discovery
    /// order** — default first, then siblings by label.
    ///
    static func canonicalDirectory(among directories: [URL], home: URL) -> URL {
        let defaultPath = home.appendingPathComponent(defaultDirectoryName, isDirectory: true)
            .standardizedFileURL.path
        if let defaultDirectory = directories.first(where: {
            $0.standardizedFileURL.path == defaultPath
        }) {
            return defaultDirectory
        }
        return directories.first ?? home.appendingPathComponent(defaultDirectoryName, isDirectory: true)
    }

    // MARK: - Identity

    /// The Anthropic account a config directory is signed in to, or `nil` if that cannot be
    /// established. Reads only `oauthAccount.accountUuid`; the rest of the file — including
    /// the email address and the organization — is not this type's business.
    static func accountUUID(
        of directory: URL,
        fileManager: FileManager = .default,
        metadataCache: ClaudeAccountMetadataCache? = nil
    ) -> String? {
        for url in configFileCandidates(for: directory) {
            let identity: String?
            if let metadataCache {
                identity = metadataCache.identity(at: url, fileManager: fileManager)
            } else {
                identity = accountUUID(inConfigAt: url, fileManager: fileManager)
            }
            if let identity { return identity }
        }
        return nil
    }

    fileprivate static func accountUUID(
        inConfigAt url: URL,
        fileManager: FileManager
    ) -> String? {
        ClaudeConfigIdentity.read(at: url, files: fileManager)
    }

    /// Where Claude Code keeps the config JSON holding `oauthAccount`, in the order to try.
    ///
    /// With `CLAUDE_CONFIG_DIR` set it lives *inside* the directory, as `<dir>/.claude.json`.
    /// With it unset — the default account — it lives beside it, as `~/.claude.json`. Both
    /// shapes are checked rather than branching on `isDefault`, because a directory can be
    /// addressed either way and only one of the two files will exist.
    static func configFileCandidates(for directory: URL) -> [URL] {
        let standardized = directory.standardizedFileURL
        return [
            standardized.appendingPathComponent(".claude.json", isDirectory: false),
            standardized.deletingLastPathComponent()
                .appendingPathComponent(standardized.lastPathComponent + ".json", isDirectory: false)
        ]
    }

    // MARK: - Internals

    static let defaultDirectoryName = ".claude"

    /// `label` before an account exists — discovery sorts directories by it.
    private static func label(of directory: URL) -> String {
        let name = directory.lastPathComponent
        let prefix = defaultDirectoryName + "-"
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }
}
