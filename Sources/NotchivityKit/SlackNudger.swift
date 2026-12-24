import Foundation

/// Posts "please review" requests to Slack. With a bot token it calls chat.postMessage;
/// without one it shells out to `claude -p` and lets its Slack MCP send the message.
/// The first ask for a PR posts the URL top-level and remembers the thread; later asks
/// nudge inside that thread. Several PRs at once go out as one list message, which then
/// becomes the thread for each of them.
public struct SlackNudger {
    /// `nudged`: a later ask, posted as a reminder in the PR's existing thread.
    public enum Outcome { case posted, nudged }

    let config: Config
    static let threadsFile = Config.directory.appendingPathComponent("slack-threads.json")

    public init(config: Config = .load()) { self.config = config }

    /// No bot token, so asks go through `claude -p`, which can be cancelled after Slack took the message.
    public var postsViaClaude: Bool { config.slackBotToken?.isEmpty ?? true }

    public func askForReview(_ prs: [PullRequest]) async throws -> Outcome {
        guard let channel = config.slackChannel, !channel.isEmpty else {
            throw ShellError(description: "set slackChannel in \(Config.file.path)")
        }
        guard let first = prs.first else { throw ShellError(description: "no PRs selected") }
        if postsViaClaude, !SetupCheck.claudeInstalled { throw NeedsBotToken() }
        var threads = Self.loadThreads(channel: channel)
        if prs.count == 1, let ts = threads[Self.threadKey(first.id, channel: channel)] {
            _ = try await post(":eyes: still needs a review please: *\(Self.escaped(first.title))*\n\(first.url.absoluteString)", channel: channel, thread: ts)
            return .nudged
        }
        let text = prs.count == 1 ? first.url.absoluteString : Self.batchMessage(prs)
        let ts = try await post(text, channel: channel, thread: nil)
        for pr in prs { threads[Self.threadKey(pr.id, channel: channel)] = ts }
        Self.saveThreads(threads)
        return .posted
    }

    /// A thread's ts only means something in the channel it was posted to, so a channel change
    /// starts each PR afresh instead of replying to a thread the new channel does not have.
    static func threadKey(_ prID: String, channel: String) -> String { "\(channel)|\(prID)" }

    public static func batchMessage(_ prs: [PullRequest]) -> String {
        ([":eyes: \(plural(prs.count, "PR")) waiting for review please:"]
            + prs.map { "• <\($0.url.absoluteString)|\($0.shortRef)> \(escaped($0.title))" }).joined(separator: "\n")
    }

    /// A PR title as literal mrkdwn text, so "Option<String>" survives and "<!channel>" pings no one.
    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    func post(_ text: String, channel: String, thread: String?) async throws -> String {
        if !postsViaClaude, let token = config.slackBotToken {
            return try await postViaToken(text, channel: channel, thread: thread, token: token)
        }
        return try await postViaClaude(text, channel: channel, thread: thread)
    }

    func postViaToken(_ text: String, channel: String, thread: String?, token: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://slack.com/api/chat.postMessage")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["channel": channel, "text": text, "unfurl_links": false]
        if let thread { body["thread_ts"] = thread }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await NetworkSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 429 { throw ShellError(description: "slack: ratelimited") }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard json?["ok"] as? Bool == true, let ts = json?["ts"] as? String else {
            throw ShellError(description: "slack: \(json?["error"] as? String ?? "no ts")")
        }
        return ts
    }

