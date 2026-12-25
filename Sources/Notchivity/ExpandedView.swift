import NotchivityKit
import SwiftUI

/// Hover state: account rings and spend above a full-width pull request list.
struct ExpandedView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var geometry: NotchGeometry
    @ObservedObject private var settings = Settings.shared
    /// Observed here so the header's "setup" link follows the checks.
    @ObservedObject private var setup: SetupModel

    init(model: AppModel, geometry: NotchGeometry) {
        self.model = model
        self.geometry = geometry
        setup = model.setup
    }

    static let width: CGFloat = 720
    static let rowHeight: CGFloat = 43
    /// How far row hover and selection fills reach past the text column, so text never touches their edge.
    static let rowInset: CGFloat = 8
    static let panelWidth: CGFloat = 674

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            usage.padding(.horizontal, 22).padding(.bottom, 15)
            prs.padding(.horizontal, 24).padding(.bottom, 15)
        }
        .frame(width: Self.panelWidth)
        .background { Aurora.backdrop.padding(.top, geometry.notchHeight) }
    }

    /// Faults live here, once, so the columns stay readings; one fault shows its own fix, several
    /// show "fix", which opens the setup checklist with each fault's fix. A PR fault's fix is
    /// left to the PR column, which always carries it, and a lone fault with no fix shows no link
    /// (its tooltip explains). "setup" appears only while the checklist's headline needs a look.
    /// The header shares its band with the hardware notch, so each side is capped at its half of
    /// the panel minus the notch; on a notch-less screen there is nothing to clear. A fault takes
    /// the freshness text's place, and truncates before the links do, a lone fault's subject
    /// before its reason; "refreshing…" stands in for either while a refresh asked for with R or
    /// Refresh Now is in flight. A notice ("opened web#318") gives way before a fault does.
    private var header: some View {
        let side = geometry.isFake ? .infinity : (Self.panelWidth - 44 - geometry.notchWidth) / 2 - 8
        return HStack(spacing: 0) {
            // The first-seen slot carries state, not identity: the worst thing right now in its
            // lamp colour, empty when calm. The login is the slot's tooltip.
            worstSlot(side: side)
            Spacer(minLength: 0)
            Dotted {
                if let notice = model.notice {
                    Text(notice).lineLimit(1).layoutPriority(-1)
                } else if model.isRefreshing {
                    Text("refreshing…").lineLimit(1)
                } else if model.faultSummary == nil, !model.freshness.isEmpty {
                    Text(model.freshness).lineLimit(1)
                }
                if let faults = model.faultSummary {
                    faultText(faults)
                    if let fix = model.headerFix {
                        if model.prError == nil { FixLink(fix: fix, setup: setup).layoutPriority(1) }
                    } else if model.loneFault == nil {
                        headerLink("fix", action: setup.pin).layoutPriority(1)
                    }
                } else if setup.headlineNeedsLook {
                    headerLink("setup", action: setup.pin).layoutPriority(1)
                }
                Button {
                    SettingsWindowController.shared.show(model: model)
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 14)).panelHitTarget()
                }
                .buttonStyle(.plain).help("Settings").accessibilityLabel("Settings").layoutPriority(1)
            }
            .frame(maxWidth: side, alignment: .trailing)
        }
        .font(.detail)
        .foregroundStyle(Aurora.secondary)
        .padding(.horizontal, 22)
        .frame(height: geometry.notchHeight)
        .padding(.bottom, 8)
    }

    /// A lone fault gives way in its subject ("Persona… token expired"), never its reason, which
    /// is the part that says what is wrong; with no room for a few letters of the subject it
    /// drops whole rather than leave a clipped glyph. The tooltip has the full text.
    private func faultText(_ summary: String) -> some View {
        Group {
            if let fault = model.loneFault, let subject = fault.subject {
                ViewThatFits(in: .horizontal) {
                    Text("\(subject) \(fault.reason)")
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(subject).truncationMode(.tail).frame(maxWidth: 48, alignment: .leading)
                        Text(" \(fault.reason)")
                    }
                    Text(fault.reason).truncationMode(.tail)
                }
            } else {
                Text(summary).truncationMode(.tail)
            }
        }
        .foregroundStyle(.white).lineLimit(1)
        .help(summary)
    }

    /// A PR opens on click; an account has nothing to open, so it stays plain text. The news
    /// keeps its room; a PR ref gives way in the middle, so its number survives. It is the
    /// panel's first answer, so it reads in Body, above the Detail meta on the right.
    @ViewBuilder
    private func worstSlot(side: CGFloat) -> some View {
        let worst = model.worstItem
        // The words take the lamp; the separator stays dim, as everywhere else in the notch.
        let tone = worst.map { Aurora.status($0.tone) } ?? Color.dim
        let parts = (worst?.text ?? "").components(separatedBy: " · ")
        let label = Dotted {
            Text(parts[0]).layoutPriority(1)
            if parts.count > 1 {
                Text(parts.dropFirst().joined(separator: " · ")).foregroundStyle(Aurora.secondary).truncationMode(worst?.url == nil ? .tail : .middle)
            }
        }
        .font(.body).foregroundStyle(tone).lineLimit(1)
        .frame(maxWidth: side, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        Group {
            if worst?.url != nil {
                Button(action: model.openWorst) { label.panelHitTarget() }.buttonStyle(.plain)
            } else {
                label
            }
        }
        .help(model.me.isEmpty ? "" : "signed in to GitHub as \(model.me)")
    }

    /// A 24pt-tall hit area around 11pt text: the panel is a moving target at the screen edge.
    private func headerLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).padding(.horizontal, 2).panelHitTarget()
        }
        .buttonStyle(.plain).foregroundStyle(Color.link).padding(.horizontal, -2)
    }

    // MARK: Usage

    private var usage: some View {
        let accounts = model.panelAccounts
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                if accounts.isEmpty {
                    Dotted {
                        if model.lastUsageAt == nil {
                            Text("loading…")
                        } else {
                            Text("no accounts found")
                            headerLink("setup", action: setup.pin)
                        }
                    }
                    .font(.body).foregroundStyle(Aurora.secondary).frame(maxWidth: .infinity)
                } else if accounts.count > 4 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(accounts) { accountRow($0).frame(width: 98) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 0) { ForEach(accounts) { accountRow($0) } }
                }
                if let spend = model.spend {
                    SpendView(spend: spend, dailyLimit: settings.dailySpendLimit, weeklyLimit: settings.weeklySpendLimit)
                } else if model.lastSpendAt == nil {
                    SpendView.loading
                }
            }
            // Give remedies the full width so long account names cannot hide the action.
            ForEach(accounts) { account in
                let warning = model.usageWarning(account)
                if let reason = warning ?? model.staleness(account) {
                    Dotted {
                        Text([account.displayLabel, model.twin(account)].compactMap { $0 }.joined(separator: " ")).lineLimit(1)
                        Text(reason).help(account.failure?.description ?? reason)
                        if warning != nil || account.periodEnded, let fix = account.fix {
                            FixLink(fix: fix, setup: setup).layoutPriority(1)
                        }
                    }
                    .font(.detail).foregroundStyle(Aurora.secondary)
                }
            }
        }
    }

    private typealias Reading = (window: AccountUsage.Window, pct: Double?)

    private func accountRow(_ account: AccountUsage) -> some View {
        let readings: [Reading] = account.windows.map { ($0, model.displayPct(account, $0)) }
        let lead = model.leadWindow(account)
        return UsageRing(
            account: account, lead: lead, percentage: model.displayPct(account, lead),
            alternate: readings.first { $0.window != lead }?.pct, reset: reset(account, lead),
            twin: model.twin(account), old: model.isOld(account)
        )
        .help(([accountName(account)] + readings.map { describe(account, $0) }).joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            ([accountName(account)] + readings.map { describe(account, $0, spoken: true) }
                + [model.usageWarning(account) ?? model.staleness(account)].compactMap { $0 }).joined(separator: ", ")
        )
        .accessibilityActions {
            if model.usageWarning(account) != nil || account.periodEnded, let fix = account.fix {
                Button(fix.label) { model.applyFix(fix) }
            }
        }
    }

    private func reset(_ account: AccountUsage, _ window: AccountUsage.Window) -> String? {
        window == .session ? model.countdown(account.resetsAt(window)) : model.resetDay(account.resetsAt(window))
    }

    /// A renamed account keeps its provider in the tooltip and VoiceOver, so "Work" still says what it is.
    private func accountName(_ account: AccountUsage) -> String {
        account.customLabel == nil ? account.displayLabel : "\(account.displayLabel) (\(account.provider.name))"
    }

    /// "week 61% used · resets Sat 16:06" for the tooltip, or its spoken form for VoiceOver.
    private func describe(_ account: AccountUsage, _ reading: Reading, spoken: Bool = false) -> String {
        let used = reading.pct.map { spoken ? "\(Int($0)) percent used" : "\(Int($0))% used" } ?? "unknown"
        let reset = reset(account, reading.window).map { "resets \($0)" }
        return ["\(reading.window.label) \(used)", reset].compactMap { $0 }.joined(separator: spoken ? ", " : " · ")
    }

    // MARK: PRs

    private var prs: some View {
        let all = model.orderedPRs
        let limit = settings.rowsBeforeOverflow
        let overflowing = all.count > limit
        let slack = model.slackConfigured
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Open pull requests").foregroundStyle(.white).font(.title).accessibilityAddTraits(.isHeader)
                if model.lastPRsAt != nil, !all.isEmpty {
                    Text(model.prs.count >= PRFetcher.pageSize ? "\(all.count)+" : "\(all.count)")
                }
                Spacer()
                if model.prError != nil, !all.isEmpty, let at = model.lastPRsAt {
                    Text("as of \(model.age(at)) ago")
                    if let fix = model.prFix { FixLink(fix: fix, setup: model.setup) }
                } else {
                    let count = all.filter { $0.category == .failing || $0.category == .needsAction }.count
                    if count > 0 { Text(count == 1 ? "1 needs attention" : "\(count) need attention") }
                }
            }
            .font(.detail).foregroundStyle(Aurora.secondary)
            .padding(.top, 12).padding(.bottom, 6)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.09)).frame(height: 1) }
            if all.isEmpty {
                Group {
                    // A status line, like "as of…", so it matches its fix link's size.
                    if let error = model.prError {
                        Dotted {
                            Text(error).foregroundStyle(Aurora.secondary)
                            if let fix = model.prFix { FixLink(fix: fix, setup: model.setup) }
                        }
                        .font(.detail)
                    } else {
                        Text(model.lastPRsAt == nil ? "loading…" : "nothing open").font(.body).foregroundStyle(Aurora.secondary)
                    }
                }
                .padding(.top, 6)
            }
            switch settings.overflow {
            case .scroll where overflowing:
                scrollingRows(all, visible: limit, slack: slack)
            case .viewAll where overflowing && !model.showAllPRs:
                rows(Array(all.prefix(limit)), slack: slack)
                viewAllLine(hidden: Array(all.dropFirst(limit)))
            case .viewAll where overflowing:
                if all.count > rowsThatFit { scrollingRows(all, visible: rowsThatFit, slack: slack) } else { rows(all, slack: slack) }
                Button("show less", action: model.showLess)
                    .buttonStyle(.plain).panelHitTarget().modifier(LinkStyle())
            default:
                rows(all, slack: slack)
            }
            if let pending = model.pendingAsk {
                Dotted {
                    Text("asking for review of \(pending.count == 1 ? pending[0].shortRef : plural(pending.count, "PR"))").foregroundStyle(Aurora.secondary)
                    Button("undo") { model.undoAsk() }.buttonStyle(.plain).panelHitTarget()
                }
                .modifier(LinkStyle())
            } else if let status = model.slackStatus {
                Dotted {
                    Text(status.text).foregroundStyle(Aurora.secondary)
                    if let fix = status.fix { FixLink(fix: fix, setup: model.setup) }
                    if status.posting, model.askCancellable {
                        Button("cancel", action: model.cancelAsk).buttonStyle(.plain).panelHitTarget().foregroundStyle(Aurora.secondary)
                    }
                }
                .help(status.help ?? "")
                .modifier(LinkStyle())
            }
            // Kept under a failure so a retry is one click away; hidden only while posting. One
            // hairline covers both lines.
            if !model.selectedPRs.isEmpty, model.slackStatus?.posting != true, model.pendingAsk == nil {
                selectionLine.modifier(LinkStyle(rule: model.slackStatus == nil))
            }
            if model.focusFromKeyboard || model.keyboardSession {
                keyLegend
            } else if !model.taughtGestures.isEmpty {
                gestureHint
            }
        }
    }

    /// The keys that do something right now, for a keyboard session; the pointer never sees it.
    /// PR keys only with PRs, Slack keys only with Slack set up, "c" only with a selection, "v"
    /// only when the list overflows into "view all", "f" whenever a fault or a failed ask's fix
    /// shows. It wraps like any dotted line, so no line starts or ends with a dot.
    private var keyLegend: some View {
        let hasPRs = !model.orderedPRs.isEmpty
        let slack = model.slackConfigured ? ["space select", "a ask"] + (model.selectedPRs.isEmpty ? [] : ["c clear"]) : []
        let overflow =
            settings.overflow != .viewAll
            ? [] : model.showAllPRs ? ["v show less"] : model.orderedPRs.count > settings.rowsBeforeOverflow ? ["v view all"] : []
        let prKeys = hasPRs ? ["↑↓ move", "↩ open", "m menu"] + slack : []
        let fix = model.keyFix != nil || model.hasFault ? ["f fix"] : []
        let keys = prKeys + fix + ["r refresh", "s setup"] + (hasPRs ? overflow : []) + ["⌘, settings", "esc close"]
        return legend(keys)
    }

    /// The ways in that a hover never shows: on the first few hover opens only.
    private var gestureHint: some View {
        let ways = model.taughtGestures.map { gesture in
            switch gesture {
            case .cmdClick: return "⌘-click select"
            case .rightClick: return "right-click for more"
            case .keyboard: return "⌃⌥N for the keyboard"
            }
        }
        return legend(ways)
    }

    /// A dim line under the list that wraps like any dotted line, read by VoiceOver as one list.
    private func legend(_ items: [String]) -> some View {
        Dotted(wraps: true) { ForEach(items, id: \.self) { Text($0) } }
            .font(.detail).foregroundStyle(Aurora.secondary)
            .padding(.top, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(items.joined(separator: ", "))
    }

    private var selectionLine: some View {
        Dotted {
            Button("ask for review in Slack") { model.askForReviewOfSelection() }.buttonStyle(.plain).panelHitTarget()
            Text("\(model.selectedPRs.count) selected").foregroundStyle(Aurora.secondary)
            Button("clear") { model.clearSelection() }.buttonStyle(.plain).panelHitTarget()
        }
    }

    /// Two thirds of a row peek out at the bottom, so the list reads as
    /// scrollable rather than complete; a hairline closes it instead of a fade. The inset keeps
    /// row fills from being clipped by the scroll view.
    private func scrollingRows(_ prs: [PullRequest], visible: Int, slack: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 0) { rows(prs, slack: slack) }.padding(.horizontal, Self.rowInset)
            }
            // On appear too: the arrow key that opens "view all" sets the target in the same tick.
            .onAppear { if let id = model.scrollTarget { proxy.scrollTo(id) } }
            .onChange(of: model.scrollTarget) { _, id in if let id { proxy.scrollTo(id) } }
        }
        .padding(.horizontal, -Self.rowInset)
        .frame(height: (CGFloat(visible) + 0.65) * PRRow.height)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.rule).frame(height: 1) }
    }

    /// "view all" shows at most this many rows before it scrolls, however tall the screen.
    static let viewAllCap = 12

    /// How many rows "view all" can show before the list would run off the fixed window
    /// or past 60% of the screen; beyond that it scrolls.
    private var rowsThatFit: Int {
        let screen = geometry.screenHeight * 0.6
        let window = NotchWindowController.windowSize.height - 320
        return min(Self.viewAllCap, Int(min(screen, window) / PRRow.height))
    }

    private func rows(_ prs: [PullRequest], slack: Bool) -> some View {
        ForEach(prs) { pr in
            PRRow(
                pr: pr, age: settings.showAge ? model.age(pr.updatedAt) : nil, slack: slack,
                selected: model.selectedPRs.contains(pr.id), focused: model.focusedPR == pr.id, keyboard: model.focusFromKeyboard,
                hover: { model.hoverFocus(pr, $0) },
                menu: model.menu(for: pr), toggleSelection: { model.toggleSelection(pr) },
                cmdClicked: { model.noteGesture(.cmdClick) }
            )
            .background {
                if model.focusedPR == pr.id {
                    Color.clear.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.focusedRowFrame = $0 }
                }
            }
        }
    }

    private func viewAllLine(hidden: [PullRequest]) -> some View {
        let summary = settings.categoryOrder
            .map { category in (category, hidden.filter { $0.category == category }.count) }
            .filter { $0.1 > 0 }
            .map { "\($0.1) \($0.0.title)" }
            .joined(separator: ", ")
        return Dotted {
            Button("view all \(hidden.count + settings.rowsBeforeOverflow)") { model.showAllPRs = true }.buttonStyle(.plain).panelHitTarget()
            Text("\(summary) hidden").foregroundStyle(Aurora.secondary)
        }
        .modifier(LinkStyle())
    }
}

