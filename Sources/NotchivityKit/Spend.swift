import Foundation

/// API list prices in dollars per million tokens. Cache writes are a fixed multiple of input
/// (1.25x for Anthropic's 5 minute TTL and OpenAI's 30 minute one, 2x for Anthropic's 1 hour);
/// cache reads differ by model, so they are listed.
struct ModelPrice: Equatable {
    let input: Double
    let output: Double
    let cacheRead: Double
    /// A prompt over `above` tokens bills at a higher tier: Haiku 5.5 past 100K, Astra past 272K.
    var longPrompt: Tier?

    struct Tier: Equatable {
        let input: Double
        let output: Double
        let cacheRead: Double
        let above: Int
    }

    private static let astra = ModelPrice(input: 8, output: 40, cacheRead: 0.40, longPrompt: .init(input: 16, output: 60, cacheRead: 0.80, above: 272_000))
    private static let sol = ModelPrice(input: 2, output: 10, cacheRead: 0.10)

    /// Most specific prefix first, so "claude-opus-5" never claims "claude-opus-5-5".
    /// Checked 2026-12; update alongside Anthropic's and OpenAI's pricing pages.
    private static let table: [(prefix: String, price: ModelPrice)] = [
        ("claude-fable-5-2", .init(input: 8, output: 40, cacheRead: 0.20)),
        ("claude-mythos-5-2", .init(input: 8, output: 40, cacheRead: 0.20)),
        ("claude-fable-5-1", .init(input: 10, output: 50, cacheRead: 0.25)),
        ("claude-mythos-5-1", .init(input: 10, output: 50, cacheRead: 0.25)),
        ("claude-fable-5", .init(input: 10, output: 50, cacheRead: 1)),
        ("claude-mythos-5", .init(input: 10, output: 50, cacheRead: 1)),
        ("claude-opus-5-5", .init(input: 4, output: 20, cacheRead: 0.20)),
        ("claude-opus-5", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-8", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-7", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-6", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4-5", .init(input: 5, output: 25, cacheRead: 0.50)),
        ("claude-opus-4", .init(input: 15, output: 75, cacheRead: 1.50)),
        ("claude-sonnet-5-5", .init(input: 2, output: 10, cacheRead: 0.10)),
        ("claude-sonnet-5", .init(input: 2, output: 10, cacheRead: 0.20)),
        ("claude-sonnet-4", .init(input: 3, output: 15, cacheRead: 0.30)),
        (
            "claude-haiku-5-5",
            .init(input: 0.10, output: 0.50, cacheRead: 0.01, longPrompt: .init(input: 0.50, output: 2.50, cacheRead: 0.05, above: 100_000))
        ),
        ("claude-haiku-4-5", .init(input: 1, output: 5, cacheRead: 0.10)),
        ("gpt-6.3-astra", astra),
        ("gpt-6.2-astra", astra),
        ("gpt-6.2-sol", sol),
        ("gpt-6.1-sol", sol),
    ]

    private static let newest: [(family: String, price: ModelPrice)] = [
        ("fable", .init(input: 8, output: 40, cacheRead: 0.20)),
        ("mythos", .init(input: 8, output: 40, cacheRead: 0.20)),
        ("opus", .init(input: 4, output: 20, cacheRead: 0.20)),
        ("sonnet", .init(input: 2, output: 10, cacheRead: 0.10)),
        ("haiku", .init(input: 0.10, output: 0.50, cacheRead: 0.01, longPrompt: .init(input: 0.50, output: 2.50, cacheRead: 0.05, above: 100_000))),
        ("astra", astra),
        ("sol", sol),
    ]

    /// An id the table does not know yet (a newer release) is priced as the newest model of
    /// its family; anything else (`<synthetic>`) is not a billed model.
    static func forModel(_ model: String) -> ModelPrice? {
        if let match = table.first(where: { model.hasPrefix($0.prefix) }) { return match.price }
        return newest.first(where: { model.contains($0.family) })?.price
    }
}

/// The token counts of one API response. `input` is only the uncached part of the prompt.
struct TokenCount: Equatable {
    var input = 0
    var output = 0
    var cacheWrite5m = 0
    var cacheWrite1h = 0
    var cacheRead = 0

    var total: Int { input + output + cacheWrite5m + cacheWrite1h + cacheRead }

