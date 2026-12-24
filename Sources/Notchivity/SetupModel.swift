import AppKit
import NotchivityKit
import UserNotifications

/// Runs the setup checklist on launch and every few seconds while it is on screen.
/// The expanded panel shows the checklist instead of the dashboard until every required
/// check has passed once; later failures are counted in the dashboard header instead. The
/// right-click menu can bring the checklist back any time.
@MainActor
final class SetupModel: ObservableObject {
    @Published private(set) var checks: [SetupCheck] = []
    /// A "retry" click is refetching and rechecking; its link reads "checking…" until done.
    @Published private(set) var retrying = false
    /// User asked for the checklist even though nothing is blocking.
    @Published var pinned = false
    /// Every required check passed at least once, so the dashboard owns the panel from here on.
    /// Kept across launches: a long-time user with an expired token sees the header fault, not the checklist.
    @Published private(set) var everPassed = UserDefaults.standard.bool(forKey: SetupModel.passedKey)
    private static let passedKey = "setupPassed"
    /// Ids of the failing checks set aside with "skip for now", kept across launches for setups that
    /// never pass (no `gh`, Codex only). Failures are still counted in the dashboard header.
    @Published private(set) var skippedIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: SetupModel.skippedKey) ?? [])
    private static let skippedKey = "skippedChecks"

    /// What a fix said for a moment ("copied"), keyed by check id (the fix's `feedbackKey` when it has none).
    @Published private(set) var feedback: [String: String] = [:]
    /// Keys whose "open Claude Code" ran and has not been read again yet; the row reads "waiting for sign-in…".
    @Published private(set) var awaitingSignIn: Set<String> = []
    /// Keys whose Terminal script is still launching (the first one waits on the Automation prompt); the row reads "opening Terminal…".
    @Published private(set) var terminalPending: Set<String> = []
    /// Key (check id, or the fix's `feedbackKey` on the dashboard) to the tool ("codex") whose "open codex" ran and has no reading yet; the link reads "waiting for codex…".
    @Published private(set) var awaitingUsage: [String: String] = [:]
    /// Keys whose bundle is being copied into /Applications; the link reads "copying…".
    @Published private(set) var copying: Set<String> = []
    private var usageWaits: [String: Task<Void, Never>] = [:]
    /// The checklist was on screen when setup first passed, so it stays until the panel closes.
    private var pinnedByPass = false
    /// Set by the app while the expanded panel is open.
    var panelExpanded = false
    private var feedbackClears: [String: Task<Void, Never>] = [:]

    static let recheckInterval: TimeInterval = 10
    /// How long a row waits for a Codex or Grok reading after its tool was opened.
    static let usageWait: Duration = .seconds(60)
    /// Time to sign in after "open Claude Code" before the one recheck.
    static let signInRecheckDelay: Duration = .seconds(20)

    var blocking: Int { checks.filter(\.blocking).count }
    var hasRun: Bool { !checks.isEmpty }
    /// Every failing check was set aside, so nothing takes the panel or shows under the notch
    /// until one outside that set fails.
    private var skipped: Bool {
        let failing = Set(checks.filter(\.blocking).map(\.id))
        return !failing.isEmpty && failing.isSubset(of: skippedIDs)
    }

    /// Before the first checks finish on a Mac that never passed setup, the checklist already shows
    /// "running checks…", so the panel does not swap under the pointer. Not when failures were already
    /// skipped: the run would confirm them and swap the panel away under the pointer.
    var visible: Bool { pinned || (!everPassed && ((!hasRun && skippedIDs.isEmpty) || (blocking > 0 && !skipped))) }

    /// The "N to set up" under the notch: nothing once setup passed or its failures were skipped.
    var outstanding: Int { everPassed || skipped ? 0 : blocking }

    /// Failing and warning rows, which head the checklist as "N to fix" once setup has passed.
    var toFix: Int { checks.filter { $0.status == .fail || $0.status == .warn }.count }

    /// Setup's failures until it has passed once, then every fail and warn row.
    private var pending: Int { everPassed ? toFix : blocking }

    /// The checklist's count line, shared by the panel and Settings.
    var headline: String {
        guard hasRun else { return "running checks…" }
        if pending == 0 { return optionalToDo.isEmpty ? "setup done" : "setup done · \(optionalToDo.count) optional off" }
        return everPassed ? "\(pending) to fix" : "\(pending) to set up"
    }

    /// Amber like the same label under the notch, so the two counts read as one number.
    var headlineNeedsLook: Bool { pending > 0 }

    /// macOS's answer to the notification prompt; nil until read, and when the app cannot post at all.
    @Published private(set) var notificationStatus: UNAuthorizationStatus?

    /// What lets notifications through, nil once they are allowed.
    var notificationFix: SetupCheck.Fix? {
        switch notificationStatus {
        case .notDetermined: return .allowNotifications
        case .denied: return .openNotificationSettings
        default: return nil
        }
    }

    var notificationDetail: String? {
        switch notificationStatus {
        case .notDetermined: return "not allowed yet"
        case .denied: return "denied"
        default: return nil
        }
    }

    func refreshNotificationStatus() {
        Task { await readNotificationStatus() }
    }

    private func readNotificationStatus() async {
        notificationStatus = Notifier.shared.available ? await UNUserNotificationCenter.current().notificationSettings().authorizationStatus : nil
    }

    /// Failures can still be set aside; after setup passed the checklist only closes.
    var skippable: Bool { !everPassed && blocking > 0 }

    /// The very first run of checks on a Mac that reads Claude through its own keychain item, when
    /// the macOS prompt appears with no context of its own. Never again once any run has completed.
    var firstRunInFlight: Bool {
        !hasRun && (demoFirstRun || !UserDefaults.standard.bool(forKey: Self.firstRunDoneKey) && !Config.load().usesCLIProxy && hasClaudeAccount)
    }

    private var demoFirstRun = false

    private static let firstRunDoneKey = "firstRunDone"

    private lazy var hasClaudeAccount = !ClaudeAccountDiscovery.discover().isEmpty

    /// Required checks that need a look, failing first, then warnings, then switched off.
    var requiredToDo: [SetupCheck] {
        func rank(_ status: SetupCheck.Status) -> Int {
            switch status {
            case .fail: return 0
            case .warn: return 1
            case .off, .pass: return 2
            }
        }
        return checks.filter { $0.required && $0.status != .pass }.enumerated()
            .sorted { (rank($0.element.status), $0.offset) < (rank($1.element.status), $1.offset) }.map(\.element)
    }

    var optionalToDo: [SetupCheck] { checks.filter { !$0.required && $0.status != .pass } }

    /// A Codex or Grok row is showing without a reading (or waiting for one), so usage is
    /// re-read on every recheck instead of on its own interval.
    var needsLocalUsage: Bool { !awaitingUsage.isEmpty || checks.contains { $0.unreadLocalTool != nil } }

    /// The optional checks still off, for the welcome peek: "launch at login and 2 more optional".
    var optionalOffSummary: String? {
        let titles = optionalToDo.map(\.title)
        guard let first = titles.first else { return nil }
        switch titles.count {
        case 1: return "\(first) optional"
        case 2: return "\(first) and \(titles[1]) optional"
        default: return "\(first) and \(titles.count - 1) more optional"
        }
    }

    /// Passing checks, required and optional, folded into one "N passed" line until shown.
    var passed: [SetupCheck] { checks.filter { $0.status == .pass } }
    @Published private(set) var showPassed = false

    func togglePassed() {
        showPassed.toggle()
        if !visibleRows.contains(where: { $0.id == focusedCheck }) { focusedCheck = nil }
    }

    /// The rows on screen, in screen order, for the arrow keys.
    var visibleRows: [SetupCheck] { requiredToDo + (showPassed ? passed : []) + optionalToDo }

    @Published private(set) var focusedCheck: String?

    func moveFocus(by step: Int) {
        let rows = visibleRows
        guard !rows.isEmpty else { return }
        let next = focusedCheck.flatMap { id in rows.firstIndex { $0.id == id } }.map { min(max($0 + step, 0), rows.count - 1) } ?? 0
        focusedCheck = rows[next].id
        announce(rows[next].spokenSummary)
    }

    /// Whether Return does anything on the focused row.
    var focusedHasFix: Bool { focusedFix != nil }

    private var focusedFix: SetupCheck.Fix? { checks.first { $0.id == focusedCheck }?.fix }

    func applyFocused() {
        guard let fix = focusedFix else {
            return announce("no fix for this row")
        }
        apply(fix, for: focusedCheck)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Opens the checklist over the dashboard and re-runs it, from the header or the menu.
    func pin() { pin(focusFirst: false) }

    /// With `focusFirst`, the first row takes keyboard focus as soon as there is one, which
    /// is after the first run on a launch that has not run the checks yet.
    func pin(focusFirst: Bool) {
        pinned = true
        if focusFirst { focusFirstRow() }
        startRechecking()
        Task {
            await run()
            if focusFirst { focusFirstRow() }
        }
    }

    private func focusFirstRow() {
        if focusedCheck == nil { moveFocus(by: 0) }
    }

    /// Esc: puts the checklist away without setting it aside; it returns while checks still fail.
    func collapse() {
        panelClosed()
        pinned = false
    }

    /// The panel went away: the next open starts on the top of the list with passed rows folded,
    /// and a checklist kept up by setup passing under the pointer gives way to the dashboard.
    func panelClosed() {
        focusedCheck = nil
        showPassed = false
        if pinnedByPass {
            pinnedByPass = false
            pinned = false
        }
    }

    /// "skip for now" / "close" / S: while setup has not passed, also stops the checklist taking the panel over while only these checks fail.
    func skip() {
        collapse()
        guard skippable else { return }
        skippedIDs = Set(checks.filter(\.blocking).map(\.id))
        UserDefaults.standard.set(Array(skippedIDs), forKey: Self.skippedKey)
    }

    /// Supply the app's latest readings so the checks do not poll the APIs on their own.
    var usageProvider: () async -> [AccountUsage] = { [] }
    var prsProvider: () async -> SetupDoctor.PRResult? = { nil }
    var openSettings: () -> Void = {}
    var openUsageSettings: () -> Void = {}
    /// Refetches usage and PRs regardless of their intervals, so "retry" means retry.
    var refresh: () async -> Void = {}
    var fixApplied: () -> Void = {}
    /// Called once per launch, when every required check first passes.
    var firstPassed: () -> Void = {}

    /// A run requested mid-run queues one more and waits for it, so a "retry" sees its own result.
    func run() async {
        if let current {
            rerun = true
            return await current.value
        }
        let task = Task {
            let onScreen = visible && panelExpanded
            repeat {
                rerun = false
                let before = visibleRows
                checks = await SetupDoctor().run(usage: await usageProvider(), prs: await prsProvider(), extra: await appChecks())
                awaitingUsage = awaitingUsage.filter { _, tool in checks.contains { $0.unreadLocalTool == tool } }
                refocus(after: before)
                UserDefaults.standard.set(true, forKey: Self.firstRunDoneKey)
            } while rerun
            // An offline first launch (a warn, not a failure) must not latch: the network may be
            // masking a sign-in problem. Other warnings (a rate limit, a stale proxy) do not hold it.
            if blocking == 0, !checks.contains(where: \.inconclusive), !everPassed {
                everPassed = true
                UserDefaults.standard.set(true, forKey: Self.passedKey)
                if onScreen, !pinned {
                    pinned = true
                    pinnedByPass = true
                }
                firstPassed()
            }
        }
        current = task
        await task.value
        current = nil
    }

    /// A focused row that folded away (its fix worked) hands focus to the row now at its place,
    /// and says so, instead of leaving the highlight and the legend on nothing.
    private func refocus(after before: [SetupCheck]) {
        guard let focusedCheck, let index = before.firstIndex(where: { $0.id == focusedCheck }) else { return }
        let rows = visibleRows
        guard !rows.contains(where: { $0.id == focusedCheck }) else { return }
        guard !rows.isEmpty else { return self.focusedCheck = nil }
        let next = rows[min(index, rows.count - 1)]
        self.focusedCheck = next.id
        announce(next.spokenSummary)
    }

    private var current: Task<Void, Never>?
    private var rerun = false

    /// Fixed checklist for `--gallery`, bypassing every check.
    func loadDemo(_ checks: [SetupCheck]) {
        self.checks = checks
        everPassed = blocking == 0
    }

    /// `--gallery` state of the first launch: no checks yet, the macOS prompt pending.
    func loadDemoFirstRun() {
        checks = []
        everPassed = false
        demoFirstRun = true
    }

    private var recheckTask: Task<Void, Never>?

    /// Keep rechecking while visible so fixes show up on their own. Until a clean pass has
    /// latched (skipped while failing, or an offline start with only warnings) it rechecks every
    /// minute, so "N to set up" clears and the latch lands once things recover. Once setup has
    /// passed and the checklist is closed, the loop exits instead of waking every 10 seconds.
    func startRechecking() {
        guard recheckTask == nil else { return }
        recheckTask = Task {
            defer { recheckTask = nil }
            var lastRun = Date.distantPast
            while !Task.isCancelled {
                if visible {
                    await run()
                    lastRun = Date()
                } else if hasRun && !everPassed {
                    if Date().timeIntervalSince(lastRun) >= 60 {
                        await run()
                        lastRun = Date()
                    }
                } else if everPassed {
                    return
                }
                try? await Task.sleep(for: .seconds(Self.recheckInterval))
            }
        }
    }

    private func appChecks() async -> [SetupCheck] {
        var checks: [SetupCheck] = []
        await readNotificationStatus()
        if Notifier.shared.available {
            if let detail = notificationDetail {
                checks.append(
                    SetupCheck(
                        id: "notifications", title: "notifications", status: .off,
                        detail: "optional · \(detail) · peeks still work", required: false, fix: notificationFix))
            } else {
                checks.append(SetupCheck(id: "notifications", title: "notifications", status: .pass, detail: "allowed", required: false))
            }
        } else {
            checks.append(
                SetupCheck(
                    id: "notifications", title: "notifications", status: .off,
                    detail: "optional · unavailable · needs Notchivity in /Applications", required: false))
        }
        let inApplications = LoginItemManager.inApplications
        if LoginItemManager.shared.isEnabled {
            checks.append(SetupCheck(id: "login", title: "launch at login", status: .pass, detail: "on", required: false))
        } else if inApplications {
            checks.append(SetupCheck(id: "login", title: "launch at login", status: .off, detail: "optional · off", required: false, fix: .enableLoginItem))
        } else {
            checks.append(
                SetupCheck(
                    id: "login", title: "launch at login", status: .off,
                    detail: "optional · off · needs Notchivity in /Applications", required: false,
                    fix: Notifier.shared.available ? .moveToApplications : nil))
        }
        return checks
    }

    /// Returns a few words for the link to show for a moment when the click has no other visible
    /// effect: "copied", "copied, paste in Terminal" when Terminal automation was refused, or a
    /// failure; the same words land in `feedback` under `checkID` (the fix's `feedbackKey` without one).
    /// A retry instead shows "checking…" through `retrying` for as long as it runs.
    @discardableResult
    func apply(_ fix: SetupCheck.Fix, for checkID: String? = nil) -> String? {
        let key = checkID ?? fix.feedbackKey
        let said = perform(fix, key: key)
        if let said { show(said, for: key) }
        return said
    }

    private func show(_ said: String, for key: String) {
        feedback[key] = said
        feedbackClears[key]?.cancel()
        feedbackClears[key] = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            feedback[key] = nil
        }
    }

    private func perform(_ fix: SetupCheck.Fix, key: String) -> String? {
        fixApplied()
        var feedback: String?
        switch fix {
        case .openClaudeCode(let directory):
            guard !awaitingSignIn.contains(key), !terminalPending.contains(key) else { return nil }
            runInTerminal(directory.map { "CLAUDE_CONFIG_DIR='\($0.replacingOccurrences(of: "'", with: "'\\''"))' claude" } ?? "claude", key: key)
            awaitSignIn(key)
        case .openClaudeCodePage:
            NSWorkspace.shared.open(URL(string: "https://claude.com/product/claude-code")!)
        case .retry, .askAgain:
            guard !retrying else { return nil }
            retrying = true
            Task {
                await refresh()
                await run()
                retrying = false
            }
            return nil
        case .copy(let command):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            feedback = "copied"
        case .runInTerminal(let command):
            runInTerminal(command, key: key)
            if checks.contains(where: { $0.unreadLocalTool == command }) { awaitUsage(command, key: key) }
        case .openGitHubCLIPage:
            NSWorkspace.shared.open(URL(string: "https://cli.github.com")!)
        case .allowNotifications:
            Notifier.shared.requestAuthorization()
        case .openNotificationSettings:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        case .openSlackChannel(let id):
            if let url = URL(string: "https://slack.com/app_redirect?channel=\(id)") { NSWorkspace.shared.open(url) }
        case .openSlackSettings:
            openSettings()
        case .openUsageSettings:
            openUsageSettings()
        case .enableLoginItem:
            LoginItemManager.shared.setEnabled(true)
        case .moveToApplications:
            moveToApplications(key: key)
        }
        Task {
            try? await Task.sleep(for: .seconds(1))
            await run()
        }
        return feedback
    }

    /// Marks the row as waiting for a sign-in and rechecks once, after the user has had time to finish.
    private func awaitSignIn(_ key: String) {
        awaitingSignIn.insert(key)
        Task {
            try? await Task.sleep(for: Self.signInRecheckDelay)
            await refresh()
            await run()
            awaitingSignIn.remove(key)
        }
    }

    /// Marks the link as waiting for its tool's first reading and re-reads usage every `recheckInterval`
    /// until one lands or `usageWait` passes, whether or not the checklist is on screen.
    private func awaitUsage(_ tool: String, key: String) {
        awaitingUsage[key] = tool
        usageWaits[key]?.cancel()
        usageWaits[key] = Task {
            let deadline = ContinuousClock.now + Self.usageWait
            while ContinuousClock.now < deadline, awaitingUsage[key] == tool {
                try? await Task.sleep(for: .seconds(Self.recheckInterval))
                guard !Task.isCancelled else { return }
                await refresh()
                await run()
            }
            if awaitingUsage[key] == tool { awaitingUsage[key] = nil }
        }
    }

    /// Runs a command in a new Terminal window. The script runs off the main thread, since the first
    /// one waits on the Automation prompt; if Terminal automation is refused the command is copied
    /// instead and the row says so.
    private func runInTerminal(_ command: String, key: String) {
        guard terminalPending.insert(key).inserted else { return }
        Task {
            defer { terminalPending.remove(key) }
            guard await !Task.detached(operation: { Self.openInTerminal(command) }).value else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            show("copied, paste in Terminal", for: key)
        }
    }

    private nonisolated static func openInTerminal(_ command: String) -> Bool {
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\" to do script \"\(quoted)\"\ntell application \"Terminal\" to activate"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        return error == nil
    }

    /// Copies the bundle into /Applications off the main thread, staging the copy and swapping it in so
    /// a failed copy never costs the installed app, then relaunches from there. The link reads "copying…"
    /// meanwhile; a failed copy or relaunch says so on the row.
    private func moveToApplications(key: String) {
        guard copying.insert(key).inserted else { return }
        Task {
            defer { copying.remove(key) }
            guard let target = await Task.detached(operation: { Self.copyToApplications() }).value else {
                return show("could not copy to /Applications", for: key)
            }
            // The running copy shares the bundle id, so without this LaunchServices would just activate it.
            let relaunch = NSWorkspace.OpenConfiguration()
            relaunch.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: target, configuration: relaunch) { _, error in
                Task { @MainActor in
                    if error == nil { NSApp.terminate(nil) } else { self.show("could not relaunch", for: key) }
                }
            }
        }
    }

    /// The installed copy's URL, or nil if the copy failed.
    private nonisolated static func copyToApplications() -> URL? {
        let fileManager = FileManager.default
        let source = Bundle.main.bundleURL
        let applications = URL(fileURLWithPath: "/Applications")
        let target = applications.appendingPathComponent(source.lastPathComponent)
        do {
            let staging = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: applications, create: true)
            defer { try? fileManager.removeItem(at: staging) }
            let staged = staging.appendingPathComponent(source.lastPathComponent)
            try fileManager.copyItem(at: source, to: staged)
            if fileManager.fileExists(atPath: target.path) {
                _ = try fileManager.replaceItemAt(target, withItemAt: staged)
            } else {
                try fileManager.moveItem(at: staged, to: target)
            }
            return target
        } catch {
            return nil
        }
    }
}