struct LinkStyle: ViewModifier {
    var rule = true

    func body(content: Content) -> some View {
        content
            .font(.detail)
            .foregroundStyle(Color.link)
            .padding(.top, rule ? 8 : 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { if rule { Rectangle().fill(Color.rule).frame(height: 1) } }
    }
}

/// The row highlight shared by PR rows and setup rows: Hover Grey (Stroke Grey when also
/// selected, Track Grey when only selected), and a 2px white leading edge when the arrow keys
/// put it there, since Hover Grey alone is about 1.2:1 on black. White, never a lamp colour.
struct RowHighlight: ViewModifier {
    let focused: Bool
    var keyboard = true
    var selected = false

    func body(content: Content) -> some View {
        content
            .background(focused ? (selected ? Color.stroke : Color.hover) : selected ? Color.track : .clear)
            .overlay(alignment: .leading) { if focused && keyboard { Rectangle().fill(Color.white).frame(width: 2) } }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.label).kerning(0.4)
            .foregroundStyle(Color.dim)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

struct PRRow: View {
    let pr: PullRequest
    let age: String?
    /// Selection only exists to batch a Slack ask, so it is offered only when Slack is set up.
    let slack: Bool
    let selected: Bool
    /// Hovered or reached with the arrow keys; the model keeps one highlight for both.
    let focused: Bool
    /// The focus came from the arrow keys: the fill alone is too faint to follow, so it gets an edge.
    let keyboard: Bool
    let hover: (Bool) -> Void
    /// The right-click menu, shared with the "m" key; nil is a divider.
    let menu: [(title: String, action: () -> Void)?]
    let toggleSelection: () -> Void
    /// Cmd-click was used, so the first-hover hint stops teaching it.
    let cmdClicked: () -> Void

