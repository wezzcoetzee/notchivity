import Foundation

/// Antigravity's quota, asked of its own CLI so its sign-in is never read here. Each model group
/// ("Gemini Models", "Claude and GPT models") has separate limits and becomes its own reading.
public struct AntigravityUsageSource: UsageSource {
    static let accountId = "antigravity"

    /// Returns the `agy usage --json` output, or nil when the CLI is not installed.
    private let run: @Sendable () async throws -> Data?

    public init() {
        self.init(run: Self.runCLI)
    }

    init(run: @escaping @Sendable () async throws -> Data?) {
        self.run = run
    }

    public func fetch(previous: [AccountUsage]) async -> [AccountUsage] {
        do {
            guard let data = try await run() else { return [] }
            return try Self.readings(from: data)
        } catch {
            let cached = previous.filter { $0.provider == .antigravity }
            let stale = cached.isEmpty ? [AccountUsage(id: Self.accountId, label: "Antigravity", provider: .antigravity)] : cached
            return stale.map {
                var reading = $0
                reading.failure = Self.failure(error)
                return reading
            }
        }
    }

    @Sendable private static func runCLI() async throws -> Data? {
        let executable = Shell.which("agy")
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        // agy otherwise leaves a new log file behind on every run.
        return try await Shell.run(executable, ["--log-file", "/dev/null", "usage", "--json"], timeout: 30)
    }

    private static func failure(_ error: Error) -> UsageError {
        if let usage = error as? UsageError { return usage }
        let text = (error as? ShellError)?.description.lowercased() ?? ""
        if text.contains("sign in") { return .other("not signed in") }
        return .other(text == "timed out" ? "usage timed out" : "usage unavailable")
    }

    static func readings(from data: Data) throws -> [AccountUsage] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let groups = try? decoder.decode(Response.self, from: data).command.data.groups, !groups.isEmpty else {
            throw UsageError.unreadable
        }
        return groups.map { group in
            let pool = group.name.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
            var reading = AccountUsage(id: "\(accountId):\(group.name)", label: "Antigravity \(pool)", provider: .antigravity)
            for bucket in group.buckets {
                // agy omits the fraction when it does not know it, which is not the same as 0%.
                let used = bucket.remainingFraction.map { min(100, max(0, (1 - $0) * 100)) }
                let reset = UsageParsing.epochSeconds(bucket.resetTime)
                switch bucket.window {
                case "5h":
                    reading.sessionPct = used
                    reading.sessionResetsAt = reset
                case "weekly":
                    reading.weeklyPct = used
                    reading.weeklyResetsAt = reset
                default: break
                }
            }
            if reading.sessionPct == nil && reading.weeklyPct == nil { reading.failure = .unreadable }
            return reading
        }
    }

    private struct Response: Decodable {
        let command: Command

        struct Command: Decodable { let data: Quota }
        struct Quota: Decodable { let groups: [Group] }
        struct Group: Decodable {
            let name: String
            let buckets: [Bucket]
        }
        struct Bucket: Decodable {
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
        }
    }
}
