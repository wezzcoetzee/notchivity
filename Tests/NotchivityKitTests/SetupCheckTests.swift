import Foundation
import Testing

@testable import NotchivityKit

@Suite struct SetupCheckTests {
    @Test func usageReadingsBecomeChecks() {
        let checks = SetupDoctor().usageChecks([
            AccountUsage(id: "a", label: "idexx", sessionPct: 13, weeklyPct: 63),
            AccountUsage(id: "b", label: "ezyvet", failure: .keychain),
            AccountUsage(id: "c", label: "other", failure: .http(401)),
            AccountUsage(id: "d", label: "limited", failure: .http(429)),
        ])
        #expect(checks.map(\.status) == [.pass, .pass, .fail, .fail, .warn])
        #expect(checks[1].detail == "session 13% · week 63%")
        #expect(checks[2].fix == .askAgain)
        #expect(checks[2].fix?.label == "ask again")
        #expect(checks[3].fix == .openClaudeCode())
        #expect(checks.filter(\.blocking).count == 2)
    }

    @Test func slackChannelMustBeAnID() {
        #expect(["C0123ABCDEF", "G0123ABCDEF", "D0123ABCDEF"].allSatisfy(Config.isChannelID))
        #expect(!["#eng-reviews", "eng", "c0123abcdef", "C012"].contains(where: Config.isChannelID))
        func status(_ channel: String?) -> SetupCheck.Status { SetupDoctor().slack(Config(slackChannel: channel), claudeInstalled: true).status }
        #expect(status(nil) == .off)
        #expect(status("#eng-reviews") == .warn)
        #expect(status("C0123ABCDEF") == .pass)
        #expect(SetupDoctor().slack(Config(slackChannel: "eng")).detail == "not a channel ID")
        #expect(SetupDoctor().slack(Config(slackChannel: "C0123ABCDEF"), claudeInstalled: true).detail == "set up · posts through Claude Code")
        let noClaude = SetupDoctor().slack(Config(slackChannel: "C0123ABCDEF"), claudeInstalled: false)
        #expect(noClaude.status == .warn)
        #expect(noClaude.detail == "needs a bot token · Claude Code not installed")
        #expect(SetupDoctor().slack(Config(slackChannel: "C0123ABCDEF", slackBotToken: "xoxb-1"), claudeInstalled: false).status == .pass)
        #expect(SetupDoctor().slack(Config(slackChannel: "C0123ABCDEF", slackBotToken: "xoxb-1")).detail == "set up · bot token")
    }

    @Test func pastedSlackLinkSavesItsChannelID() {
        #expect(Config.channelID(from: " https://acme.slack.com/archives/C0123ABCDEF?thread_ts=1 ") == "C0123ABCDEF")
        #expect(Config.channelID(from: "https://acme.slack.com/archives/C0123ABCDEF/p1700000000") == "C0123ABCDEF")
        #expect(Config.channelID(from: " C0123ABCDEF ") == "C0123ABCDEF")
        #expect(Config.channelID(from: "#eng") == "#eng")
    }

    @Test func terminalFixesReadAsActions() {
        #expect(SetupCheck.Fix.runInTerminal("gh auth login").label == "sign in to gh")
        #expect(SetupCheck.Fix.runInTerminal("brew install gh").label == "install gh")
    }

    @Test func fixesKeyByTheirAccountAndGitHubSSOGetsItsOwn() {
        let work = SetupCheck.Fix.openClaudeCode(configDirectory: "/work")
        #expect(work.feedbackKey != SetupCheck.Fix.openClaudeCode(configDirectory: "/home").feedbackKey)
        #expect(SetupCheck.Fix.github(summary: Shell.ssoRequired) == .runInTerminal("gh auth refresh"))
        #expect(SetupCheck.Fix.runInTerminal("gh auth refresh").label == "authorize gh")
        #expect(SetupCheck.Fix.github(summary: "PR fetch failed") == .retry)
        #expect(SetupCheck.Fix.github(summary: Shell.notInstalled) == SetupCheck.Fix.installGitHub)
    }

