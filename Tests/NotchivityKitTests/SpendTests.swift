import Foundation
import Testing

@testable import NotchivityKit

/// An assistant line as Claude Code logs it, trimmed to the parts spend reads.
private func logLine(
    id: String = "msg_1", request: String = "req_1", model: String = "claude-opus-5-5", at: Date = Date(),
    input: Int = 10, output: Int = 1000, write5m: Int = 2000, write1h: Int = 4000, read: Int = 100_000
) -> String {
    let json: [String: Any] = [
        "type": "assistant",
        "requestId": request,
        "timestamp": ISO8601DateFormatter().string(from: at),
        "message": [
            "id": id, "model": model, "role": "assistant",
            "usage": [
                "input_tokens": input, "output_tokens": output, "cache_read_input_tokens": read,
                "cache_creation_input_tokens": write5m + write1h,
                "cache_creation": ["ephemeral_5m_input_tokens": write5m, "ephemeral_1h_input_tokens": write1h],
            ],
        ],
    ]
    return String(data: try! JSONSerialization.data(withJSONObject: json), encoding: .utf8)!
}

private func response(_ line: String) throws -> LoggedResponse {
    try #require(LoggedResponse.parse(Data(line.utf8)))
}

private func spend(weekStart: Date, today: Int, todayCost: Double, weekCost: Double) -> Spend {
    var days = Array(repeating: Spend.Day(), count: 7)
    days[today].cost = todayCost
    if today > 0 { days[0].cost = weekCost - todayCost }
    return Spend(weekStart: weekStart, days: days, today: today)
}

private func json(_ object: [String: Any]) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
}

/// A Codex rollout's turn context and token count lines, trimmed to the parts spend reads.
private func codexModel(_ model: String, at: Date) -> String {
    json(["timestamp": ISO8601DateFormatter().string(from: at), "type": "turn_context", "payload": ["model": model]])
}

private func codexTokens(at: Date, input: Int, cached: Int, output: Int) -> String {
    func usage(_ input: Int, _ cached: Int, _ output: Int) -> [String: Any] {
        ["input_tokens": input, "cached_input_tokens": cached, "cache_write_input_tokens": 0, "output_tokens": output, "total_tokens": input + output]
    }
    return json([
        "timestamp": ISO8601DateFormatter().string(from: at), "type": "event_msg",
        "payload": ["type": "token_count", "info": ["total_token_usage": usage(input, cached, output), "last_token_usage": usage(input, cached, output)]],
    ])
}

/// Grok writes nanoseconds and a UTC offset rather than "Z".
private func grokTime(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date).replacingOccurrences(of: "Z", with: ".384796722+00:00")
}

private func grokUsage(_ turns: [(at: Date, model: String, input: Int, cached: Int, output: Int, ticks: Int)]) -> String {
    json([
        "sessionId": "s",
        "turns": turns.map { turn in
            [
                "endedAt": grokTime(turn.at),
                "modelUsage": [
                    turn.model: [
                        "inputTokens": turn.input, "cachedReadTokens": turn.cached, "cacheCreationTokens": 0, "outputTokens": turn.output,
                        "costUsdTicks": turn.ticks,
                    ]
                ],
            ] as [String: Any]
        },
    ])
}

private func temporaryHome() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}

private func write(_ text: String, to file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
}

@Suite struct SpendTests {
    @Test func pricesEachTokenKindAtItsOwnRate() throws {
        let opus = try response(logLine())
        // 10 in at $4, 1K out at $20, 2K 5m writes at 1.25x, 4K 1h writes at 2x, 100K reads at $0.20.
        #expect(abs(opus.cost - (40 + 20_000 + 10_000 + 32_000 + 20_000) / 1e6) < 1e-12)
        #expect(opus.tokens.total == 107_010)
    }

