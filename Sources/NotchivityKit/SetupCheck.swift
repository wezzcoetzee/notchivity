import Foundation

/// One line of the setup checklist.
public struct SetupCheck: Identifiable, Equatable {
    public enum Status: Equatable { case pass, fail, warn, off }
    public enum Fix: Hashable {
        /// Opens Terminal running `claude`, under `CLAUDE_CONFIG_DIR` when the sign-in is not the default.
        case openClaudeCode(configDirectory: String? = nil)
        /// Opens the Claude Code install page, for a Mac without the `claude` command.
        case openClaudeCodePage
        case retry
        /// A retry for the keychain prompt, which reappears when the fetch runs again.
        case askAgain
        case copy(String)
        /// Runs the command in Terminal, or copies it when Terminal automation is refused.
        case runInTerminal(String)
        /// Opens the GitHub CLI download page, for a Mac without Homebrew.
        case openGitHubCLIPage
        case allowNotifications
        case openNotificationSettings
        case openSlackSettings
        /// Opens Settings on the Usage tab, where the CLI proxy connection lives.
        case openUsageSettings
        /// Opens the configured Slack channel (by ID) through Slack's web redirect, which hands over to the app and works without it.
        case openSlackChannel(String)
        case enableLoginItem
        case moveToApplications

        public var label: String {
            switch self {
            case .openClaudeCode: return "open Claude Code"
            case .openClaudeCodePage: return "get Claude Code"
            case .retry: return "retry"
            case .askAgain: return "ask again"
            case .copy(let command): return "copy \(command)"
            case .runInTerminal(let command):
                switch command {
                case "gh auth login": return "sign in to gh"
                case "brew install gh": return "install gh"
                case Fix.authorizeGitHub: return "authorize gh"
                default: return command.contains(" ") ? "run \(command)" : "open \(command)"
                }
            case .openGitHubCLIPage: return "get gh"
            case .allowNotifications: return "allow notifications"
            case .openNotificationSettings: return "open System Settings"
            case .openSlackSettings: return "open Slack settings"
            case .openUsageSettings: return "open Usage settings"
            case .openSlackChannel: return "open Slack"
            case .enableLoginItem: return "enable launch at login"
            case .moveToApplications: return "move to /Applications"
            }
        }

        /// Identifies the fix, associated values included, so two accounts' "open Claude Code" stay apart.
        public var feedbackKey: String { String(describing: self) }

        /// SAML single sign-on for the GitHub CLI's token needs the user, not a retry.
        public static let authorizeGitHub = "gh auth refresh"

        /// The fix for a failed PR fetch, from `Shell.summary`'s one-line reason.
        public static func github(summary: String?) -> Fix {
            switch summary {
            case Shell.signedOut: return .runInTerminal("gh auth login")
            case Shell.ssoRequired: return .runInTerminal(authorizeGitHub)
            case Shell.notInstalled: return installGitHub
            default: return .retry
            }
        }

        /// Homebrew when there is one, else the download page.
        public static var installGitHub: Fix { Shell.hasHomebrew ? .runInTerminal("brew install gh") : .openGitHubCLIPage }

        /// A fix that refetches and rechecks, so its link reads "checking…" while it runs.
        public var isRetry: Bool { self == .retry || self == .askAgain }
    }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String?
    /// Raw error text for the `--doctor` report only; the notch shows `detail`.
    public let diagnostic: String?
    public let required: Bool
    public let fix: Fix?
    /// A warning that hides the real result (offline, a server outage): it never blocks, but
    /// first-run setup does not count as passed until it clears.
    public let inconclusive: Bool

    public init(
        id: String, title: String, status: Status, detail: String? = nil, diagnostic: String? = nil,
        required: Bool = true, fix: Fix? = nil, inconclusive: Bool = false
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.diagnostic = diagnostic
        self.required = required
        self.fix = fix
        self.inconclusive = inconclusive
    }

    public var blocking: Bool { required && status == .fail }