    @Test func codexAndGrokFailuresOpenTheirTool() {
        for failure in [UsageError.unreadable, .http(404), .other("no usage recorded yet")] {
            #expect(AccountUsage(id: "g", label: "grok", provider: .grok, failure: failure).fix == .runInTerminal("grok"))
        }
        #expect(AccountUsage(id: "c", label: "codex", provider: .codex, failure: .http(429)).fix == nil)
    }

    @Test func noAccountsIsOneBlockingCheck() {
        let checks = SetupDoctor().usageChecks([])
        #expect(checks.count == 1)
        #expect(checks[0].blocking)
        #expect([.openClaudeCode(), .openClaudeCodePage].contains(checks[0].fix))
    }

    @Test func grokChecksAreOptionalAndDescribeOnlyItsAllowance() async {
        let doctor = SetupDoctor()
        #expect(await doctor.grokChecks(usage: []).isEmpty)
        let readings = [
            AccountUsage(id: "grok", label: "grok", provider: .grok, weeklyPct: 64),
            AccountUsage(id: "monthly", label: "grok", provider: .grok, monthlyPct: 25),
            AccountUsage(id: "missing", label: "grok", provider: .grok, failure: .unreadable),
        ]
        let checks = await doctor.grokChecks(usage: readings)
        #expect(checks.map(\.status) == [.pass, .pass, .warn])
        #expect(checks[0].detail == "optional · week 64%")
        #expect(checks[1].detail == "optional · month 25%")
        #expect(checks.allSatisfy { !$0.required && !$0.blocking })
    }
}

@Suite struct ProviderRequirementTests {
    @Test func codexOnlySetupDoesNotNeedClaude() async {
        let codex = AccountUsage(id: "codex", label: "Codex", provider: .codex, sessionPct: 10)
        let checks = await SetupDoctor().quotaChecks(usage: [codex], config: Config())
        let claude = checks.first { $0.id == "accounts" }
        #expect(claude?.required == false)
        #expect(claude?.blocking == false)
    }

    @Test func anyCodexSignInMakesClaudeOptionalAndLeadsWithCodexUntilItReads() async {
        let unread = AccountUsage(id: "codex", label: "codex", provider: .codex, failure: .other("no usage recorded yet, run codex once"))
        let checks = await SetupDoctor().quotaChecks(usage: [unread], config: Config())
        #expect(checks.first { $0.id == "accounts" }?.required == false)
        let codex = checks.first { $0.id == "usage.codex" }
        #expect(codex?.blocking == true)
        #expect(codex?.fix == .runInTerminal("codex"))
        #expect(codex?.detail?.hasPrefix("optional") == false)
    }

    @Test func claudeNotInstalledOffersTheInstallPage() {
        #expect(SetupCheck.noClaudeSignIn(required: true, installed: false).fix == .openClaudeCodePage)
        #expect(SetupCheck.noClaudeSignIn(required: true, installed: true).fix == .openClaudeCode())
        #expect(SetupCheck.Fix.openClaudeCodePage.label == "get Claude Code")
    }

    @Test func noProviderAtAllStillBlocks() async {
        let checks = await SetupDoctor().quotaChecks(usage: [], config: Config())
        #expect(checks.first { $0.id == "accounts" }?.blocking == true)
    }
}

@Suite struct ShellTests {
    @Test func timeoutReadsAsTimedOut() async {
        do {
            _ = try await Shell.run("/bin/sleep", ["5"], timeout: 0.2)
            Issue.record("expected a timeout")
        } catch {
            #expect("\(error)" == "timed out")
        }
    }

    @Test func summaryNamesATimeoutApartFromBeingOffline() {
        #expect(Shell.summary(ShellError(description: "timed out"), fallback: "x") == Shell.timedOut)
        #expect(Shell.summary(URLError(.timedOut), fallback: "x") == Shell.timedOut)
        #expect(Shell.summary(URLError(.notConnectedToInternet), fallback: "x") == Shell.offline)
    }
}