    func cost(_ price: ModelPrice) -> Double {
        let prompt = input + cacheWrite5m + cacheWrite1h + cacheRead
        let tier = price.longPrompt.flatMap { prompt > $0.above ? $0 : nil }
        let inputRate = tier?.input ?? price.input
        let dollars =
            Double(input) * inputRate + Double(output) * (tier?.output ?? price.output)
            + Double(cacheWrite5m) * inputRate * 1.25 + Double(cacheWrite1h) * inputRate * 2
            + Double(cacheRead) * (tier?.cacheRead ?? price.cacheRead)
        return dollars / 1_000_000
    }

    func cost(model: String) -> Double { ModelPrice.forModel(model).map { cost($0) } ?? 0 }

    /// OpenAI-style counts, where `input` includes the cached reads and writes.
    init(inputIncludingCache: Int, output: Int, cacheRead: Int, cacheWrite: Int) {
        self.init(input: max(0, inputIncludingCache - cacheRead - cacheWrite), output: output, cacheWrite5m: cacheWrite, cacheRead: cacheRead)
    }

    init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    static func - (a: TokenCount, b: TokenCount) -> TokenCount {
        TokenCount(
            input: a.input - b.input, output: a.output - b.output, cacheWrite5m: a.cacheWrite5m - b.cacheWrite5m,
            cacheWrite1h: a.cacheWrite1h - b.cacheWrite1h, cacheRead: a.cacheRead - b.cacheRead)
    }

    var isNegative: Bool { input < 0 || output < 0 || cacheWrite5m < 0 || cacheWrite1h < 0 || cacheRead < 0 }
}

/// One assistant response as Claude Code logged it.
struct LoggedResponse: Equatable {
    /// Claude Code writes a response once per content block, all with the same usage, so the
    /// message and request ids together count it once.
    let key: String
    let model: String
    let at: Double
    let tokens: TokenCount

    var cost: Double { tokens.cost(model: model) }

    static let marker = Data("\"output_tokens\"".utf8)

    /// Nil for the many lines that are not an assistant response with usage.
    static func parse(_ line: Data) -> LoggedResponse? {
        guard line.range(of: marker) != nil,
            let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let message = root["message"] as? [String: Any],
            let usage = message["usage"] as? [String: Any],
            let id = message["id"] as? String,
            let at = UsageParsing.epochSeconds(root["timestamp"])
        else { return nil }
        func count(_ value: Any?) -> Int { UsageParsing.number(value).map { Int($0) } ?? 0 }
        // Older logs carry only the total cache write; it was all 5 minute writes then.
        let written = count(usage["cache_creation_input_tokens"])
        let split = usage["cache_creation"] as? [String: Any]
        let oneHour = count(split?["ephemeral_1h_input_tokens"])
        return LoggedResponse(
            key: "\(id):\(root["requestId"] as? String ?? "")",
            model: message["model"] as? String ?? "",
            at: at,
            tokens: TokenCount(
                input: count(usage["input_tokens"]), output: count(usage["output_tokens"]),
                cacheWrite5m: split == nil ? written : count(split?["ephemeral_5m_input_tokens"]),
                cacheWrite1h: oneHour, cacheRead: count(usage["cache_read_input_tokens"])))
    }
}

/// The lines of a Codex rollout that spend reads: the model each turn runs on, and the
/// session's running token total after each response.
enum CodexLogLine: Equatable {
    case model(String)
    /// `last` is the latest response alone, used when the running total goes backwards.
    case usage(at: Double, total: TokenCount, last: TokenCount)

    static let markers = [Data("\"token_count\"".utf8), Data("\"turn_context\"".utf8)]

    static func parse(_ line: Data) -> CodexLogLine? {
        guard markers.contains(where: { line.range(of: $0) != nil }),
            let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let payload = root["payload"] as? [String: Any]
        else { return nil }
        if root["type"] as? String == "turn_context" { return (payload["model"] as? String).map(CodexLogLine.model) }
        // A rate-limit-only update has no info.
        guard payload["type"] as? String == "token_count",
            let info = payload["info"] as? [String: Any],
            let total = (info["total_token_usage"] as? [String: Any]).map(tokens),
            let at = UsageParsing.epochSeconds(root["timestamp"])
        else { return nil }
        return .usage(at: at, total: total, last: (info["last_token_usage"] as? [String: Any]).map(tokens) ?? TokenCount())
    }

