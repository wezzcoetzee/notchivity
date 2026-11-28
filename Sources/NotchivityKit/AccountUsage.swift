import Foundation

/// One account's usage reading, with only the windows its provider exposes.
public struct AccountUsage: Equatable, Identifiable {
    public var id: String
    public var label: String
    public var provider: UsageProvider
    public var sessionPct: Double?
    public var weeklyPct: Double?
    public var monthlyPct: Double?
    public var sessionResetsAt: Double?
    public var weeklyResetsAt: Double?
    public var monthlyResetsAt: Double?
    /// Set when the last poll for this account failed; the percentages are then stale.
    public var failure: UsageError?
    /// When the reading was taken, for sources that read a recorded value rather than poll
    /// live. Nil means it is as fresh as the last refresh.
    public var observedAt: Double?
    /// The allowance period this reading belongs to has ended and nothing has run since, so the
    /// usage is unknown. Not a failure: opening the CLI is the way to learn the next period.
    public var periodEnded = false
    /// A name the user typed in Settings, replacing the one discovered from the sign-in.
    public var customLabel: String?
    /// The Claude sign-in's `CLAUDE_CONFIG_DIR`, so a fix opens Claude Code on the right account.
    public var configDirectory: String?

    /// The setup fix for this account's failure, aimed at this account's sign-in. Codex and Grok
    /// only record usage when their CLI runs, so any failure but a rate limit is fixed by opening it.
    public var fix: SetupCheck.Fix? {
        if periodEnded { return .runInTerminal("grok") }
        if provider != .claude, let failure, failure != .http(429), failure != .keychain, failure != .unreachable {
            return .runInTerminal(provider == .codex ? "codex" : "grok")
        }
        guard case .openClaudeCode = failure?.fix else { return failure?.fix }
        return .openClaudeCode(configDirectory: configDirectory)
    }

    public var error: String? { failure?.description }

    public var displayLabel: String { customLabel ?? label }

    public init(
        id: String, label: String, provider: UsageProvider = .claude,
        sessionPct: Double? = nil, weeklyPct: Double? = nil,
        sessionResetsAt: Double? = nil, weeklyResetsAt: Double? = nil,
        failure: UsageError? = nil, observedAt: Double? = nil,
        monthlyPct: Double? = nil, monthlyResetsAt: Double? = nil
    ) {
        self.id = id
        self.label = label
        self.provider = provider
        self.sessionPct = sessionPct
        self.weeklyPct = weeklyPct
        self.sessionResetsAt = sessionResetsAt
        self.weeklyResetsAt = weeklyResetsAt
        self.monthlyPct = monthlyPct
        self.monthlyResetsAt = monthlyResetsAt
        self.failure = failure
        self.observedAt = observedAt
    }

    public enum Window: String, CaseIterable {
        case session, weekly, monthly

        public var label: String {
            switch self {
            case .session: return "session"
            case .weekly: return "week"
            case .monthly: return "month"
            }
        }
    }

    public var windows: [Window] {
        if provider == .grok {
            return monthlyResetsAt != nil || monthlyPct != nil ? [.monthly] : [.weekly]
        }
        let available: [Window] = [.session, .weekly].filter { pct($0) != nil || resetsAt($0) != nil }
        return available.isEmpty ? [.session, .weekly] : available
    }

    public var primaryPct: Double? { windows.first.flatMap(pct) }

    public func pct(_ window: Window) -> Double? {
        switch window {
        case .session: return sessionPct
        case .weekly: return weeklyPct
        case .monthly: return monthlyPct
        }
    }

    public func resetsAt(_ window: Window) -> Double? {
        switch window {
        case .session: return sessionResetsAt
        case .weekly: return weeklyResetsAt
        case .monthly: return monthlyResetsAt
        }
    }

    /// Parses the `/api/oauth/usage` response body.
    public static func parse(_ json: [String: Any], id: String, label: String) -> AccountUsage {
        let five = json["five_hour"] as? [String: Any]
        let seven = json["seven_day"] as? [String: Any]
        return AccountUsage(
            id: id, label: label,
            sessionPct: UsageParsing.percentage(five?["utilization"]),
            weeklyPct: UsageParsing.percentage(seven?["utilization"]),
            sessionResetsAt: UsageParsing.epochSeconds(five?["resets_at"]),
            weeklyResetsAt: UsageParsing.epochSeconds(seven?["resets_at"]))
    }
}