    @Test func haikuPromptOver100KUsesTheLongTier() throws {
        let long = try response(logLine(model: "claude-haiku-5-5", input: 200_000, output: 1000, write5m: 0, write1h: 0, read: 0))
        #expect(abs(long.cost - (200_000 * 0.5 + 1000 * 2.5) / 1e6) < 1e-12)
    }

    @Test func unknownIdsPriceAsTheirFamilyAndSyntheticIsFree() throws {
        #expect(try response(logLine(model: "claude-opus-6")).cost == response(logLine()).cost)
        #expect(try response(logLine(model: "<synthetic>")).cost == 0)
    }

    @Test func readerCountsEachResponseOnceAcrossLinkedFoldersAndAppends() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projects = home.appendingPathComponent(".claude/projects/p")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude-two"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: home.appendingPathComponent(".claude-two/projects"), withDestinationURL: home.appendingPathComponent(".claude/projects"))
        defer { try? FileManager.default.removeItem(at: home) }

        let now = Date()
        let lastWeek = Spend.weekStart(of: now).addingTimeInterval(-3600)
        let file = projects.appendingPathComponent("s.jsonl")
        // The same response twice (one line per content block) and one from last week.
        try ([logLine(at: now), logLine(at: now), logLine(id: "old", at: lastWeek)].joined(separator: "\n") + "\n")
            .write(to: file, atomically: true, encoding: .utf8)