    /// The command of a Codex, Grok or Antigravity row that has no reading yet, where "open codex" is the fix.
    public var unreadLocalTool: String? {
        guard status != .pass, case .runInTerminal(let command) = fix else { return nil }
        return [UsageProvider.codex, .grok, .antigravity].contains { $0.command == command } ? command : nil
    }

    /// The row read aloud: title, state, then detail.
    public var spokenSummary: String {
        let word: String
        switch status {
        case .pass: word = "passing"
        case .fail: word = "failing"
        case .warn: word = "warning"
        case .off: word = "off"
        }
        return [title, word, detail].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Runs every check the app needs to work. The app-only checks (notifications, login
/// item) are supplied by the caller since they need AppKit.
public struct SetupDoctor {
    public init() {}

    public typealias PRResult = Result<(me: String, prs: [PullRequest]), Error>

    /// `usage` and `prs` are the app's most recent readings when it has them, so the checklist
    /// does not add a second poller against either API. The CLI passes nil and fetches.
    public func run(usage: [AccountUsage]? = nil, prs: PRResult? = nil, extra: [SetupCheck] = []) async -> [SetupCheck] {
        async let quotas = quotaChecks(usage: usage, config: .load())
        async let github = githubChecks(prs: prs)
        let results = await (quotas, github)
        return results.0 + results.1 + extra + [slack()]
    }

    func quotaChecks(usage: [AccountUsage]?, config: Config) async -> [SetupCheck] {
        if config.usesCLIProxy {
            let readings = if let usage { usage } else { await UsageReader().fetch(previous: [], config: config) }
            let antigravity = await antigravityChecks(usage: readings.filter { $0.provider == .antigravity })
            return proxyChecks(readings.filter { $0.provider != .antigravity }) + antigravity
        }
        async let claude = claudeChecks(usage: usage?.filter { $0.provider == .claude })
        async let codex = codexChecks(usage: usage?.filter { $0.provider == .codex })
        async let grok = grokChecks(usage: usage?.filter { $0.provider == .grok })
        async let antigravity = antigravityChecks(usage: usage?.filter { $0.provider == .antigravity })
        let results = await (claude, codex, grok, antigravity)
        // Claude is one provider of several: any other sign-in makes a missing Claude sign-in
        // optional. While none of them reads, the other providers' own rows lead instead.
        let others = results.1 + results.2 + results.3
        let claudeMissing = results.0.contains { $0.id == "accounts" && $0.status == .fail }
        guard claudeMissing, !others.isEmpty else { return results.0 + others }
        let needsOthers = !others.contains { $0.status == .pass }
        let rows = needsOthers ? others.map(\.asRequired) : others
        return [SetupCheck.noClaudeSignIn(required: false)] + rows
    }

    func proxyChecks(_ readings: [AccountUsage]) -> [SetupCheck] {
        guard !readings.isEmpty else {
            return [SetupCheck(id: "cliproxy", title: "CLI proxy", status: .warn, detail: "no supported accounts returned", fix: .openUsageSettings)]
        }
        return readings.map { reading in
            SetupCheck(
                id: "usage.\(reading.id)", title: "CLI proxy: \(reading.displayLabel)",
                status: reading.failure == nil ? .pass : (reading.id.hasSuffix(":connection") ? .fail : .warn),
                detail: reading.failure?.description ?? usageDetail(reading),
                fix: reading.failure == nil ? nil : (reading.id.hasSuffix(":connection") ? .openUsageSettings : .retry))
        }
    }

    func claudeChecks(usage: [AccountUsage]?) async -> [SetupCheck] {
        if let usage { return usageChecks(usage) }
        let accounts = ClaudeAccountDiscovery.discover()
        guard !accounts.isEmpty else {
            return [.noClaudeSignIn(required: true)]
        }
        let checks = [
            SetupCheck(
                id: "accounts", title: "Claude accounts",
                status: .pass, detail: "\(accounts.count) found · " + accounts.map(\.label).joined(separator: ", "))
        ]
        let fetcher = UsageFetcher()
        var readings: [AccountUsage] = []
        for account in accounts {
            do {
                readings.append(try await fetcher.usage(for: account))
            } catch {
                var failed = AccountUsage(id: account.id, label: account.label, failure: UsageError(error))
                failed.configDirectory = account.configDirectory
                readings.append(failed)
            }
        }
        return checks + usageChecks(readings, includeCount: false)
    }

    /// Codex is optional: nothing here blocks setup, and an unsigned-in Codex shows nothing
    /// at all rather than a row the user cannot act on.
    func codexChecks(usage: [AccountUsage]?) async -> [SetupCheck] {
        let readings = if let usage { usage } else { await CodexUsageSource().fetch(previous: []) }
        return optionalUsageChecks(readings)
    }

    func grokChecks(usage: [AccountUsage]?) async -> [SetupCheck] {
        let readings = if let usage { usage } else { await GrokUsageSource().fetch(previous: []) }
        return optionalUsageChecks(readings)
    }

    func antigravityChecks(usage: [AccountUsage]?) async -> [SetupCheck] {
        let readings = if let usage { usage } else { await AntigravityUsageSource().fetch(previous: []) }
        return optionalUsageChecks(readings)
    }

    private func optionalUsageChecks(_ readings: [AccountUsage]) -> [SetupCheck] {
        return readings.map { reading in
            SetupCheck(
                id: "usage.\(reading.id)", title: "usage for \(reading.provider == .antigravity ? reading.displayLabel : reading.provider.name)",
                status: reading.failure == nil ? .pass : .warn,
                detail: "optional · " + (reading.failure?.description ?? usageDetail(reading)), required: false,
                fix: reading.failure == nil ? nil : .runInTerminal(reading.provider.command))
        }
    }

    func usageChecks(_ readings: [AccountUsage], includeCount: Bool = true) -> [SetupCheck] {
        guard !readings.isEmpty else {
            return [.noClaudeSignIn(required: true)]
        }
        var checks: [SetupCheck] = []
        if includeCount {
            checks.append(
                SetupCheck(
                    id: "accounts", title: "Claude accounts",
                    status: .pass, detail: "\(readings.count) found · " + readings.map(\.displayLabel).joined(separator: ", ")))
        }
        for reading in readings {
            if let failure = reading.failure {
                // A 429, the network or a server outage clears on its own; it should not hold the
                // checklist open. An expired token (also transient) needs the user, so it fails.
                let passing = failure == .http(429) || (failure.isTransient && failure != .http(401))
                checks.append(
                    SetupCheck(
                        id: "usage.\(reading.id)", title: "usage for \(reading.displayLabel)",
                        status: passing ? .warn : .fail,
                        // Beside "open Claude Code" the short reason is enough; anything else keeps the
                        // full sentence, which for the keychain is the guidance ("click Always Allow…").
                        detail: failure == .http(401) ? failure.short : failure.description,
                        fix: reading.fix,
                        inconclusive: passing && failure != .http(429)))
            } else {
                checks.append(
                    SetupCheck(
                        id: "usage.\(reading.id)", title: "usage for \(reading.displayLabel)", status: .pass,
                        detail: usageDetail(reading)))
            }
        }
        return checks
    }

    func usageDetail(_ reading: AccountUsage) -> String {
        reading.windows.map { window in
            let value = reading.pct(window).map { "\(Int($0))%" } ?? "unknown"
            return "\(window.label) \(value)"
        }.joined(separator: " · ")
    }

    func githubChecks(prs: PRResult?) async -> [SetupCheck] {
        let gh = Shell.which("gh")
        guard FileManager.default.isExecutableFile(atPath: gh) else {
            return [
                SetupCheck(
                    id: "gh", title: "GitHub CLI", status: .fail, detail: "not installed",
                    fix: .installGitHub)
            ]
        }
        do {
            let fetched = if let prs { try prs.get() } else { try await PRFetcher().fetch() }
            return [SetupCheck(id: "gh", title: "GitHub CLI", status: .pass, detail: "signed in as \(fetched.me) · " + plural(fetched.prs.count, "open PR"))]
        } catch {
            // Offline (launch at login before Wi-Fi) or a slow GitHub is not a sign-in problem, and
            // `gh auth status` would fail too and say it is.
            let summary = Shell.summary(error, fallback: "PR fetch failed")
            if summary == Shell.offline || summary == Shell.timedOut {
                let detail = summary == Shell.offline ? "unreachable · PRs load once the network is back" : "timed out · PRs load once GitHub answers"
                return [SetupCheck(id: "gh", title: "GitHub CLI", status: .warn, detail: detail, fix: .retry, inconclusive: true)]
            }
            if summary == Shell.ssoRequired {
                return [
                    SetupCheck(
                        id: "gh", title: "GitHub CLI", status: .fail, detail: summary, diagnostic: "\(error)",
                        fix: .github(summary: summary))
                ]
            }
            if (try? await Shell.run(gh, ["auth", "status"])) == nil {
                return [SetupCheck(id: "gh", title: "GitHub CLI", status: .fail, detail: "not signed in", fix: .runInTerminal("gh auth login"))]
            }
            return [
                SetupCheck(
                    id: "gh", title: "GitHub CLI", status: .fail,
                    detail: summary, diagnostic: "\(error)", fix: .retry)
            ]
        }
    }

    func slack() -> SetupCheck { slack(Config.load()) }

    func slack(_ config: Config, claudeInstalled: Bool = SetupCheck.claudeInstalled) -> SetupCheck {
        let title = "ask for review in Slack"
        guard config.slackConfigured else {
            return SetupCheck(id: "slack", title: title, status: .off, detail: "optional · not set up", required: false, fix: .openSlackSettings)
        }
        guard Config.isChannelID(config.slackChannel ?? "") else {
            return SetupCheck(id: "slack", title: title, status: .warn, detail: "not a channel ID", required: false, fix: .openSlackSettings)
        }
        let hasToken = !(config.slackBotToken ?? "").isEmpty
        guard hasToken || claudeInstalled else {
            return SetupCheck(
                id: "slack", title: title, status: .warn, detail: "needs a bot token · Claude Code not installed", required: false,
                fix: .openSlackSettings)
        }
        let how = hasToken ? "bot token" : "posts through Claude Code"
        return SetupCheck(id: "slack", title: title, status: .pass, detail: "set up · \(how)", required: false)
    }

    /// Plain-text report for `--doctor`.
    public static func report(_ checks: [SetupCheck]) -> String {
        let width = checks.map(\.title.count).max() ?? 0
        var lines = checks.map { check -> String in
            let mark: String
            switch check.status {
            case .pass: mark = "✔"
            case .fail: mark = "✘"
            case .warn: mark = "!"
            case .off: mark = "○"
            }
            let detail = [check.detail, check.diagnostic, check.fix.map { "→ \($0.label)" }].compactMap { $0 }.joined(separator: "  ")
            return "\(mark) \(check.title.padding(toLength: width, withPad: " ", startingAt: 0))  \(detail)"
        }
        let problems = checks.filter(\.blocking).count
        lines.append(problems == 0 ? "all required checks pass" : plural(problems, "problem"))
        return lines.joined(separator: "\n")
    }
}

extension SetupCheck {
    /// No Claude Code sign-in on this Mac. Blocking unless another provider already reads.
    /// Without the `claude` command there is nothing to sign in to, so the fix is the install page.
    static var claudeInstalled: Bool { FileManager.default.isExecutableFile(atPath: Shell.which("claude")) }

    static func noClaudeSignIn(required: Bool, installed: Bool = claudeInstalled) -> SetupCheck {
        SetupCheck(
            id: "accounts", title: "Claude sign-in", status: required ? .fail : .off,
            detail: (required ? "" : "optional · ") + (installed ? "none found · run claude and sign in" : "Claude Code not installed"),
            required: required, fix: installed ? .openClaudeCode() : .openClaudeCodePage)
    }

    /// An optional provider row promoted to required: a failure blocks and loses its "optional · ".
    fileprivate var asRequired: SetupCheck {
        SetupCheck(
            id: id, title: title, status: status == .pass ? .pass : .fail,
            detail: detail?.replacingOccurrences(of: "optional · ", with: ""), diagnostic: diagnostic, fix: fix)
    }
}
