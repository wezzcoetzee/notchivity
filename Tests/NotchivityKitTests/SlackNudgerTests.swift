import Foundation
import Testing

@testable import NotchivityKit

@Suite struct SlackNudgerTests {
    @Test func failuresCarryTheirFix() {
        let cases: [(Error, String, SetupCheck.Fix?)] = [
            (ShellError(description: "set slackChannel in config.json"), "no Slack channel set", .openSlackSettings),
            (ShellError(description: "slack: channel_not_found"), "Slack channel not found", .openSlackSettings),
            (ShellError(description: "slack: not_in_channel"), "invite the Slack bot to the channel", .openSlackChannel("C1")),
            (ShellError(description: "slack: invalid_auth"), "Slack token rejected", .openSlackSettings),
            (ShellError(description: "request timed out"), "Slack post timed out", .openSlackChannel("C1")),
            (URLError(.timedOut), "Slack post timed out", .openSlackChannel("C1")),
            (URLError(.notConnectedToInternet), "Slack unreachable", nil),
            (SlackNudger.ClaudeAskError(reason: "no Slack tool"), "Slack via Claude Code failed", .openSlackSettings),
            (ShellError(description: "slack: ratelimited"), "Slack rate limited", nil),
            (ShellError(description: "slack: missing_scope"), "Slack token missing a scope", .openSlackSettings),
            (ShellError(description: "slack: is_archived"), "Slack post failed", .openSlackSettings),
            (SlackNudger.NeedsBotToken(), "Slack needs a bot token", .openSlackSettings),
        ]
        for (error, summary, fix) in cases {
            #expect(SlackNudger.failureSummary(error) == summary)
            #expect(SlackNudger.failureFix(error, channel: "C1") == fix)
        }
    }

    @Test func titlesAreEscapedForMrkdwn() {
        let pr = PullRequest(
            repo: "org/api", number: 7, title: "<!channel> Option<String> & more", url: URL(string: "https://x/7")!,
            branch: "b", updatedAt: .now, ci: .success)
        #expect(SlackNudger.batchMessage([pr]).hasSuffix("• <https://x/7|api#7> &lt;!channel&gt; Option&lt;String&gt; &amp; more"))
    }

    @Test func reasonsAreClaudesWordsOrTheRawSlackCode() {
        #expect(SlackNudger.failureReason(ShellError(description: "slack: is_archived")) == "is_archived")
        #expect(SlackNudger.failureReason(SlackNudger.ClaudeAskError(reason: "no Slack tool")) == "no Slack tool")
        #expect(SlackNudger.failureReason(SlackNudger.ClaudeAskError(reason: "channel_not_found")) == nil)
        #expect(SlackNudger.failureReason(URLError(.notConnectedToInternet)) == nil)
    }

    /// A thread belongs to one channel; legacy bare-id entries are adopted by the current channel,
    /// once: the migration is saved, so a later channel change does not adopt them again.
    @Test func threadsAreKeyedByChannel() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("slack-threads-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let stored = ["web/app#1": "111.1", "C2|web/app#2": "222.2", "C1|web/app#1": "333.3"]
        try JSONEncoder().encode(stored).write(to: file)

        let threads = SlackNudger.loadThreads(channel: "C1", from: file)

        // The keyed entry wins over the legacy one it would collide with.
        #expect(threads[SlackNudger.threadKey("web/app#1", channel: "C1")] == "333.3")
        #expect(threads[SlackNudger.threadKey("web/app#2", channel: "C1")] == nil)
        #expect(threads[SlackNudger.threadKey("web/app#2", channel: "C2")] == "222.2")
        #expect(SlackNudger.loadThreads(channel: "C9", from: file)[SlackNudger.threadKey("web/app#1", channel: "C9")] == nil)
    }
}