    /// The right-hand column holds the two most urgent flags and counts the rest ("+3"), so a PR
    /// with every flag set still leaves room for its title. The tooltip lists them all.
    private static let shownFlags = 2

    static let height: CGFloat = 36

    private var indicator: (symbol: String, tint: Color) {
        if pr.idleDraft { return ("pencil", Aurora.secondary) }
        switch pr.category {
        case .failing: return ("xmark", Aurora.coral)
        case .needsAction: return ("exclamationmark", Aurora.amber)
        case .ready: return ("checkmark", Aurora.status(.good))
        case .awaitingReview: return ("clock", Aurora.status(.waiting))
        }
    }

    var body: some View {
        let shown = pr.flags.prefix(Self.shownFlags)
        let hidden = pr.flags.count - shown.count
        let dim = Aurora.secondary
        let (symbol, tint) = indicator
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint).frame(width: 18, height: 18)
                .background(tint.opacity(0.15), in: Circle())
                .overlay { if selected { Circle().strokeBorder(Color.white, lineWidth: 1.5) } }
            Text(pr.shortRef).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(dim)
                .lineLimit(1).truncationMode(.middle).frame(width: 100, alignment: .leading)
            Text(pr.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, flag in
                    if index > 0 { Text(" · ").foregroundStyle(dim) }
                    Text(flag.text).foregroundStyle(Aurora.status(flag.tone))
                }
                if hidden > 0 { Text(" · +\(hidden)").foregroundStyle(dim) }
                if let age {

                    // Ages right-align in a slot as wide as "88m", so the flags line up down the list.
                    ZStack(alignment: .trailing) {
                        Text("88m").hidden().padding(.leading, 10)
                        if focused && !keyboard {
                            Image(systemName: "arrow.up.right")
                        } else {
                            Text(age).foregroundStyle(dim)
                        }
                    }
                }
            }
            .font(.system(size: 12).monospacedDigit())
            .fixedSize()
        }
        .padding(.horizontal, ExpandedView.rowInset)
        .frame(height: Self.height)
        .modifier(RowHighlight(focused: focused, keyboard: keyboard, selected: selected))
        .background(pr.category == .failing ? Aurora.coral.opacity(0.07) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .padding(.horizontal, -ExpandedView.rowInset)
        .contentShape(Rectangle())
        .onHover(perform: hover)
        .help(hint)
        .onTapGesture {
            if slack, NSEvent.modifierFlags.contains(.command) {
                toggleSelection()
                cmdClicked()
            } else {
                open()
            }
        }
        .contextMenu {
            ForEach(Array(menu.enumerated()), id: \.offset) { _, item in
                if let item { Button(item.title, action: item.action) } else { Divider() }
            }
        }
        .accessibilityElement(children: .ignore)
        // The flags say what the dot means; the category name only fills in when there are none.
        .accessibilityLabel(([pr.title, pr.shortRef] + (pr.flags.isEmpty ? [pr.category.title] : pr.flags.map(\.text))).joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, open)
        .accessibilityActions {
            ForEach(Array(menu.compactMap { $0 }.filter { $0.title != "Open on GitHub" }.enumerated()), id: \.offset) { _, item in
                Button(item.title, action: item.action)
            }
        }
    }

    /// The full title, then the gestures that are otherwise invisible. Only appears after the
    /// system tooltip delay, so a passing glance never sees it.
    private var hint: String {
        let gestures = ["click to open"] + (slack ? ["cmd-click to select"] : []) + ["right-click for more"]
        let flags = pr.flags.isEmpty ? [] : [pr.flags.map(\.text).joined(separator: " · ")]
        return ([pr.title, pr.shortRef] + flags + [gestures.joined(separator: " · ")]).joined(separator: "\n")
    }

    private func open() {
        if AppModel.openGate.allows(pr.url) { NSWorkspace.shared.open(pr.url) }
    }
}
