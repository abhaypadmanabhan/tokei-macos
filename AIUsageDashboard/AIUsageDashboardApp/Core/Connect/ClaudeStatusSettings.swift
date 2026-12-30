import CryptoKit
import Foundation

struct ClaudeStatusSettings {
    var values: [String: Any] = [:]
    var data: Data?

    init() {}

    init(data: Data) throws {
        guard let values = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ClaudeStatusLine.SetupError.invalidSettings
        }
        if let statusLine = values["statusLine"] {
            guard let entry = statusLine as? [String: Any], entry["type"] as? String == "command",
                  let command = entry["command"] as? String, !command.isEmpty else {
                throw ClaudeStatusLine.SetupError.invalidSettings
            }
        }
        self.values = values
        self.data = data
    }

    var command: String? { (values["statusLine"] as? [String: Any])?["command"] as? String }
    var registration: ClaudeStatusRegistration? { command.flatMap(ClaudeStatusRegistration.init(command:)) }

    mutating func setCommand(_ command: String?) {
        guard let command else {
            values.removeValue(forKey: "statusLine")
            return
        }
        var entry = values["statusLine"] as? [String: Any] ?? ["type": "command"]
        entry["command"] = command
        values["statusLine"] = entry
    }
}

struct ClaudeStatusRegistration {
    let helper: String
    let home: String
    let id: UUID
    let identity: String
    let previousCommand: String?

    init(helper: String, home: String, id: UUID, identity: String, previousCommand: String?) {
        self.helper = helper
        self.home = home
        self.id = id
        self.identity = identity
        self.previousCommand = previousCommand
    }

    init?(command: String) {
        let prefixes = [Self.commandPrefix, Self.legacyPrefix]
        guard let prefix = prefixes.first(where: { command.hasPrefix($0) }) else { return nil }
        let parts = command.dropFirst(prefix.count).split(separator: " ")
        guard parts.count == 5, let helper = Self.decoded(parts[0]), let home = Self.decoded(parts[1]),
              let id = UUID(uuidString: String(parts[2])), let previous = Self.decoded(parts[4]),
              parts[3].count == 64, parts[3].allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        self.init(helper: helper, home: home, id: id, identity: String(parts[3]),
                  previousCommand: previous.isEmpty ? nil : previous)
        guard self.command == command || legacyCommand == command else { return nil }
    }

    var command: String { Self.commandPrefix + arguments }
    var legacyCommand: String { Self.legacyPrefix + arguments }

    private var arguments: String {
        [
            Self.encoded(helper), Self.encoded(home), id.uuidString, identity, Self.encoded(previousCommand ?? "")
        ].joined(separator: " ")
    }

    func matches(_ accountID: String?) -> Bool { accountID.map(Self.fingerprint) == identity }

    static func fingerprint(_ uuid: String) -> String {
        SHA256.hash(data: Data(uuid.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func encoded(_ value: String) -> String { "b" + Data(value.utf8).base64EncodedString() }

    private static func decoded(_ value: Substring) -> String? {
        guard value.first == "b", let data = Data(base64Encoded: String(value.dropFirst())) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // The previous command lives in the settings entry itself, with shell-safe arguments.
    // Keep stdin byte-for-byte. The previous command prints before Tokei and still
    // runs if Tokei is moved, removed, or fails. Keep parsing the prior wrapper.
    private static let commandPrefix = "/bin/sh -c '" + wrapper.replacingOccurrences(of: "'", with: "'\\''")
        + "' tokei-claude-statusline-v1 "

    private static let legacyPrefix = "/bin/sh -c '" + legacyWrapper.replacingOccurrences(of: "'", with: "'\\''")
        + "' tokei-claude-statusline-v1 "

    private static let wrapper = """
    decode() { printf '%s' "${1#b}" | /usr/bin/base64 -D; }
    helper=$(decode "$1"; printf .)
    home=$(decode "$2"; printf .)
    original=$(decode "$5"; printf .)
    input=$(/bin/cat; printf .)
    if [ "$original" != "." ]; then
        printf '%s' "${input%.}" | /bin/sh -c "${original%.}"
    fi
    printf '%s' "${input%.}" | "${helper%.}" _claude-statusline "${home%.}" "$3" 2>/dev/null
    exit 0
    """

    private static let legacyWrapper = """
    decode() { printf '%s' "${1#b}" | /usr/bin/base64 -D; }
    helper=$(decode "$1"; printf .)
    home=$(decode "$2"; printf .)
    original=$(decode "$5"; printf .)
    input=$(/bin/cat; printf .)
    printf '%s' "${input%.}" | "${helper%.}" _claude-statusline "${home%.}" "$3" >/dev/null 2>&1
    if [ "$original" != "." ]; then
        printf '%s' "${input%.}" | /bin/sh -c "${original%.}"
    fi
    """
}
