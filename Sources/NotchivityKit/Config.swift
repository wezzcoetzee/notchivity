import Foundation

/// Connection settings in JSON. The CLI proxy token lives separately in Keychain.
/// `~/.config/notchivity/config.json`: `{ "slackChannel": "C…", "slackBotToken": "xoxb-…" }`.
public struct Config: Codable {
    public var slackChannel: String?
    public var slackBotToken: String?
    public var cliProxyURL: String?

    public var usesCLIProxy: Bool {
        !(cliProxyURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/notchivity", isDirectory: true)
    public static let file = directory.appendingPathComponent("config.json")

    public static func load() -> Config {
        guard let data = try? Data(contentsOf: file),
            let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return Config() }
        return config
    }

    /// For read-modify-write: a missing file is an empty config, but one that exists and does not
    /// decode throws, so saving never silently drops the settings it holds.
    public static func loadForUpdate() throws -> Config {
        guard FileManager.default.fileExists(atPath: file.path) else { return Config() }
        return try JSONDecoder().decode(Config.self, from: Data(contentsOf: file))
    }

    public var slackConfigured: Bool { !(slackChannel ?? "").isEmpty }

    /// Slack's conversation ids (channel, private channel or DM); a name like "#eng" is not one.
    public static func isChannelID(_ value: String) -> Bool {
        value.range(of: "^[CGD][A-Z0-9]{8,}$", options: .regularExpression) != nil
    }

    /// The channel ID in a pasted Slack link (`…/archives/C0123ABCD`), else the trimmed input.
    public static func channelID(from value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let archives = url.pathComponents.firstIndex(of: "archives"),
            url.pathComponents.indices.contains(archives + 1)
        else { return trimmed }
        return url.pathComponents[archives + 1]
    }

    public func save() throws {
        try Self.prepareDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.file, options: .atomic)
    }

    /// Owner-only, since config.json holds the Slack bot token. Applied on every save so a
    /// directory created before this (0755) is tightened too; an atomic write would otherwise
    /// leave each new file at the default 0644 inside a folder other local users can enter.
    static func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
}