    private static func tokens(_ usage: [String: Any]) -> TokenCount {
        func count(_ key: String) -> Int { UsageParsing.number(usage[key]).map { Int($0) } ?? 0 }
        return TokenCount(
            inputIncludingCache: count("input_tokens"), output: count("output_tokens"),
            cacheRead: count("cached_input_tokens"), cacheWrite: count("cache_write_input_tokens"))
    }
}

/// A Grok Build session's `usage.json`, which Grok rewrites whole after every turn.
struct GrokSessionUsage: Decodable {
    var turns: [Turn]?

    struct Turn: Decodable {
        let endedAt: String?
        let modelUsage: [String: Model]?
    }

    struct Model: Decodable {
        var inputTokens = 0
        var outputTokens = 0
        var cachedReadTokens = 0
        var cacheCreationTokens = 0
        /// Grok's own price in 1e-10 dollars. Models it does not sell (Claude through a proxy) log 0.
        var costUsdTicks = 0

        enum CodingKeys: CodingKey { case inputTokens, outputTokens, cachedReadTokens, cacheCreationTokens, costUsdTicks }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func count(_ key: CodingKeys) throws -> Int { try c.decodeIfPresent(Int.self, forKey: key) ?? 0 }
            inputTokens = try count(.inputTokens)
            outputTokens = try count(.outputTokens)
            cachedReadTokens = try count(.cachedReadTokens)
            cacheCreationTokens = try count(.cacheCreationTokens)
            costUsdTicks = try count(.costUsdTicks)
        }

        var tokens: TokenCount {
            TokenCount(inputIncludingCache: inputTokens, output: outputTokens, cacheRead: cachedReadTokens, cacheWrite: cacheCreationTokens)
        }

        func cost(model: String) -> Double { costUsdTicks > 0 ? Double(costUsdTicks) / 1e10 : tokens.cost(model: model) }
    }
}

/// What the tokens spent this week would cost at API list prices, day by day from Monday.
public struct Spend: Equatable, Sendable {
    public struct Day: Equatable, Sendable {
        public var cost = 0.0
        public var tokens = 0
        public init(cost: Double = 0, tokens: Int = 0) {
            self.cost = cost
            self.tokens = tokens
        }
    }

    public let weekStart: Date
    /// Seven days, Monday first; days still ahead are empty.
    public let days: [Day]
    /// Today's index into `days`.
    public let today: Int

    public init(weekStart: Date, days: [Day], today: Int) {
        self.weekStart = weekStart
        self.days = days
        self.today = today
    }

    public var todayCost: Double { days[today].cost }
    public var weekCost: Double { days.reduce(0) { $0 + $1.cost } }
    public var weekTokens: Int { days.reduce(0) { $0 + $1.tokens } }

    /// The strip reads Monday to Sunday whatever the locale's first weekday is.
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }()

    public static func weekStart(of date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    /// Dollars as "$1,234.50" whatever the system locale, so a figure never mixes its separators.
    private static func dollars(_ amount: Double, decimals: Int) -> String {
        "$" + amount.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(decimals)))
    }

    /// "$48.20", or whole dollars past $1,000 where cents are noise.
    public static func money(_ dollars: Double) -> String {
        Self.dollars(dollars, decimals: dollars >= 1000 ? 0 : 2)
    }

    /// A limit, which is whole dollars: "$60".
    public static func limit(_ dollars: Double) -> String {
        Self.dollars(dollars, decimals: 0)
    }

    /// "980K", "312M", "1.42B".
    public static func tokens(_ count: Int) -> String {
        let n = Double(count)
        switch n {
        case 1e9...: return String(format: "%.2fB", n / 1e9)
        case 1e6...: return String(format: "%.0fM", n / 1e6)
        case 1e3...: return String(format: "%.0fK", n / 1e3)
        default: return "\(count)"
        }
    }
}