    func postViaClaude(_ text: String, channel: String, thread: String?) async throws -> String {
        let hint = thread.map { " Post it as a threaded reply to the message with timestamp \($0) (pass that as thread_ts to the tool)." } ?? ""
        let prompt = """
            Send EXACTLY this message to Slack channel \(channel) using your Slack send-message tool.\(hint) Do not edit or add anything.

            \(text)

            After the tool returns, reply with a single line "SLACK_OK <ts>" using the message timestamp the tool returned. \
            If you cannot send it, reply "SLACK_FAIL <reason>" and nothing else. Never reply SLACK_OK unless the tool actually returned a timestamp.
            """
        let data: Data
        do {
            data = try await Shell.run(Shell.which("claude"), ["-p", prompt, "--max-turns", "6"], timeout: 120)
        } catch {
            throw ClaudeAskError(reason: "\(error)")
        }
        let out = String(decoding: data, as: UTF8.self)
        if let match = out.firstMatch(of: #/SLACK_OK\s+(\S+)/#) { return String(match.1) }
        let reason = out.firstMatch(of: #/SLACK_FAIL\s+(.+)/#).map { String($0.1) } ?? "Slack MCP did not confirm delivery"
        throw ClaudeAskError(reason: reason)
    }

    /// An ask sent through `claude -p` (no bot token) that did not go out, with Claude Code's reason.
    struct ClaudeAskError: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }

    /// No bot token and no `claude` to post through: the ask cannot run at all.
    struct NeedsBotToken: Error, CustomStringConvertible {
        var description: String { "slack: needs a bot token" }
    }

    static func loadThreads(channel: String, from file: URL = threadsFile) -> [String: String] {
        guard let data = try? Data(contentsOf: file),
            let stored = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        // Files from before threads were keyed by channel hold bare PR ids ("owner/repo#1"),
        // posted to whichever channel was set then; the current one is the best guess.
        // Written back at once: a nudge never saves, so an unsaved migration would re-adopt the
        // same bare ids under whatever channel is set on the next load.
        let legacy = stored.keys.filter { !$0.contains("|") }
        guard !legacy.isEmpty else { return stored }
        var threads: [String: String] = [:]
        for key in legacy { threads[threadKey(key, channel: channel)] = stored[key] }
        for (key, ts) in stored where key.contains("|") { threads[key] = ts }
        saveThreads(threads, to: file)
        return threads
    }

    static func saveThreads(_ threads: [String: String], to file: URL = threadsFile) {
        try? Config.prepareDirectory()
        try? JSONEncoder().encode(threads).write(to: file, options: .atomic)
    }

    enum Failure {
        case needsToken, noChannel, channelNotFound, notInChannel, badToken, rateLimited, missingScope, timeout, offline
        case other(code: String?)
        /// The `claude -p` fallback failed for a reason not classified above ("no Slack tool").
        case viaClaude(reason: String)
    }

    /// Classifies a failed ask from the Slack API error code or the `claude -p` fallback's reply.
    static func failure(_ error: Error) -> Failure {
        if error is NeedsBotToken { return .needsToken }
        let text = "\(error)".lowercased()
        if text.contains("slackchannel") { return .noChannel }
        if text.contains("channel_not_found") { return .channelNotFound }
        if text.contains("not_in_channel") { return .notInChannel }
        if text.contains("invalid_auth") || text.contains("not_authed") || text.contains("token_revoked") { return .badToken }
        if text.contains("ratelimited") { return .rateLimited }
        if text.contains("missing_scope") { return .missingScope }
        if text.contains("timed out") || text.contains("timeout") { return .timeout }
        if let url = error as? URLError { return url.code == .timedOut ? .timeout : .offline }
        if let claude = error as? ClaudeAskError { return .viaClaude(reason: claude.reason) }
        return .other(code: (error as? ShellError)?.description.firstMatch(of: #/^slack: (\S+)$/#).map { String($0.1) })
    }

    public static func failureSummary(_ error: Error) -> String {
        switch failure(error) {
        case .needsToken: return "Slack needs a bot token"
        case .noChannel: return "no Slack channel set"
        case .channelNotFound: return "Slack channel not found"
        // The bot's name is not known here, so the line says the fix instead of linking it.
        case .notInChannel: return "invite the Slack bot to the channel"
        case .badToken: return "Slack token rejected"
        case .rateLimited: return "Slack rate limited"
        case .missingScope: return "Slack token missing a scope"
        case .timeout: return "Slack post timed out"
        case .offline: return "Slack unreachable"
        case .viaClaude: return "Slack via Claude Code failed"
        case .other: return "Slack post failed"
        }
    }

    /// The detail behind a failure, for the status line's tooltip: Claude Code's own words for a failed
    /// `claude -p` ask, or the raw Slack error code of an unclassified token failure; nil otherwise.
    public static func failureReason(_ error: Error) -> String? {
        switch failure(error) {
        case .viaClaude(let reason): return reason
        case .other(let code): return code
        default: return nil
        }
    }

    /// The link beside a failed ask. A missing bot opens the channel, where "/invite" goes. A timeout
    /// opens it too, since Slack may have taken the post anyway and a retry would repeat it. No network
    /// has none: the failed PRs stay selected, so the selection line is the retry.
    public static func failureFix(_ error: Error, channel: String? = Config.load().slackChannel) -> SetupCheck.Fix? {
        switch failure(error) {
        case .needsToken, .noChannel, .channelNotFound, .badToken, .missingScope, .viaClaude, .other: return .openSlackSettings
        case .notInChannel, .timeout: return channel.map(SetupCheck.Fix.openSlackChannel)
        case .offline, .rateLimited: return nil
        }
    }
}
