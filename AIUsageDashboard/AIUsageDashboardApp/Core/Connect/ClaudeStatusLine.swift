import Foundation

/// The default Claude Code profile's opt-in. The registration lives in Claude's settings
/// so a status line replaced outside Tokei immediately stops being a quota source.
public struct ClaudeStatusLine: Sendable {
    public enum Status: Equatable, Sendable {
        case off
        case waiting
        case received(Date)
        case reconnect
        case unavailable
    }

    enum SetupError: LocalizedError {
        case noAccount, invalidSettings, settingsChanged, missingHelper, invalidReadingsDirectory

        var errorDescription: String? {
            switch self {
            case .noAccount: return "Sign in to Claude Code first, then try again."
            case .invalidSettings: return "Open Claude Code’s user settings and check its status line, then try again."
            case .settingsChanged: return "Claude Code settings changed. Try again to keep the latest settings."
            case .missingHelper: return "Tokei’s helper is missing. Reinstall Tokei and try again."
            case .invalidReadingsDirectory: return "Tokei couldn’t open its private folder for Claude plan usage."
            }
        }
    }

    private let home: URL
    private var files: FileManager { .default }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.standardizedFileURL
    }

    var configDirectory: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    private var settingsURL: URL { configDirectory.appendingPathComponent("settings.json") }
    var readingsDirectory: URL {
        home.appendingPathComponent("Library/Application Support/AIUsageDashboard/claude-statusline", isDirectory: true)
    }

    public func status() -> Status {
        do {
            guard let registration = try settings().registration else { return .off }
            guard registration.home == home.path, registration.matches(accountID),
                  files.isExecutableFile(atPath: registration.helper) else { return .reconnect }
            if let reading = reading(registration) { return .received(reading.observedAt) }
            return .waiting
        } catch {
            return .unavailable
        }
    }

    public func enable(helper: URL) throws {
        guard files.isExecutableFile(atPath: helper.path) else { throw SetupError.missingHelper }
        guard let accountID else { throw SetupError.noAccount }
        var settings = try settings()
        let old = settings.registration
        if let old, old.home == home.path, old.matches(accountID), old.helper == helper.path { return }
        let previous = old.map(\.previousCommand) ?? settings.command
        let next = ClaudeStatusRegistration(helper: helper.path, home: home.path, id: UUID(),
                                identity: ClaudeStatusRegistration.fingerprint(accountID), previousCommand: previous)
        try files.createDirectory(at: readingsDirectory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try checkReadingsDirectory()
        try files.createDirectory(at: configDirectory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        settings.setCommand(next.command)
        try save(settings)
        if let old { try? files.removeItem(at: readingURL(old.id)) }
    }

    public func disable() throws {
        var settings = try settings()
        guard let registration = settings.registration else { return }
        settings.setCommand(registration.previousCommand)
        try save(settings)
        try? files.removeItem(at: readingURL(registration.id))
        try? files.removeItem(at: wastePreferenceURL)
    }

    private var wastePreferenceURL: URL { readingsDirectory.appendingPathComponent("show-waste") }

    public var showsWaste: Bool {
        (try? Data(contentsOf: wastePreferenceURL)) == Data("true".utf8)
    }

    public func setShowsWaste(_ enabled: Bool) throws {
        var settings = try settings()
        guard let registration = settings.registration, registration.home == home.path,
              registration.matches(accountID) else { throw SetupError.settingsChanged }
        // Upgrade old wrappers while preserving the original command and reading identity.
        settings.setCommand(registration.command)
        try save(settings)
        try checkReadingsDirectory()
        try Data((enabled ? "true" : "false").utf8).write(to: wastePreferenceURL, options: .atomic)
    }

    public func showsWaste(registrationID: UUID, configOverride: String?) -> Bool {
        guard showsWaste, let registration = try? settings().registration else { return false }
        return registration.id == registrationID && registration.home == home.path
            && registration.matches(accountID) && registration.matches(accountID(for: configOverride))
    }

    /// Called by the bundled status-line executable. A replaced entry, changed account,
    /// or invocation from another profile cannot publish to the active registration.
    public func capture(
        _ data: Data, registrationID: UUID,
        configOverride: String?, now: Date = Date()
    ) throws {
        let identity = accountID(for: configOverride)
        guard let registration = try settings().registration, registration.id == registrationID,
              registration.home == home.path, registration.matches(identity), data.count <= 1_048_576,
              let payload = try? JSONDecoder().decode(ClaudeStatusPayload.self, from: data),
              let rates = payload.rateLimits?.current(at: now) else { return }
        if let previous = reading(registration) {
            guard previous.observedAt < now, rates.hasNewValues(comparedTo: previous.rates) else { return }
        }
        try checkReadingsDirectory()
        let reading = ClaudeStatusReading(observedAt: now, rates: rates)
        try JSONEncoder().encode(reading).write(to: readingURL(registrationID), options: .atomic)
    }

    /// Only the account which owns the default profile can receive these windows.
    func reading(for identity: String?) -> ClaudeStatusReading? {
        guard let registration = try? settings().registration,
              registration.home == home.path,
              registration.matches(identity), registration.matches(accountID) else { return nil }
        return reading(registration)
    }

    private var accountID: String? { accountID(for: nil) }

    private func accountID(for configOverride: String?) -> String? {
        let defaultConfig = home.appendingPathComponent(".claude.json")
        guard let configOverride, !configOverride.isEmpty else {
            return ClaudeConfigIdentity.read(at: defaultConfig, files: files)
        }
        guard URL(fileURLWithPath: configOverride).standardizedFileURL.path == configDirectory.path else {
            return nil
        }
        let profileConfig = configDirectory.appendingPathComponent(".claude.json")
        return ClaudeConfigIdentity.read(at: profileConfig, files: files)
            ?? ClaudeConfigIdentity.read(at: defaultConfig, files: files)
    }

    private func readingURL(_ id: UUID) -> URL {
        readingsDirectory.appendingPathComponent(id.uuidString + ".json")
    }

    private func checkReadingsDirectory() throws {
        let attributes = try files.attributesOfItem(atPath: readingsDirectory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              attributes[.posixPermissions] as? Int == 0o700 else {
            throw SetupError.invalidReadingsDirectory
        }
    }

    private func reading(_ registration: ClaudeStatusRegistration) -> ClaudeStatusReading? {
        guard let data = files.contents(atPath: readingURL(registration.id).path) else { return nil }
        return try? JSONDecoder().decode(ClaudeStatusReading.self, from: data)
    }

    private func settings() throws -> ClaudeStatusSettings {
        let data: Data
        do {
            // Refuse symlink settings so atomic replacement cannot detach a managed file.
            let attributes = try files.attributesOfItem(atPath: settingsURL.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw SetupError.invalidSettings
            }
            data = try Data(contentsOf: settingsURL)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return ClaudeStatusSettings()
        }
        return try ClaudeStatusSettings(data: data)
    }

    private func save(_ value: ClaudeStatusSettings) throws {
        guard try settings().data == value.data else { throw SetupError.settingsChanged }
        let encoded = try JSONSerialization.data(withJSONObject: value.values, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: settingsURL, options: .atomic)
    }
}

/// The only Claude account metadata used for binding a reading to its profile.
struct ClaudeConfigIdentity: Decodable {
    private struct Account: Decodable { let accountUuid: String? }
    private let oauthAccount: Account?

    static func read(at url: URL, files: FileManager) -> String? {
        guard let data = files.contents(atPath: url.path),
              let account = try? JSONDecoder().decode(Self.self, from: data),
              let uuid = account.oauthAccount?.accountUuid, !uuid.isEmpty else { return nil }
        return uuid
    }
}

struct ClaudeStatusWindow: Codable, Equatable, Sendable {
    let usedPercentage: Double
    let resetsAt: Double

    enum CodingKeys: String, CodingKey {
        case usedPercentage = "used_percentage"
        case resetsAt = "resets_at"
    }

    func isCurrent(at date: Date, duration: TimeInterval) -> Bool {
        (0...100).contains(usedPercentage) && resetsAt.isFinite
            && resetsAt > date.timeIntervalSince1970
            && resetsAt <= date.timeIntervalSince1970 + duration
    }
}

struct ClaudeStatusRates: Codable, Equatable, Sendable {
    let fiveHour: ClaudeStatusWindow?
    let sevenDay: ClaudeStatusWindow?

    static let fiveHours: TimeInterval = 5 * 3_600
    static let sevenDays: TimeInterval = 7 * 86_400

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fiveHour = try? container.decode(ClaudeStatusWindow.self, forKey: .fiveHour)
        sevenDay = try? container.decode(ClaudeStatusWindow.self, forKey: .sevenDay)
    }

    private init(fiveHour: ClaudeStatusWindow?, sevenDay: ClaudeStatusWindow?) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    // Idle redraws and dropping an expired window must not renew an unchanged reading.
    func hasNewValues(comparedTo previous: Self) -> Bool {
        (fiveHour != nil && fiveHour != previous.fiveHour)
            || (sevenDay != nil && sevenDay != previous.sevenDay)
    }

    func current(at now: Date) -> Self? {
        let session = fiveHour.flatMap { $0.isCurrent(at: now, duration: Self.fiveHours) ? $0 : nil }
        let week = sevenDay.flatMap { $0.isCurrent(at: now, duration: Self.sevenDays) ? $0 : nil }
        guard session != nil || week != nil else { return nil }
        return Self(fiveHour: session, sevenDay: week)
    }
}

private struct ClaudeStatusPayload: Decodable {
    let rateLimits: ClaudeStatusRates?
    enum CodingKeys: String, CodingKey { case rateLimits = "rate_limits" }
}

struct ClaudeStatusReading: Codable, Sendable {
    let observedAt: Date
    let rates: ClaudeStatusRates
}
