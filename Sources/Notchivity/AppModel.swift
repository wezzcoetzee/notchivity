import AppKit
import NotchivityKit

/// Owns both data sources, diffs each fetch against the last, and fans events out to the
/// peek queue and Notification Center.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var accounts: [AccountUsage] = [] { didSet { announceFaultChange() } }
    @Published private(set) var prs: [PullRequest] = []
    @Published private(set) var me = ""
    @Published private(set) var prFailure: Error? { didSet { announceFaultChange() } }
    @Published private(set) var lastUsageAt: Date?
    @Published private(set) var lastPRsAt: Date?
    /// This week's tokens at API list prices; nil until read, or when Claude Code has no logs.
    @Published private(set) var spend: Spend?
    @Published private(set) var peek: Event? {
        didSet { if let peek, peek != oldValue { announce([peek.headline, peek.detail].compactMap { $0 }.joined(separator: ", ")) } }
    }
    @Published private(set) var slackStatus: SlackStatus?
    /// "view all" toggled in the expanded PR list; reset when the panel collapses.
    @Published var showAllPRs = false
    /// PR ids picked with Cmd-click or "Select" for one batched Slack ask; reset when the panel collapses.
    @Published var selectedPRs: Set<String> = []
    /// The highlighted row: set by hover and by the arrow keys, so both share one highlight.
    @Published private(set) var focusedPR: String?
    /// The row the arrow keys last moved to, for a scrolling list to bring into view. Hover
    /// leaves it alone so the list never scrolls under the pointer.
    @Published private(set) var scrollTarget: String?
    /// The highlight came from the arrow keys, so the row also shows the keyboard focus edge.
    @Published private(set) var focusFromKeyboard = false
    /// Bumped on a timer so countdowns and "updated Ns ago" re-render.
    @Published private(set) var now = Date()

    static let prInterval: TimeInterval = 60

    let setup = SetupModel()
    /// Pins the setup checklist and opens its panel the keyboard way; set by the primary window controller.
    var openChecklist: () -> Void = {}
    private let usageReader = UsageReader()
    private let prFetcher = PRFetcher()
    private let spendReader = SpendReader()
    @Published private(set) var lastSpendAt: Date?
    private var spendRefreshing = false
    private let settings = Settings.shared
    private var peekQueue: [Event] = []
    private var peekTask: Task<Void, Never>?
    private var prRefresh: Task<Void, Never>?
    private var usageRefresh: Task<Void, Never>?
    private var lastPRAttemptAt: Date?
    private var consecutivePRFailures = 0
    private var slackStatusClear: Task<Void, Never>?

    struct SlackStatus {
        let text: String
        var failed = false
        var posting = false
        var fix: SetupCheck.Fix?
        /// The underlying reason, shown on hover, when the summary had to be short.
        var help: String?
    }

    /// Settings › PRs with the Slack channel field focused.
    private func openSlackSettings() {
        SettingsWindowController.shared.show(model: self, tab: .prs, focusSlack: true)
    }

    func start() {
        setup.usageProvider = { [weak self] in
            guard let self else { return [] }
            if usageIsStale || setup.needsLocalUsage { await refreshUsage() }
            return accounts
        }
        setup.openSettings = { [weak self] in self?.openSlackSettings() }
        Notifier.shared.openChecklist = { [weak self] in self?.openChecklist() }
        setup.openUsageSettings = { [weak self] in
            guard let self else { return }
            SettingsWindowController.shared.show(model: self, tab: .usage)
        }
        // A fix (open Claude Code, retry) earns a fresh round of quick retries to pick it up.
        setup.fixApplied = { [weak self] in self?.transientStreak = 0 }
        setup.firstPassed = { [weak self] in self?.announceReady() }
        setup.refresh = { [weak self] in
            guard let self else { return }
            async let usage: Void = refreshUsage()
            async let prs: Void = refreshPRs()
            _ = await (usage, prs)
        }
        setup.prsProvider = { [weak self] in
            guard let self else { return nil }
            if prsAreStale { await refreshPRs() }
            return prFailure.map { .failure($0) } ?? .success((me: me, prs: prs))
        }
        Task {
            await setup.run()
            setup.startRechecking()
        }
        Task { await loop(every: Self.prInterval) { await self.refreshPRs() } }
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                let tick = Date()
                // Only bump @Published `now` while the panel is open (or once a minute when a
                // collapsed reading can change with time), avoiding idle SwiftUI view tree
                // invalidations every 15s while the notch is collapsed.
                if panelOpen || shouldBumpNowWhileCollapsed(at: tick) { now = tick }
                // The one usage poll: the interval, the quick retry for a transient failure, and a
                // passed reset all come through here, so none of them waits for a hover. Not
                // awaited, so a slow fetch never freezes the countdowns.
                if usageIsStale || resetPassedSinceLastRead(at: tick) { Task { await refreshUsage() } }
                if spendIsStale { Task { await refreshSpend() } }
            }
        }
    }

    private func loop(every interval: TimeInterval, _ work: @escaping () async -> Void) async {
        while !Task.isCancelled {
            await work()
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    /// True while a manual refresh (R, Refresh Now) is still fetching, so the header can say so
    /// instead of vouching with the old "updated Ns ago".
    @Published private(set) var isRefreshing = false
    private var manualRefreshes = 0 { didSet { isRefreshing = manualRefreshes > 0 } }

    func refreshAll() {
        manualRefreshes += 1
        Task {
            async let usage: Void = refreshUsage()
            async let prs: Void = refreshPRs()
            async let spend: Void = refreshSpend()
            _ = await (usage, prs, spend)
            manualRefreshes -= 1
        }
    }

    /// Called when the panel opens. PRs refetch if more than a few seconds old; usage only
    /// when its full interval has passed, so hovering never adds usage endpoint calls.
    func refreshIfStale() {
        reloadConfig()
        transientStreak = 0
        if usageIsStale { Task { await refreshUsage() } }
        if prsAreStale { Task { await refreshPRs() } }
        if spendIsStale { Task { await refreshSpend() } }
    }

    /// The logs are local, so a minute is plenty; opening the panel does not force a reread.
    private var spendIsStale: Bool {
        lastSpendAt.map { Date().timeIntervalSince($0) >= 59 } ?? true
    }

    /// The first read of a week of logs takes a few seconds; later reads only the new lines.
    func refreshSpend() async {
        guard !spendRefreshing else { return }
        spendRefreshing = true
        defer { spendRefreshing = false }
        let fresh = await spendReader.read()
        if let old = spend, let fresh {
            dispatch(
                EventDiff.spend(
                    old: old, new: fresh, dailyLimit: settings.dailySpendLimit, weeklyLimit: settings.weeklySpendLimit,
                    thresholds: settings.spendThresholds))
        }
        spend = fresh
        lastSpendAt = Date()
    }

    /// A collapsed tab only changes with wall-clock time when a reading is old or disk-observed
    /// (staleness threshold / reset crossing), and even then once a minute is plenty.
    private func shouldBumpNowWhileCollapsed(at tick: Date) -> Bool {
        tick.timeIntervalSince(now) >= 60 && accounts.contains { isOld($0) || $0.observedAt != nil }
    }

    /// A window's reset time fell between the last read and `tick`, so the reading is known to be old.
    private func resetPassedSinceLastRead(at tick: Date) -> Bool {
        guard let last = lastUsageAt?.timeIntervalSince1970 else { return false }
        let current = tick.timeIntervalSince1970
        return accounts.contains { account in
            account.windows.contains { window in account.resetsAt(window).map { $0 > last && $0 <= current } ?? false }
        }
    }

    /// A transient failure (expired token, network) retries after a minute, so its fix shows up
    /// without waiting out the full interval. Persistent states (no Grok snapshot yet, a rate
    /// limit, the keychain prompt) wait the interval like everything else.
    private var usageIsStale: Bool {
        guard let last = lastUsageAt else { return true }
        // Every retry refetches every account, so it stops after a few tries and never runs while
        // any account is rate limited. Setup "retry" and Refresh Now stay available by hand.
        let quick =
            transientStreak < 4 && accounts.contains { $0.failure?.isTransient == true }
            && !accounts.contains { $0.failure == .http(429) }
        return Date().timeIntervalSince(last) >= (quick ? min(60, settings.usageInterval) : settings.usageInterval) - 1
    }

    /// Measured from the last attempt, so a failing fetch is not retried on every hover.
    private var prsAreStale: Bool {
        lastPRAttemptAt.map { Date().timeIntervalSince($0) > 20 } ?? true
    }

    /// A 429 keeps the last reading; the warning only shows once that reading is old, or at
    /// once when there is no reading to keep.
    func usageWarning(_ account: AccountUsage) -> String? {
        guard let failure = account.failure else { return nil }
        if failure == .http(429), account.primaryPct != nil, let lastGood = lastGoodUsageAt[account.id],
            Date().timeIntervalSince(lastGood) < settings.usageInterval * 2
        {
            return nil
        }
        return failure.short
    }

    /// The reading behind a usage figure is in doubt: its refresh failed, or it was recorded long ago.
    func isOld(_ account: AccountUsage) -> Bool { usageWarning(account) != nil || staleness(account) != nil }

    /// The percentage to show for one window. An old reading whose window has since reset says
    /// nothing about now, so it becomes unknown; the panel and the collapsed tab share this.
    func displayPct(_ account: AccountUsage, _ window: AccountUsage.Window) -> Double? {
        if isOld(account), let reset = account.resetsAt(window), reset <= now.timeIntervalSince1970 { return nil }
        return account.pct(window)
    }

    /// Consecutive fetches that came back with a transient failure; caps the quick retry. Reset
    /// by a hover or an applied fix, so the user's own action is always picked up quickly.
    private var transientStreak = 0

    /// Per account, so one account reading fine cannot hide another's long-running rate limit.
    private var lastGoodUsageAt: [String: Date] = [:]
    private var outages = UsageOutages()

    func refreshUsage() async {
        if let inflight = usageRefresh { return await inflight.value }
        let task = Task {
            await fetchUsage()
            usageRefresh = nil
        }
        usageRefresh = task
        await task.value
    }

    func usageConfigurationChanged() async {
        if let inflight = usageRefresh { await inflight.value }
        accounts = []
        lastUsageAt = nil
        lastGoodUsageAt = [:]
        outages = UsageOutages()
        await refreshUsage()
        await setup.run()
    }

    private func fetchUsage() async {
        let previous = accounts
        let fresh = await usageReader.fetch(previous: previous).map(named)
        let changes = previous.isEmpty ? [] : EventDiff.usage(old: previous, new: fresh, thresholds: settings.thresholds)
        dispatch(changes + outages.update(fresh))
        accounts = fresh
        lastUsageAt = Date()
        now = Date()
        for account in fresh where account.failure == nil { lastGoodUsageAt[account.id] = Date() }
        transientStreak = fresh.contains { $0.failure?.isTransient == true } ? transientStreak + 1 : 0
    }

    /// Concurrent callers (poll loop, hover, setup check) share one in-flight fetch.
    func refreshPRs() async {
        if let inflight = prRefresh { return await inflight.value }
        let task = Task { await fetchPRs() }
        prRefresh = task
        await task.value
        prRefresh = nil
    }

    private func fetchPRs() async {
        defer { lastPRAttemptAt = Date() }
        do {
            let (login, fresh) = try await prFetcher.fetch()
            let previous = prs
            let hadData = lastPRsAt != nil
            me = login
            prs = fresh
            pruneToCurrentPRs()
            prFailure = nil
            consecutivePRFailures = 0
            lastPRsAt = Date()
            now = Date()
            guard hadData else { return }
            dispatch(EventDiff.prs(old: previous, new: fresh))
            let departed = EventDiff.departed(old: previous, new: fresh)
            if !departed.isEmpty { Task { await reportMerged(departed) } }
        } catch {
            prFailure = error
            consecutivePRFailures += 1
            if consecutivePRFailures == 3 {
                dispatch([Event(kind: .fetchBroken, headline: "PR fetch failing", detail: prError, tone: .warn)])
            }
        }
    }

    /// Looks up every departed PR at once, outside the refresh so "refreshing…" never waits on
    /// them, and raises "merged" for each as its answer arrives.
    private func reportMerged(_ departed: [PullRequest]) async {
        let fetcher = prFetcher
        await withTaskGroup(of: PullRequest?.self) { group in
            for pr in departed { group.addTask { await fetcher.wasMerged(pr) ? pr : nil } }
            for await merged in group {
                if let merged { dispatch([EventDiff.merged(merged)]) }
            }
        }
    }

    /// An approval that makes a PR ready raises both events; "ready to merge" stands for both
    /// unless its notification is switched off, so the per-kind toggles still mean what they say.
    private func dispatch(_ events: [Event]) {
        let ready = Set(events.filter { $0.kind == .ready }.compactMap(\.url))
        var notifying: [Event] = []
        for event in events {
            let covered = event.kind == .approved && event.url.map(ready.contains) == true
            if settings.notifies(event.kind), !(covered && settings.notifies(.ready)) { notifying.append(event) }
            // The open panel's rows already show a change, so only faults and results peek after it closes.
            if settings.peekEnabled, !covered, !(panelOpen && event.kind.isShownInRows) { peekQueue.append(event) }
        }
        if notifying.count > 2 {
            Notifier.shared.post(EventDiff.summary(notifying))
        } else {
            notifying.forEach(Notifier.shared.post)
        }
        showNextPeek()
    }

    /// The one peek that is not a change: the first time setup ever passes, say the notch is
    /// live and how to open it, since a passing setup otherwise leaves it silent. Optional
    /// checks still off are named, and a click on the peek opens the checklist.
    private func announceReady() {
        guard !UserDefaults.standard.bool(forKey: "announcedReady") else { return }
        UserDefaults.standard.set(true, forKey: "announcedReady")
        let how = settings.keyboardShortcut && !hotKeyTaken ? "hover the notch or ⌃⌥N" : "hover the notch"
        let detail = setup.optionalOffSummary.map { "\($0) · click for setup" }
        peekQueue.append(Event(kind: .welcome, headline: "ready · \(how)", detail: detail, tone: .info))
        showNextPeek()
    }

    /// A burst (a CI storm, waking from sleep) becomes one summary peek instead of a queue
    /// of three-second peeks that would hold the notch for half a minute.
    private func showNextPeek() {
        guard peek == nil, !peekQueue.isEmpty else { return }
        if peekQueue.count > 2 {
            peek = EventDiff.summary(peekQueue)
            peekQueue = []
        } else {
            peek = peekQueue.removeFirst()
        }
    }

    /// The window reports when the peek is actually on screen; only then does its clock
    /// start, so an event that lands mid-hover waits until the hover ends.
    /// `restart: false` keeps a running clock, so brushing past a peek does not extend it.
    func peekShown(restart: Bool = true) {
        guard restart || peekTask == nil else { return }
        peekTask?.cancel()
        peekTask = Task {
            try? await Task.sleep(for: .seconds(settings.peekDuration))
            guard !Task.isCancelled else { return }
            dismissPeek()
        }
    }

    func dismissPeek() {
        peekTask?.cancel()
        peekTask = nil
        peek = nil
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            showNextPeek()
        }
    }

    /// Screenshot aid for `NOTCHIVITY_STATE=peek`.
    func showSamplePeek() {
        peek = Event(
            kind: .ready, headline: "ready to merge · notchivity#42", detail: "feat: sample pull request", tone: .good)
    }

    /// Fills the model with fixed sample data for `--screenshots`, bypassing every fetch.
    func loadDemo(me: String, accounts: [AccountUsage], prs: [PullRequest], peek: Event, prFailure: Error? = nil, spend: Spend? = nil) {
        self.me = me
        self.spend = spend
        self.accounts = accounts
        self.prs = prs
        self.peek = peek
        self.prFailure = prFailure
        lastUsageAt = now.addingTimeInterval(-12)
        lastPRsAt = prFailure == nil ? lastUsageAt : nil
    }

    /// Screenshot aid: PRs still on screen from a fetch this long ago, after a failed refresh.
    func loadDemoStalePRs(fetchedAgo seconds: TimeInterval, failure: Error) {
        prFailure = failure
        lastPRsAt = now.addingTimeInterval(-seconds)
    }

    /// Screenshot aid: the first-hover gesture line, without spending the real count.
    func loadDemoGestureHint() { taughtGestures = unlearnedGestures }

    /// Screenshot aid: a login other than the sample one, for long-text states.
    func loadDemoLogin(_ login: String) { me = login }

    /// Screenshot aid: the transient Slack line under the dashboard.
    func loadDemoStatus(slack: String, failed: Bool = false, fix: SetupCheck.Fix? = nil) {
        slackStatus = SlackStatus(text: slack, failed: failed, fix: fix)
    }

    /// Selection and highlight only ever point at PRs that still exist.
    private func pruneToCurrentPRs() {
        selectedPRs.formIntersection(prs.map(\.id))
        if let focusedPR, !prs.contains(where: { $0.id == focusedPR }) { self.focusedPR = nil }
    }

    func toggleSelection(_ pr: PullRequest) {
        if selectedPRs.remove(pr.id) == nil { selectedPRs.insert(pr.id) }
    }

    /// Dropping the selection also drops a failure about it, which has nothing left to retry.
    func clearSelection() {
        selectedPRs = []
        if slackStatus?.failed == true { slackStatus = nil }
    }

    /// "show less": the rows past the fold are gone, so selection and focus drop them too.
    func showLess() {
        showAllPRs = false
        let visible = Set(orderedPRs.prefix(settings.rowsBeforeOverflow).map(\.id))
        selectedPRs.formIntersection(visible)
        if let focusedPR, !visible.contains(focusedPR) { self.focusedPR = nil }
    }

    /// Bumped on every close, so an ask that finishes after the panel closed can tell.
    private var panelSession = 0

    func panelClosed() {
        panelSession += 1
        showAllPRs = false
        focusedPR = nil
        scrollTarget = nil
        focusFromKeyboard = false
        taughtGestures = []
        panelOpen = false
        endKeyboardSession()
        if let cancelled = pendingAsk {
            undoAsk()
            let what = cancelled.count == 1 ? cancelled[0].shortRef : plural(cancelled.count, "PR")
            dispatch([Event(kind: .askResult, headline: "ask for review cancelled", detail: what, tone: .dim)])
        }
        setup.panelExpanded = false
        setup.panelClosed()
        clearSelection()
    }

    // MARK: - Keyboard

    /// Where the pointer rested at the last arrow key. A list that scrolls under it re-fires
    /// hover-enter, which must not take focus back until the pointer has actually moved.
    private var pointerAtLastKey = NSEvent.mouseLocation

    func hoverFocus(_ pr: PullRequest, _ inside: Bool) {
        if inside {
            let here = NSEvent.mouseLocation
            if focusFromKeyboard, hypot(here.x - pointerAtLastKey.x, here.y - pointerAtLastKey.y) <= 3 { return }
            focusedPR = pr.id
            focusFromKeyboard = false
        } else if focusedPR == pr.id, !focusFromKeyboard {
            focusedPR = nil
        }
    }

    /// Moves the highlight through the list, opening "view all" when it walks past the fold.
    func moveFocus(by step: Int) {
        let ids = orderedPRs.map(\.id)
        guard !ids.isEmpty else { return }
        // With nothing focused a forward step starts before the first row and a backward one after the last.
        let from = focusedPR.flatMap(ids.firstIndex(of:)) ?? (step > 0 ? -1 : ids.count)
        announce(focusRow(min(max(from + step, 0), ids.count - 1)))
    }

    /// Highlights the row at `index` with the keyboard edge and returns what VoiceOver says for it.
    @discardableResult private func focusRow(_ index: Int) -> String {
        let prs = orderedPRs
        if settings.overflow == .viewAll, index >= settings.rowsBeforeOverflow { showAllPRs = true }
        focusedPR = prs[index].id
        scrollTarget = prs[index].id
        focusFromKeyboard = true
        pointerAtLastKey = NSEvent.mouseLocation
        return [prs[index].title, prs[index].flags.first?.text, "\(index + 1) of \(prs.count)"].compactMap { $0 }.joined(separator: ", ")
    }

    private var focused: PullRequest? { orderedPRs.first { $0.id == focusedPR } }

    /// Opens the PR in the background, so the browser does not take focus and the panel stays
    /// up for the next one.
    func openFocused() {
        if let pr = focused { open(pr, activating: false) }
    }

    /// Opens the PR the header's worst item names, whatever its tone, and brings the browser
    /// forward like a row click; usage and spend have nothing to open.
    func openWorst() {
        if let url = worstItem?.url, let pr = orderedPRs.first(where: { $0.url == url }) { open(pr, activating: true) }
    }

    /// Shared by the rows, the header and the keyboard, so a double-click or a repeated key opens a PR once.
    static var openGate = RepeatOpenGate()

    private func open(_ pr: PullRequest, activating: Bool) {
        guard Self.openGate.allows(pr.url) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activating
        NSWorkspace.shared.open(pr.url, configuration: configuration)
        flash("opened \(pr.shortRef)")
    }

    /// "a": asks for review of the selection, or of the highlighted PR when nothing is selected.
    /// A key press is easier to slip than a click, so it posts only after `askDelay` with an
    /// "undo" on screen; Esc or "undo" cancels it.
    func askFromKeyboard() {
        guard slackConfigured, pendingAsk == nil, slackStatus?.posting != true else { return }
        let batch = selectedPRs.isEmpty ? focused.map { [$0] } ?? [] : orderedPRs.filter { selectedPRs.contains($0.id) }
        guard !batch.isEmpty else { return }
        pendingAsk = batch
        announce("asking for review of \(batch.count == 1 ? batch[0].shortRef : plural(batch.count, "PR")) in 3 seconds, escape to undo")
        pendingAskTask = Task {
            try? await Task.sleep(for: Self.askDelay)
            guard !Task.isCancelled else { return }
            pendingAsk = nil
            askForReview(batch)
        }
    }

    static let askDelay: Duration = .seconds(3)
    /// A keyboard ask waiting out its undo window.
    @Published private(set) var pendingAsk: [PullRequest]?
    private var pendingAskTask: Task<Void, Never>?
    var pendingAskActive: Bool { pendingAsk != nil }

    /// Cancels a keyboard ask still in its undo window. False when there was none.
    @discardableResult func undoAsk() -> Bool {
        guard pendingAsk != nil else { return false }
        pendingAskTask?.cancel()
        pendingAsk = nil
        announce("ask cancelled")
        return true
    }

    /// "v": "view all" or "show less", whichever the list offers; a scrolling list has neither.
    func toggleViewAll() {
        guard settings.overflow == .viewAll else { return }
        if showAllPRs { showLess() } else if orderedPRs.count > settings.rowsBeforeOverflow { showAllPRs = true }
    }

    /// A few words in the header confirming a keyboard action ("opened web#318"), then gone.
    @Published private(set) var notice: String?
    private var noticeClear: Task<Void, Never>?

    /// A key the panel refuses, shown in the header as well as spoken.
    func refuse(_ text: String) { flash(text) }

    private func flash(_ text: String) {
        notice = text
        announce(text)
        noticeClear?.cancel()
        noticeClear = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    func toggleFocusedSelection() {
        if slackConfigured, let pr = focused { toggleSelection(pr) }
    }

    func askForReview(_ pr: PullRequest) { askForReview([pr]) }

    /// Sends every selected PR in one Slack message and clears the selection on success.
    func askForReviewOfSelection() {
        askForReview(orderedPRs.filter { selectedPRs.contains($0.id) })
    }

    /// One ask at a time, so a double click cannot post twice.
    private func askForReview(_ batch: [PullRequest]) {
        guard let first = batch.first, slackStatus?.posting != true, !pendingAskActive else { return }
        let what = batch.count == 1 ? first.shortRef : plural(batch.count, "PR")
        slackStatusClear?.cancel()
        slackStatus = SlackStatus(text: "asking for review of \(what)…", posting: true)
        let session = panelSession
        askTask = Task {
            do {
                let outcome = try await SlackNudger().askForReview(batch)
                let headline = outcome == .nudged ? "asked again for review" : "asked for review"
                showSlackStatus(SlackStatus(text: "\(headline) of \(what)"))
                selectedPRs.subtract(batch.map(\.id))
                if session != panelSession {
                    let detail = batch.count > 3 ? plural(batch.count, "PR") : batch.map(\.shortRef).joined(separator: " · ")
                    dispatch([Event(kind: .askResult, headline: headline, detail: detail, tone: .dim)])
                }
            } catch {
                if Task.isCancelled { return }
                // Selected, so the selection line under the failure is the retry, even for a
                // single ask from the context menu. After the panel closed the failure is also a peek,
                // and the line and selection wait for the next open.
                let open = session == panelSession
                let summary = SlackNudger.failureSummary(error)
                selectedPRs.formUnion(batch.map(\.id))
                pruneToCurrentPRs()
                let status = SlackStatus(
                    text: summary, failed: true, fix: SlackNudger.failureFix(error),
                    help: SlackNudger.failureReason(error))
                showSlackStatus(status, persist: true)
                if !open { dispatch([Event(kind: .askResult, headline: "ask for review failed", detail: summary, tone: .warn)]) }
            }
        }
    }

    private var askTask: Task<Void, Never>?

    /// A Slack ask is on its way out and can still be stopped; its `claude -p` route runs for minutes.
    var askCancellable: Bool { slackStatus?.posting == true }

    /// Stops the posting ask, ending its child process. The selection stays for another try.
    func cancelAsk() {
        guard askCancellable else { return }
        askTask?.cancel()
        slackStatusClear?.cancel()
        slackStatus = nil
        // Either route may already have posted, so a retry could repeat it.
        let channel = Config.load().slackChannel
        showSlackStatus(SlackStatus(text: "ask cancelled · may have posted", fix: channel.map(SetupCheck.Fix.openSlackChannel)))
    }

    /// Fades after a few seconds unless `persist`: a failure stays until a retry, "clear" or the next close.
    private func showSlackStatus(_ status: SlackStatus, persist: Bool = false) {
        slackStatus = status
        announce(status.text)
        guard !persist else { return }
        slackStatusClear = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            slackStatus = nil
        }
    }

    // MARK: - Derived

    var primary: AccountUsage? { accounts.first }

    /// One lowercase line for the PR column when the last fetch failed.
    var prError: String? { prFailure.map { Shell.summary($0, fallback: "PR fetch failed") } }

    /// The window an account leads with in the panel and the collapsed tab: the first (session)
    /// unless another has reached amber and is at least as full (the longer window wins a tie),
    /// since that is the limit about to bite.
    func leadWindow(_ account: AccountUsage) -> AccountUsage.Window {
        let windows = account.windows
        let first = displayPct(account, windows[0]) ?? 0
        return windows.dropFirst().first { (displayPct(account, $0) ?? 0) >= 75 && (displayPct(account, $0) ?? 0) >= first } ?? windows[0]
    }

    /// The usage column's order: 90% or more first (fullest on top), then 75% or more, then
    /// failed readings, then the rest as discovered, so the account about to bite is on top.
    /// The collapsed tab and Settings keep discovery order.
    var panelAccounts: [AccountUsage] {
        func key(_ account: AccountUsage) -> (Int, Double) {
            let pct = displayPct(account, leadWindow(account)) ?? 0
            if pct >= 90 { return (0, -pct) }
            return (pct >= 75 ? 1 : usageWarning(account) != nil ? 2 : 3, 0)
        }
        return accounts.enumerated().sorted {
            let (a, b) = (key($0.element), key($1.element))
            return (a.0, a.1, $0.offset) < (b.0, b.1, $1.offset)
        }.map(\.element)
    }

    /// "2 of 2" when several accounts share a name, so identical rows can be told apart.
    func twin(_ account: AccountUsage) -> String? {
        let same = accounts.filter { $0.displayLabel == account.displayLabel }
        guard same.count > 1, let index = same.firstIndex(where: { $0.id == account.id }) else { return nil }
        return "\(index + 1) of \(same.count)"
    }

    var prFix: SetupCheck.Fix? {
        guard let prError else { return nil }
        return .github(summary: prError)
    }

    /// The ways in that a hover never shows. Each is taught on hover opens until it is first
    /// used, then never again; `gestureHintOpens` caps the teaching of each gesture separately,
    /// so one that becomes available late (⌘-click, once Slack is set up) still gets its opens.
    enum Gesture: String, CaseIterable { case cmdClick, rightClick, keyboard }
    static let gestureHintOpens = 20
    @Published private(set) var taughtGestures: [Gesture] = []
    /// ⌃⌥N could not be registered because another app holds it; set by the window controller.
    @Published var hotKeyTaken = false

    func noteGesture(_ gesture: Gesture) { UserDefaults.standard.set(true, forKey: "usedGesture.\(gesture.rawValue)") }

    private func hintOpensKey(_ gesture: Gesture) -> String { "gestureHintOpens.\(gesture.rawValue)" }

    /// The gestures still worth teaching: unused, and available (cmd-click needs Slack, the
    /// shortcut needs the setting).
    var unlearnedGestures: [Gesture] {
        Gesture.allCases.filter { gesture in
            guard !UserDefaults.standard.bool(forKey: "usedGesture.\(gesture.rawValue)") else { return false }
            switch gesture {
            case .cmdClick: return slackConfigured
            case .keyboard: return settings.keyboardShortcut && !hotKeyTaken
            case .rightClick: return true
            }
        }
    }

    /// Whether the expanded panel is up, so fault changes are announced only while it is.
    private var panelOpen = false

    /// The panel was opened with the keyboard and has not closed since, so the key legend shows.
    @Published private(set) var keyboardSession = false

    /// The keyboard went elsewhere (a row click activated the browser): the legend and the
    /// keyboard's row highlight go with it.
    func endKeyboardSession() {
        keyboardSession = false
        if focusFromKeyboard { focusedPR = nil }
        focusFromKeyboard = false
    }

    func panelOpened(byKeyboard: Bool) {
        panelOpen = true
        setup.panelExpanded = true
        now = Date()
        keyboardSession = byKeyboard
        if byKeyboard { noteGesture(.keyboard) }
        let defaults = UserDefaults.standard
        let teaching = byKeyboard ? [] : unlearnedGestures.filter { defaults.integer(forKey: hintOpensKey($0)) < Self.gestureHintOpens }
        taughtGestures = teaching
        for gesture in teaching { defaults.set(defaults.integer(forKey: hintOpensKey(gesture)) + 1, forKey: hintOpensKey(gesture)) }
    }

    /// The PR behind `worstItem`, when it is one.
    private var worstPR: PullRequest? {
        orderedPRs.first { $0.category == .failing && $0.flags.first != nil }
    }

    /// The worst thing right now, for the header's left slot: usage at 100% (work has stopped),
    /// a failing PR, the fullest usage at 90% or more, spend at 90% of a limit, then a PR
    /// needing action, then the fullest usage at 75% or more. Nil when calm, and the slot is then empty. `url` is the PR to open; nil
    /// for usage and spend.
    var worstItem: (text: String, tone: Tone, url: URL?)? {
        let fullest = panelAccounts.compactMap { account -> (text: String, pct: Double)? in
            let window = leadWindow(account)
            return displayPct(account, window).map { ("\(window.label) at \(Int($0))% · \(account.displayLabel)", $0) }
        }.max { $0.pct < $1.pct }
        let usage = fullest.flatMap { $0.pct >= 90 ? ($0.text, Tone.bad, nil as URL?) : nil }
        if let usage, fullest?.pct ?? 0 >= 100 { return usage }
        if let pr = worstPR, let flag = pr.flags.first {
            return ("\(flag.text) · \(pr.shortRef)", .bad, pr.url)
        }
        if let usage { return usage }
        if let spend {
            let periods = [("today", spend.todayCost, settings.dailySpendLimit), ("this week", spend.weekCost, settings.weeklySpendLimit)]
            let pcts = periods.filter { $0.2 > 0 }.map { ($0.0, $0.1 / $0.2 * 100) }.filter { $0.1 >= 90 }
            if let worst = pcts.max(by: { $0.1 < $1.1 }) { return ("spend at \(Int(worst.1))% \(worst.0)", .bad, nil) }
        }
        if let pr = orderedPRs.first(where: { $0.category == .needsAction }), let flag = pr.flags.first {
            return ("\(flag.text) · \(pr.shortRef)", .warn, pr.url)
        }
        if let fullest, fullest.pct >= 75 { return (fullest.text, .warn, nil) }
        return nil
    }

    /// The header's direct fix link, and what "f" applies: only with one fault, since "2 issues"
    /// has no single fix and "f" opens the checklist instead.
    var headerFix: SetupCheck.Fix? { faultCount == 1 ? firstFix : nil }

    /// What "f" applies: the failed ask's fix (the status line's link), else the header's.
    var keyFix: SetupCheck.Fix? { slackStatus?.fix ?? headerFix }

    func applyKeyFix() {
        if let fix = keyFix { applyFix(fix) } else if hasFault { setup.pin(focusFirst: true) }
    }

    /// The first fault's fix, the same one its inline link offers.
    var firstFix: SetupCheck.Fix? {
        prFix ?? accounts.first { usageWarning($0) != nil && $0.fix != nil }?.fix
    }

    /// One PR's menu, shared by the row's right-click and the "m" key; nil is a divider.
    func menu(for pr: PullRequest) -> [(title: String, action: () -> Void)?] {
        var items: [(title: String, action: () -> Void)?] = [
            ("Open on GitHub", { NSWorkspace.shared.open(pr.url) }),
            (
                "Copy URL",
                {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(pr.url.absoluteString, forType: .string)
                }
            ),
        ]
        if slackConfigured {
            items.append(nil)
            if !pendingAskActive, slackStatus?.posting != true { items.append(("Ask for Review in Slack", { [weak self] in self?.askForReview(pr) })) }
            items.append(
                (selectedPRs.contains(pr.id) ? "Deselect" : "Select to Ask for Review", { [weak self] in self?.toggleSelection(pr) }))
        } else {
            items.append(nil)
            items.append(("Set Up Ask for Review…", { [weak self] in self?.openSlackSettings() }))
        }
        return items
    }

    var focusedMenu: [(title: String, action: () -> Void)?]? { focused.map(menu(for:)) }

    /// What the notch shows right now in words: the checklist's headline while it is up, else the
    /// worst item and the fault, and "all clear" only when neither shows. The collapsed tab's label
    /// and the keyboard-open announcement both say this.
    var spokenState: String {
        if setup.visible { return setup.headline }
        let parts = [worstItem?.text, faultSpoken].compactMap { $0 }
        return parts.isEmpty ? "all clear" : parts.joined(separator: ", ")
    }

    /// Said when ⌃⌥N opens the panel, since nothing on screen moves VoiceOver there: one
    /// announcement with the state, the PR count and the row the opening focus lands on, which is
    /// the PR the header names, else the first; with the checklist up it is the checklist's row.
    func announceKeyboardOpen() {
        var parts = [spokenState]
        if setup.visible {
            // The checklist speaks its row as it takes focus; the combined line below follows it.
            setup.moveFocus(by: 0)
            parts += setup.visibleRows.first { $0.id == setup.focusedCheck }.map { [$0.spokenSummary] } ?? []
        } else {
            parts.append(plural(orderedPRs.count, "PR"))
            if !orderedPRs.isEmpty {
                let worst = worstItem?.url.flatMap { url in orderedPRs.firstIndex { $0.url == url } }
                parts.append(focusRow(worst ?? 0))
            }
        }
        announce(parts.joined(separator: ", "))
    }

    /// Speaks a change VoiceOver would otherwise miss: a peek, a pending ask, its result, a fault.
    func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private var announcedFaults: String?

    /// A fault appearing or clearing is announced while the panel is open; in the background it
    /// already has its peek.
    private func announceFaultChange() {
        let faults = faultSummary
        guard faults != announcedFaults else { return }
        announcedFaults = faults
        guard panelOpen else { return }
        announce(faultSpoken ?? "all clear")
    }

    private var faultSpoken: String? { faultSummary.map { $0 + ", f to fix" } }

    /// Faults that share a cause count once: when two or more sources fail and all are unreachable
    /// the one fault is "offline"; a lone fault keeps its own text. A usage fault names its
    /// account (`subject`), which the bare reason would not.
    private var faults: [(subject: String?, reason: String)] {
        let pr = prError.map { (fault: (subject: String?, reason: String)(nil, $0), offline: $0 == Shell.offline) }
        let usage = accounts.compactMap { account in
            usageWarning(account).map {
                (fault: (subject: Optional(account.displayLabel), reason: $0), offline: account.failure == .unreachable)
            }
        }
        let all = [pr].compactMap { $0 } + usage
        return all.count > 1 && all.allSatisfy(\.offline) ? [(nil, "offline")] : all.map(\.fault)
    }

    private var faultTexts: [String] { faults.map { [$0.subject, $0.reason].compactMap { $0 }.joined(separator: " ") } }

    /// The one fault split for the header, which truncates the subject and never the reason; nil
    /// unless exactly one source is failing.
    var loneFault: (subject: String?, reason: String)? { faults.count == 1 ? faults[0] : nil }

    /// How many sources are failing right now.
    var faultCount: Int { faultTexts.count }
    var hasFault: Bool { faultCount > 0 }

    /// Applies a fix and says what it did ("copied") in the header, as a click's inline link would.
    func applyFix(_ fix: SetupCheck.Fix) {
        if let feedback = setup.apply(fix) { flash(feedback) }
    }

    /// The header's fault text, one per distinct fault: the fault itself when there is just one
    /// ("Work token expired"), so "fix" says what it fixes, else a count ("2 issues"). Their fixes live
    /// in the setup checklist that "fix" opens.
    var faultSummary: String? {
        let faults = faultTexts
        switch faults.count {
        case 0: return nil
        case 1: return faults[0]
        default: return plural(faults.count, "issue")
        }
    }

    /// How old a disk-read reading is, for sources that only move when their tool runs.
    /// "period ended" when its allowance period has rolled over unread. Nil while it is recent
    /// enough that saying so would be noise.
    func staleness(_ account: AccountUsage) -> String? {
        if account.periodEnded { return "period ended" }
        guard let observedAt = account.observedAt else { return nil }
        let date = Date(timeIntervalSince1970: observedAt)
        guard now.timeIntervalSince(date) > 15 * 60 else { return nil }
        return "as of \(age(date)) ago"
    }

    /// Re-applies the names typed in Settings to the readings already on screen.
    func applyAccountNames() { accounts = accounts.map(named) }

    private func named(_ account: AccountUsage) -> AccountUsage {
        var named = account
        let custom = settings.accountNames[account.id]?.trimmingCharacters(in: .whitespaces)
        named.customLabel = custom?.isEmpty == false ? custom : nil
        return named
    }

    /// The tab's account: the one picked in Settings, else the most used, the first discovered on a tie.
    var underlineAccount: AccountUsage? {
        accounts.first { $0.id == settings.underlineAccount }
            ?? accounts.max { (displayPct($0, leadWindow($0)) ?? -1) < (displayPct($1, leadWindow($1)) ?? -1) }
    }

    var orderedPRs: [PullRequest] {
        let visible = settings.hideDrafts ? prs.filter { !$0.draft } : prs
        return settings.categoryOrder.flatMap { category in visible.filter { $0.category == category } }
    }
    /// Cached so rows do not re-read the config file on every render; Settings calls
    /// `reloadConfig()` after it writes.
    @Published private(set) var slackConfigured = Config.load().slackConfigured

    func reloadConfig() { slackConfigured = Config.load().slackConfigured }

    func count(_ category: PRCategory) -> Int { orderedPRs.filter { $0.category == category }.count }

    var freshness: String {
        // Names the source when only usage has read, so "updated 12s ago" never vouches for PRs that never loaded.
        switch (lastUsageAt, lastPRsAt) {
        case let (usage?, prs?): return TimeFormatting.freshness(secondsAgo: Int(now.timeIntervalSince(min(usage, prs))))
        case let (usage?, nil): return "usage " + TimeFormatting.freshness(secondsAgo: Int(now.timeIntervalSince(usage)))
        default: return ""
        }
    }

    func countdown(_ epoch: Double?) -> String? {
        epoch.map { TimeFormatting.countdown(secondsRemaining: Int($0 - now.timeIntervalSince1970)) }
    }

    private var resetFormattersLocale: Locale?
    private var resetFormatters: [String: DateFormatter] = [:]

    private func resetFormatter(template: String) -> DateFormatter {
        let current = Locale.current
        if resetFormattersLocale != current {
            resetFormattersLocale = current
            resetFormatters.removeAll()
        }
        if let cached = resetFormatters[template] { return cached }
        let formatter = DateFormatter()
        formatter.locale = current
        formatter.setLocalizedDateFormatFromTemplate(template)
        resetFormatters[template] = formatter
        return formatter
    }

    /// Weekly resets are days away, so a weekday and time reads better than a countdown. A
    /// weekday is only unambiguous inside the coming week; a monthly reset further out gets a
    /// date ("26 Nov"), or "Fri" would read as this Friday.
    func resetDay(_ epoch: Double?) -> String? {
        guard let epoch else { return nil }
        let date = Date(timeIntervalSince1970: epoch)
        guard date > now else { return "now" }
        let ahead = date.timeIntervalSince(now)
        // A bare time only for today; tomorrow 08:36 would read as a time already past. The
        // template follows the system's 12/24-hour setting.
        let template = Calendar.current.isDateInToday(date) ? "jm" : ahead < 6 * 86_400 ? "EEEjm" : "dMMM"
        return resetFormatter(template: template).string(from: date)
    }

    func age(_ date: Date) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 3600 { return "\(max(1, s / 60))m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }
}