/// Reads this week's token spend from the local logs of Claude Code (every sign-in directory's
/// `projects` folder, once even when one links to another), Codex (`~/.codex/sessions`) and
/// Grok Build (`~/.grok/sessions`). A week of logs runs to gigabytes, so the append-only logs
/// (Claude's and Codex's) are read from where the last read stopped; Grok rewrites its small
/// `usage.json` per session, so a changed one is re-read whole.
public actor SpendReader {
    private let claudeRoots: [URL]
    private let codexSessions: URL
    private let grokSessions: URL
    private var weekStart: Date?
    private var weekBoundaries: [Double] = []
    private var offsets: [String: UInt64] = [:]
    private var seen: Set<String> = []
    /// Claude and Codex, which only ever add.
    private var days: [Spend.Day] = SpendReader.emptyWeek
    private var codexFiles: [String: CodexFile] = [:]
    private var grokFiles: [String: GrokFile] = [:]
    private let decoder = JSONDecoder()

    private static let chunk = 256 * 1024
    private static let emptyWeek = Array(repeating: Spend.Day(), count: 7)

    /// Codex logs the session's running total, and often the same total twice, so a response
    /// is what the total grew by.
    private struct CodexFile {
        var model = ""
        var total = TokenCount()
    }

    private struct GrokFile {
        let modified: Date
        let days: [Spend.Day]
    }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let directories = [home.appendingPathComponent(ClaudeAccountDiscovery.defaultDirectoryName)] + ClaudeAccountDiscovery.siblingDirectories(home: home)
        var unique: [URL] = []
        for directory in directories {
            let projects = directory.appendingPathComponent("projects").resolvingSymlinksInPath()
            if !unique.contains(projects) { unique.append(projects) }
        }
        claudeRoots = unique
        codexSessions = CodexUsageSource(home: home).directory.appendingPathComponent("sessions")
        grokSessions = GrokUsageSource(home: home, environment: environment).directory.appendingPathComponent("sessions")
    }

    /// Nil when no tool has logs, so the panel shows nothing rather than $0.00.
    public func read(now: Date = Date()) -> Spend? {
        let fileManager = FileManager.default
        let claude = claudeRoots.filter { fileManager.fileExists(atPath: $0.path) }
        let codex = fileManager.fileExists(atPath: codexSessions.path)
        let grok = fileManager.fileExists(atPath: grokSessions.path)
        guard !claude.isEmpty || codex || grok else { return nil }
        let start = Spend.weekStart(of: now)
        // A new week starts from nothing; last week's files are skipped by date below.
        if start != weekStart {
            weekStart = start
            weekBoundaries = Self.dayBoundaries(startingAt: start)
            offsets = [:]
            seen = []
            days = Self.emptyWeek
            codexFiles = [:]
            grokFiles = [:]
        }
        let boundaries = weekBoundaries
        for root in claude {
            forEachFile(in: root, named: { $0.pathExtension == "jsonl" }, since: start) { file, size, _ in
                append(file, size: size) { countClaude($0, boundaries: boundaries) }
            }
        }
        if codex {
            forEachFile(in: codexSessions, named: { $0.pathExtension == "jsonl" }, since: start) { file, size, _ in
                append(file, size: size, restarted: { codexFiles[file.path] = nil }) { countCodex($0, file: file.path, boundaries: boundaries) }
            }
        }
        var week = days
        if grok {
            var found: [String: GrokFile] = [:]
            forEachFile(in: grokSessions, named: { $0.lastPathComponent == "usage.json" }, since: start) { file, _, modified in
                found[file.path] =
                    grokFiles[file.path].flatMap { $0.modified == modified ? $0 : nil }
                    ?? GrokFile(modified: modified, days: grokDays(file, boundaries: boundaries))
            }
            grokFiles = found
            for file in found.values { week = zip(week, file.days).map { Spend.Day(cost: $0.cost + $1.cost, tokens: $0.tokens + $1.tokens) } }
        }
        let today = Spend.calendar.dateComponents([.day], from: start, to: Spend.calendar.startOfDay(for: now)).day ?? 0
        return Spend(weekStart: start, days: week, today: min(max(today, 0), 6))
    }

    /// Every matching file under `root` touched this week, with its size and modification date.
    private func forEachFile(in root: URL, named matches: (URL) -> Bool, since start: Date, _ body: (URL, UInt64, Date) -> Void) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        autoreleasepool {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return }
            while let file = autoreleasepool(invoking: { files.nextObject() as? URL }) {
                guard matches(file) else { continue }
                autoreleasepool {
                    guard let values = try? file.resourceValues(forKeys: Set(keys)),
                        let modified = values.contentModificationDate, modified >= start,
                        let size = values.fileSize.map(UInt64.init)
                    else { return }
                    body(file, size, modified)
                }
            }
        }
    }

    /// Feeds each line added since the last read to `line`. A file that shrank was rewritten and
    /// is read again from the start, after `restarted`.
    private func append(_ file: URL, size: UInt64, restarted: () -> Void = {}, line: (Data) -> Void) {
        let offset = offsets[file.path].flatMap { $0 <= size ? $0 : nil } ?? 0
        if offset == 0 { restarted() }
        guard offset < size else { return }
        offsets[file.path] = read(file, from: offset, line: line)
    }

    /// Counts every complete line from `offset` and returns where the last one ended, so a
    /// line still being written is read whole next time.
    private func read(_ file: URL, from offset: UInt64, line: (Data) -> Void) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return offset }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        var consumed = offset
        var pending = Data()
        while true {
            let keepGoing = autoreleasepool { () -> Bool in
                guard let data = try? handle.read(upToCount: Self.chunk), !data.isEmpty else { return false }
                pending.append(data)
                var lineStart = pending.startIndex
                while let newline = pending[lineStart...].firstIndex(of: 0x0A) {
                    line(pending[lineStart..<newline])
                    lineStart = pending.index(after: newline)
                }
                consumed += UInt64(lineStart - pending.startIndex)
                if lineStart == pending.endIndex {
                    pending.removeAll(keepingCapacity: true)
                } else if lineStart > pending.startIndex {
                    pending = Data(pending[lineStart...])
                }
                return true
            }
            if !keepGoing { break }
        }
        return consumed
    }

    /// Precomputed midnight boundaries for the 7 days of the week (DST-safe) so per-line day
    /// classification avoids calling `Calendar.dateComponents` on every log entry.
    private static func dayBoundaries(startingAt start: Date) -> [Double] {
        (0...7).map { offset in
            (Spend.calendar.date(byAdding: .day, value: offset, to: start) ?? start.addingTimeInterval(Double(offset) * 86_400))
                .timeIntervalSince1970
        }
    }

    /// The day of the week `at` falls on, or nil outside it.
    private static func day(_ at: Double, boundaries: [Double]) -> Int? {
        guard at >= boundaries[0], at < boundaries[7] else { return nil }
        for index in 0..<7 where at < boundaries[index + 1] { return index }
        return nil
    }

    private func add(_ tokens: TokenCount, model: String, at: Double, boundaries: [Double]) {
        guard let day = Self.day(at, boundaries: boundaries) else { return }
        days[day].cost += tokens.cost(model: model)
        days[day].tokens += tokens.total
    }

    /// The seen set keeps a response logged once per content block, or a rewritten file, from
    /// counting twice.
    private func countClaude(_ line: Data, boundaries: [Double]) {
        guard let response = LoggedResponse.parse(line), response.at >= boundaries[0],
            seen.insert(response.key).inserted
        else { return }
        add(response.tokens, model: response.model, at: response.at, boundaries: boundaries)
    }

    /// Every line moves the running total, including last week's in a resumed session, so the
    /// first response this week counts only what it added.
    private func countCodex(_ line: Data, file: String, boundaries: [Double]) {
        guard let parsed = CodexLogLine.parse(line) else { return }
        var state = codexFiles[file] ?? CodexFile()
        defer { codexFiles[file] = state }
        switch parsed {
        case .model(let model):
            state.model = model
        case .usage(let at, let total, let last):
            let grown = total - state.total
            state.total = total
            add(grown.isNegative ? last : grown, model: state.model, at: at, boundaries: boundaries)
        }
    }

    private func grokDays(_ file: URL, boundaries: [Double]) -> [Spend.Day] {
        var week = Self.emptyWeek
        guard let data = try? Data(contentsOf: file), let session = try? decoder.decode(GrokSessionUsage.self, from: data) else { return week }
        for turn in session.turns ?? [] {
            guard let at = UsageParsing.epochSeconds(turn.endedAt), let day = Self.day(at, boundaries: boundaries) else { continue }
            for (model, usage) in turn.modelUsage ?? [:] {
                week[day].cost += usage.cost(model: model)
                week[day].tokens += usage.tokens.total
            }
        }
        return week
    }
}
