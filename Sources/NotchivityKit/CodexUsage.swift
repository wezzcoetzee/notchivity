import Foundation

/// One rate-limit record as Codex wrote it into a rollout log.
struct CodexReading {
    /// When Codex recorded it, which is the last time it ran a turn.
    let observedAt: Double
    let sessionPct: Double?
    let sessionResetsAt: Double?
    let weeklyPct: Double?
    let weeklyResetsAt: Double?

    static let marker = Data("\"rate_limits\"".utf8)

    /// Parses one rollout line, returning nil for the many lines that carry no rate limits.
    /// `primary` is the 5 hour window and `secondary` the 7 day one.
    static func parse(_ line: Data) -> CodexReading? {
        guard line.range(of: marker) != nil,
            let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let payload = root["payload"] as? [String: Any],
            let limits = payload["rate_limits"] as? [String: Any]
        else { return nil }
        let primary = limits["primary"] as? [String: Any]
        let secondary = limits["secondary"] as? [String: Any]
        guard primary != nil || secondary != nil else { return nil }
        return CodexReading(
            observedAt: UsageParsing.epochSeconds(root["timestamp"]) ?? Date().timeIntervalSince1970,
            sessionPct: UsageParsing.percentage(primary?["used_percent"]),
            sessionResetsAt: UsageParsing.epochSeconds(primary?["resets_at"]),
            weeklyPct: UsageParsing.percentage(secondary?["used_percent"]),
            weeklyResetsAt: UsageParsing.epochSeconds(secondary?["resets_at"]))
    }

    /// A window whose reset time has passed rolled over after this record was written, and
    /// nothing has run since or there would be a newer record, so it is empty again.
    func accountUsage(now: Double) -> AccountUsage {
        let session = expire(pct: sessionPct, resetsAt: sessionResetsAt, now: now)
        let weekly = expire(pct: weeklyPct, resetsAt: weeklyResetsAt, now: now)
        return AccountUsage(
            id: CodexUsageSource.accountId, label: CodexUsageSource.label, provider: .codex,
            sessionPct: session.pct, weeklyPct: weekly.pct,
            sessionResetsAt: session.resetsAt, weeklyResetsAt: weekly.resetsAt,
            observedAt: observedAt)
    }

    private func expire(pct: Double?, resetsAt: Double?, now: Double) -> (pct: Double?, resetsAt: Double?) {
        guard let resetsAt, resetsAt <= now else { return (pct, resetsAt) }
        return (0, nil)
    }
}

/// Codex writes its rate limits into the rollout log of every session, so usage is read
/// from disk: no token, no second caller on OpenAI's API. The cost is freshness, since the
/// reading only moves when Codex runs. `observedAt` carries that so the UI can say so.
public struct CodexUsageSource: UsageSource {
    static let accountId = "codex"
    static let label = "codex"
    /// Rollouts hold one line per event; the rate limits are near the end of the last turn.
    static let tailBytes: UInt64 = 512 * 1024

    let directory: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        directory = home.appendingPathComponent(".codex")
    }

    public func fetch(previous: [AccountUsage]) async -> [AccountUsage] {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("auth.json").path) else { return [] }
        guard let reading = Self.newestReading(in: directory.appendingPathComponent("sessions")) else {
            return [
                AccountUsage(
                    id: Self.accountId, label: Self.label, provider: .codex,
                    failure: .noReading(.codex))
            ]
        }
        return [reading.accountUsage(now: Date().timeIntervalSince1970)]
    }

    /// Sessions can resume long after creation, so filenames and day directories do not
    /// determine which usage record is freshest. A record is written before its file was last
    /// modified, so walking files newest-modified first can stop at the first file last touched
    /// before the best record so far: it and everything after it are older. Without that, every
    /// poll would read the tail of every rollout Codex ever wrote.
    static func newestReading(in sessions: URL) -> CodexReading? {
        let rollouts = dayDirectories(in: sessions).flatMap(contents(of:))
            .filter { $0.pathExtension == "jsonl" }
            .map { (url: $0, modified: modified($0)) }
            .sorted { $0.modified > $1.modified }
        var newest: CodexReading?
        for rollout in rollouts {
            if let newest, rollout.modified.timeIntervalSince1970 < newest.observedAt { break }
            guard let reading = reading(inTailOf: rollout.url) else { continue }
            if newest.map({ reading.observedAt > $0.observedAt }) ?? true {
                newest = reading
            }
        }
        return newest
    }

    /// Unknown sorts first and never ends the walk, so a file we cannot date is still read.
    private static func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture
    }

    /// Rollouts live under `sessions/YYYY/MM/DD`.
    static func dayDirectories(in sessions: URL) -> [URL] {
        subdirectories(sessions).flatMap(subdirectories).flatMap(subdirectories)
    }

    static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? []
    }

    static func subdirectories(_ directory: URL) -> [URL] {
        contents(of: directory).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// Reads only the end of the file: a long session's rollout runs to megabytes and the
    /// record we want is written after the last turn.
    static func reading(inTailOf file: URL) -> CodexReading? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let offset = end > tailBytes ? end - tailBytes : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd() else { return nil }
        var lines = data.split(separator: UInt8(ascii: "\n"))
        // Seeking mid-file lands inside a line; that fragment is not parseable JSON.
        if offset > 0, !lines.isEmpty { lines.removeFirst() }
        for line in lines.reversed() where line.range(of: CodexReading.marker) != nil {
            if let reading = autoreleasepool(invoking: { CodexReading.parse(Data(line)) }) { return reading }
        }
        return nil
    }
}