        let reader = SpendReader(home: home, environment: [:])
        let first = try #require(await reader.read(now: now))
        #expect(first.todayCost == first.weekCost)
        #expect(first.weekTokens == 107_010)

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((logLine(id: "msg_2", at: now) + "\n").utf8))
        try handle.close()
        let second = try #require(await reader.read(now: now))
        #expect(second.weekTokens == 2 * 107_010)
    }

    @Test func astraPricesCachedInputAtItsOwnRateAndLongPromptsHigher() {
        let short = TokenCount(inputIncludingCache: 3000, output: 200, cacheRead: 1000, cacheWrite: 0)
        #expect(short.input == 2000)
        #expect(abs(short.cost(model: "gpt-6.3-astra") - (2000 * 8 + 1000 * 0.4 + 200 * 40) / 1e6) < 1e-12)
        let long = TokenCount(inputIncludingCache: 300_000, output: 0, cacheRead: 0, cacheWrite: 0)
        #expect(abs(long.cost(model: "gpt-6.3-astra") - 300_000 * 16 / 1e6) < 1e-12)
        #expect(long.cost(model: "gpt-7-astra") == long.cost(model: "gpt-6.3-astra"))
    }

    @Test func codexCountsWhatTheRunningTotalGrewThisWeek() async throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let lastWeek = Spend.weekStart(of: now).addingTimeInterval(-3600)
        let rollout = home.appendingPathComponent(".codex/sessions/2026/01/01/rollout-a.jsonl")
        // A session resumed this week, its last total logged twice.
        try write(
            [
                codexModel("gpt-6.3-astra", at: lastWeek), codexTokens(at: lastWeek, input: 1000, cached: 0, output: 100),
                codexTokens(at: now, input: 3000, cached: 1000, output: 300), codexTokens(at: now, input: 3000, cached: 1000, output: 300),
            ].joined(separator: "\n") + "\n", to: rollout)

        let spend = try #require(await SpendReader(home: home, environment: [:]).read(now: now))
        #expect(spend.weekTokens == 1000 + 1000 + 200)
        #expect(abs(spend.weekCost - (1000 * 8 + 1000 * 0.4 + 200 * 40) / 1e6) < 1e-12)
    }

    @Test func grokUsesItsOwnCostAndPricesProxiedModels() async throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let usage = home.appendingPathComponent(".grok/sessions/%2Ftmp/s/usage.json")
        try write(
            grokUsage([
                (now, "grok-4.7-build", 31481, 1152, 40, 209_011_600),
                (now, "claude-haiku-5-5", 40030, 0, 4, 0),
                (Spend.weekStart(of: now).addingTimeInterval(-60), "grok-4.7-build", 1_000_000, 0, 0, 10_000_000_000),
            ]), to: usage)

        let reader = SpendReader(home: home, environment: [:])
        let first = try #require(await reader.read(now: now))
        #expect(first.weekTokens == 31521 + 40034)
        #expect(abs(first.weekCost - (0.0209011600 + (40030 * 0.10 + 4 * 0.50) / 1e6)) < 1e-12)

        // Grok rewrites the file whole; a re-read replaces the session's count rather than adding to it.
        try write(grokUsage([(now, "grok-4.7-build", 31481, 1152, 40, 209_011_600)]), to: usage)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(1)], ofItemAtPath: usage.path)
        #expect(try #require(await reader.read(now: now)).weekTokens == 31521)
    }

    @Test func noLogsMeansNoSpend() async {
        #expect(await SpendReader(home: temporaryHome(), environment: [:]).read() == nil)
    }

    @Test func readerBucketsMultipleDaysAndHandlesMultiChunkFiles() async throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let start = Spend.weekStart(of: Date())
        let wednesday = try #require(Spend.calendar.date(byAdding: .day, value: 2, to: start))
        let file = home.appendingPathComponent(".claude/projects/p/large.jsonl")
        let filler = String(repeating: "{\"type\":\"progress\",\"data\":\"\(String(repeating: "x", count: 1000))\"}\n", count: 300)
        let contents =
            logLine(id: "mon", at: start.addingTimeInterval(3600)) + "\n"
            + filler
            + logLine(id: "wed", at: wednesday.addingTimeInterval(3600)) + "\n"
        try write(contents, to: file)

        let spend = try #require(await SpendReader(home: home, environment: [:]).read(now: wednesday.addingTimeInterval(7200)))
        #expect(spend.days[0].tokens == 107_010)
        #expect(spend.days[1].tokens == 0)
        #expect(spend.days[2].tokens == 107_010)
        #expect(spend.weekTokens == 2 * 107_010)
    }

    @Test func alertsOnceWhenALimitIsCrossed() {
        let week = Spend.weekStart(of: Date())
        let before = spend(weekStart: week, today: 3, todayCost: 40, weekCost: 200)
        let after = spend(weekStart: week, today: 3, todayCost: 46, weekCost: 206)

        let events = EventDiff.spend(old: before, new: after, dailyLimit: 60, weeklyLimit: 400)
        #expect(events.map(\.headline) == ["spend at 76% today · $46 of $60"])
        #expect(events.first?.detail == "week $206 of $400")
        #expect(EventDiff.spend(old: after, new: after, dailyLimit: 60, weeklyLimit: 400).isEmpty)
        #expect(EventDiff.spend(old: before, new: after, dailyLimit: 0, weeklyLimit: 0).isEmpty)
    }

    @Test func aNewDayStartsFromZero() {
        let week = Spend.weekStart(of: Date())
        let yesterday = spend(weekStart: week, today: 2, todayCost: 50, weekCost: 100)
        let today = spend(weekStart: week, today: 3, todayCost: 46, weekCost: 146)
        #expect(EventDiff.spend(old: yesterday, new: today, dailyLimit: 60, weeklyLimit: 0).map(\.headline) == ["spend at 76% today · $46 of $60"])
    }
}

@Suite struct SpendFormattingTests {
    @Test func moneyGroupsWithCommasWhateverTheSystemLocale() {
        #expect(Spend.money(48.2) == "$48.20")
        #expect(Spend.money(1234.6) == "$1,235")
        #expect(Spend.limit(1500) == "$1,500")
    }

    @Test func missingExecutableReadsAsNotInstalled() async {
        do {
            _ = try await Shell.run("/nonexistent/gh", [])
            Issue.record("expected a throw")
        } catch {
            #expect(Shell.summary(error, fallback: "x") == Shell.notInstalled)
        }
    }
}
