import AppKit
import NotchivityKit
import SwiftUI

/// Cmd-, only works once the window is open: the app is an accessory and the notch panel never
/// activates it.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    static let windowTitle = "Notchivity Settings"
    private var window: NSWindow?
    private let navigation = SettingsNavigation()

    /// `tab` jumps to a tab (the setup check's Slack fix lands on PRs); nil keeps the last one.
    /// `focusSlack` puts the cursor in Channel ID when it is empty or not an ID (selecting it), else
    /// in Bot token, for "open Slack settings".
    func show(model: AppModel, tab: SettingsView.Tab? = nil, focusSlack: Bool = false) {
        if let tab { navigation.tab = tab }
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: SettingsView.width, height: SettingsView.height),
                styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = Self.windowTitle
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .black
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SettingsView(model: model, navigation: navigation))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if focusSlack { navigation.slackFocusRequests += 1 }
    }

    /// Releases the window, its backing store, and its SwiftUI view tree once closed so Settings
    /// does not stay resident in RAM or observe `AppModel` updates while hidden.
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        Task { @MainActor [weak self] in
            guard let self, self.window === closing, !closing.isVisible else { return }
            closing.contentView = nil
            closing.delegate = nil
            self.window = nil
        }
    }
}

/// The selected tab, outside the view so callers can open Settings on a given tab.
@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsView.Tab
    /// Bumped to ask the view to focus an empty or bad Channel ID; a counter so a repeat request still fires.
    @Published var slackFocusRequests = 0
    init(tab: SettingsView.Tab = .general) { self.tab = tab }
}

/// House-style settings: black, a tab strip, plain rows separated by hairlines. Every control
/// but the Slack fields writes through; those save on Return, focus loss, a pause in typing, tab switch,
/// window resign-key, close or quit.
/// There is no Save, and closing never loses an edit.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var setup: SetupModel
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var loginItem = LoginItemManager.shared
    @ObservedObject private var navigation: SettingsNavigation
    @State private var slack = Config.load()
    @State private var slackSaveFailed = false
    /// Typed but not yet written; see the type's doc comment for when it saves.
    @State private var slackDirty = false
    @State private var slackDebounce: Task<Void, Never>?
    @FocusState private var slackFocus: SlackField?
    @State private var newThreshold = ""
    @State private var newSpendThreshold = ""
    @State private var proxyURL = Config.load().cliProxyURL ?? ""
    @State private var showingProxyConnection = false
    /// The current tab's content height, so the window fits it; nil until first measured.
    @State private var contentHeight: CGFloat?

    private enum SlackField { case channel, token }

    private static let needsApplications = "needs Notchivity in /Applications"

    private static let narrowField: CGFloat = 60
    private static let maxThresholds = 8

    static let width: CGFloat = 560
    /// The window's height before the first tab is measured.
    static let height: CGFloat = 580
    /// The tab strip above the scroll area: its 34pt top inset, the tab labels and their padding.
    private static let tabsHeight: CGFloat = 62

    enum Tab: String, CaseIterable { case general = "General", prs = "PRs", usage = "Usage", notifications = "Notifications", displays = "Displays" }

    init(model: AppModel, navigation: SettingsNavigation) {
        self.model = model
        setup = model.setup
        self.navigation = navigation
    }

    private var tab: Tab { navigation.tab }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            tabs
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .general: general
                    case .prs: prs
                    case .usage: usage
                    case .notifications: notifications
                    case .displays: displays
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: scrollHeight)
            // A capped tab closes on a hairline, as the notch's scrolling list does.
            .overlay(alignment: .bottom) { if scrollCapped { Rectangle().fill(Color.rule).frame(height: 1) } }
        }
        .frame(width: Self.width)
        .background(Color.black)
        .foregroundStyle(.white)
        .font(.bodyStrong)
        .preferredColorScheme(.dark)
        // At the root, not on the General tab, so they fire whichever tab is showing.
        .onChange(of: navigation.tab) { saveSlack() }
        .onChange(of: slackFocus) { saveSlack() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if (note.object as? NSWindow)?.title == SettingsWindowController.windowTitle { saveSlack() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if (note.object as? NSWindow)?.title == SettingsWindowController.windowTitle { saveSlack() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in saveSlack() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow)?.title == SettingsWindowController.windowTitle else { return }
            if !slackDirty { slack = Config.load() }
            // Back from System Settings, where notifications may just have been allowed.
            if tab == .notifications { setup.refreshNotificationStatus() }
        }
        .onChange(of: navigation.slackFocusRequests) {
            // A hop past this update, so the PRs tab the same request switched to has its fields.
            Task { @MainActor in
                let channelOK = trimmed(slack.slackChannel).map(Config.isChannelID) ?? false
                slackFocus = channelOK ? .token : .channel
                // Selected, so pasting the real value replaces a bad one.
                Task { @MainActor in (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil) }
            }
        }
        .sheet(isPresented: $showingProxyConnection) {
            CLIProxyConnectionView { savedURL in
                proxyURL = savedURL
                Task { await model.usageConfigurationChanged() }
            }
        }
    }

    /// Each tab sizes the window to its rows, as macOS settings windows do, up to 80% of the screen.
    private var maxScrollHeight: CGFloat { (NSScreen.main?.visibleFrame.height ?? 900) * 0.8 - Self.tabsHeight }
    private var scrollHeight: CGFloat { min(contentHeight ?? Self.height - Self.tabsHeight, maxScrollHeight) }
    private var scrollCapped: Bool { (contentHeight ?? 0) > maxScrollHeight }

    /// Cmd-1 to Cmd-5 switch tabs, matching macOS Settings windows, and each tab's tooltip says so.
    /// Every tab is Body Strong, so only colour marks the selected one and no width shifts.
    private var tabs: some View {
        HStack(spacing: 18) {
            ForEach(Array(Tab.allCases.enumerated()), id: \.element) { index, item in
                Button {
                    navigation.tab = item
                } label: {
                    Text(item.rawValue)
                        .foregroundStyle(tab == item ? .white : Color.dim)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help("⌘\(index + 1)")
                .accessibilityLabel("\(item.rawValue) tab")
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
            Spacer()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .padding(.horizontal, 20)
        .padding(.top, 34)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.track).frame(height: 1) }
    }

    // MARK: Rows

    /// A disabled row dims its title too, so switches that cannot change do not read as live.
    /// `rule: false` for a title row whose control is the chip row below it: one hairline closes the pair,
    /// and the title drops the row's minimum height so it sits on its chips.
    /// A nil title leaves only the detail, for a note that applies to the whole section.
    private func row<Control: View>(
        _ title: String?, detail: String? = nil, detailColor: Color = .dim, disabled: Bool = false, rule: Bool = true,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 1) {
                if let title { Text(title).foregroundStyle(disabled ? Color.dim : .white) }
                if let detail { Text(detail).font(.detail).foregroundStyle(detailColor) }
            }
            Spacer()
            control().disabled(disabled)
        }
        .padding(.top, 8)
        .padding(.bottom, rule ? 8 : 0)
        // The dashboard's 43pt row, so Settings and the notch share one rhythm.
        .frame(minHeight: rule ? ExpandedView.rowHeight : 0)
        .overlay(alignment: .bottom) { if rule { Rectangle().fill(Color.rule).frame(height: 1) } }
    }

    private func toggle(
        _ title: String, detail: String? = nil, detailColor: Color = .dim, _ binding: Binding<Bool>, disabled: Bool = false
    ) -> some View {
        row(title, detail: detail, detailColor: detailColor, disabled: disabled) {
            Toggle(title, isOn: binding).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
    }

    private func segmented<Value: Hashable>(
        _ title: String, detail: String? = nil, _ binding: Binding<Value>,
        options: [(Value, String)], disabled: Bool = false
    ) -> some View {
        row(title, detail: detail, disabled: disabled) {
            HStack(spacing: 0) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    let selected = binding.wrappedValue == option.0
                    Button {
                        binding.wrappedValue = option.0
                    } label: {
                        Text(option.1)
                            .font(.detail)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(selected ? Color.white : .clear)
                            .foregroundStyle(selected ? .black : Color.dim)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title): \(option.1)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.stroke))
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }

    /// For choices whose count depends on the data (accounts), where a segmented control would overflow.
    private func menu<Value: Hashable>(
        _ title: String, detail: String? = nil, _ binding: Binding<Value>, options: [(Value, String)], disabled: Bool = false
    ) -> some View {
        row(title, detail: detail, disabled: disabled) {
            Menu {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Button(option.1) { binding.wrappedValue = option.0 }
                }
            } label: {
                chip {
                    Text(options.first { $0.0 == binding.wrappedValue }?.1 ?? options.first?.1 ?? "").font(.detail)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Color.dim)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(options.first { $0.0 == binding.wrappedValue }?.1 ?? "")
        }
    }

    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6, content: content)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.stroke))
            .fixedSize()
    }

    private func section(_ title: String) -> some View {
        SectionTitle(title).padding(.top, 18)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(Color.link).font(.detail)
    }

    private func field(
        _ title: String, detail: String? = nil, detailColor: Color = .dim, placeholder: String, _ binding: Binding<String>,
        secure: Bool = false, width: CGFloat = 260, focus: SlackField? = nil
    ) -> some View {
        row(title, detail: detail, detailColor: detailColor) {
            chip {
                Group {
                    if secure { SecureField(placeholder, text: binding) } else { TextField(placeholder, text: binding) }
                }
                .textFieldStyle(.plain)
                .font(.body)
                .multilineTextAlignment(.trailing)
                .frame(width: width)
                .accessibilityLabel(title)
                .focused($slackFocus, equals: focus)
            }
        }
    }

    // MARK: General

    private var inApplications: Bool { LoginItemManager.inApplications }

    private var general: some View {
        VStack(alignment: .leading, spacing: 0) {
            if inApplications || !Notifier.shared.available {
                toggle(
                    "Launch at login", detail: loginItem.lastError ?? (inApplications ? nil : Self.needsApplications),
                    detailColor: loginItem.lastError == nil && inApplications ? .dim : .warn,
                    Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }), disabled: !inApplications)
            } else {
                row("Launch at login", detail: Self.needsApplications, detailColor: .warn) {
                    FixLink(fix: .moveToApplications, setup: setup)
                }
            }
            row(
                "Setup check", detail: setup.headline,
                detailColor: setup.headlineNeedsLook ? .warn : .dim
            ) {
                link("show") { model.openChecklist() }
            }
            section("About")
            row("Version") {
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev").font(.detail).foregroundStyle(Color.dim)
            }
            row("Quit Notchivity") {
                link("quit") { NSApp.terminate(nil) }
            }
        }
    }

    /// Typing saves after a pause, but a half-typed channel waits for Return, focus loss, a tab switch or close.
    /// How an ask posts, from the Slack setup check, so the note matches what the next ask will do.
    private var slackNote: (text: String, color: Color) {
        let gesture = "then ⌘-click PRs, or right-click one"
        guard let check = setup.checks.first(where: { $0.id == "slack" }) else { return (gesture, .dim) }
        switch check.status {
        case .warn: return (check.detail ?? gesture, .warn)
        case .pass: return ("\((check.detail ?? "").replacing("set up · ", with: "")) · \(gesture)", .dim)
        case .fail, .off: return (gesture, .dim)
        }
    }

    private func slackField(_ key: WritableKeyPath<Config, String?>) -> Binding<String> {
        Binding(
            get: { slack[keyPath: key] ?? "" },
            set: {
                slack[keyPath: key] = $0
                slackDirty = true
                slackDebounce?.cancel()
                slackDebounce = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled { saveSlack(debounced: true) }
                }
            })
    }

    /// Writes both Slack fields over the file as it is now. `slack` is re-read whenever the
    /// window comes forward, so a hand edit to config.json (README documents it) is not undone.
    private func saveSlack(debounced: Bool = false) {
        slackDebounce?.cancel()
        guard slackDirty else { return }
        let channel = trimmed(slack.slackChannel).map(Config.channelID(from:))
        if channel != trimmed(slack.slackChannel) { slack.slackChannel = channel }
        let holdChannel = debounced && !(channel.map(Config.isChannelID) ?? false)
        do {
            var config = try Config.loadForUpdate()
            if !holdChannel { config.slackChannel = channel }
            config.slackBotToken = trimmed(slack.slackBotToken)
            try config.save()
            slackDirty = holdChannel
            slackSaveFailed = false
        } catch {
            slackSaveFailed = true
        }
        model.reloadConfig()
    }

    private func trimmed(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    // MARK: PRs

    /// A saved channel that is not an ID, so every ask would fail; not shown while one is being typed.
    private var channelIsBad: Bool {
        !slackDirty && trimmed(slack.slackChannel).map { !Config.isChannelID($0) } ?? false
    }

    private var prs: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Category order", detail: "drag, or ⌥← ⌥→ on a focused chip; leftmost is listed first", rule: false) { EmptyView() }
            CategoryOrderView(order: Binding(get: { settings.categoryOrder }, set: { settings.categoryOrder = $0 }))
            segmented(
                "When the list is long", Binding(get: { settings.overflow }, set: { settings.overflow = $0 }),
                options: [(.viewAll, "view all"), (.scroll, "scroll")])
            segmented("Rows before overflow", $settings.rowsBeforeOverflow, options: [4, 6, 8, 10, 12].map { ($0, "\($0)") })
            toggle("Hide drafts", $settings.hideDrafts)
            toggle("Show age", $settings.showAge)
            section("Ask for review in Slack")
            Group {
                field(
                    "Channel ID", detail: channelIsBad ? "not a channel ID · copy it from channel details › About" : "in channel details › About",
                    detailColor: channelIsBad ? .warn : .dim, placeholder: "C0123456789", slackField(\.slackChannel), focus: .channel)
                field(
                    "Bot token", detail: "optional · needs chat:write", placeholder: "xoxb-…",
                    slackField(\.slackBotToken), secure: true, focus: .token)
            }
            .onSubmit { saveSlack() }
            row(nil, detail: slackNote.text, detailColor: slackNote.color) { EmptyView() }
            if slackSaveFailed {
                Text("could not update ~/.config/notchivity/config.json").font(.detail).foregroundStyle(Color.warn).padding(.top, 6)
            }
        }
    }

    // MARK: Usage

    private var usage: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Quota source", detail: proxyURL.isEmpty ? "accounts on this Mac" : "CLI proxy · \(URL(string: proxyURL)?.host ?? proxyURL)") {
                link("configure…") { showingProxyConnection = true }
            }
            segmented("Refresh interval", $settings.usageInterval, options: [120.0, 180.0, 300.0, 600.0].map { ($0, "\(Int($0 / 60)) min") })
            row("Notify when usage crosses", detail: "percent of every usage window, once per crossing", rule: false) { EmptyView() }
            thresholdChips($settings.thresholds, draft: $newThreshold)
            section("Spend")
            field(
                "Daily spend limit", detail: "whole dollars, empty for none", placeholder: "none", dollars($settings.dailySpendLimit),
                width: Self.narrowField)
            field(
                "Weekly spend limit", detail: "whole dollars, empty for none · week starts Monday", placeholder: "none",
                dollars($settings.weeklySpendLimit), width: Self.narrowField)
            let noSpendLimit = settings.dailySpendLimit <= 0 && settings.weeklySpendLimit <= 0
            row(
                "Notify when spend crosses",
                detail: noSpendLimit ? "set a limit above to use these" : "percent of each limit, once per crossing",
                disabled: noSpendLimit, rule: false
            ) { EmptyView() }
            thresholdChips($settings.spendThresholds, draft: $newSpendThreshold, disabled: noSpendLimit)
            // Last, like "In the tab" on Displays, so the rows above do not read as part of it.
            if !model.accounts.isEmpty {
                section("Names")
                ForEach(model.accounts) { account in
                    field(account.label, detail: nameDetail(account), placeholder: "rename", accountName(account.id))
                }
            }
        }
    }

    /// Provider (when the name does not already say it) and sign-in folder, which tell apart two
    /// accounts the discovery labelled the same (two gmail sign-ins are both "gmail").
    private func nameDetail(_ account: AccountUsage) -> String? {
        let parts = [
            account.provider.name == account.label ? nil : account.provider.name,
            account.configDirectory.map { URL(fileURLWithPath: $0).lastPathComponent },
        ]
        let detail = parts.compactMap { $0 }.joined(separator: " · ")
        return detail.isEmpty ? nil : detail
    }

    /// Writes straight through so the notch shows the new name as it is typed; blank
    /// falls back to the name discovered from the sign-in, which is the row's title.
    private func accountName(_ id: String) -> Binding<String> {
        Binding(
            get: { settings.accountNames[id] ?? "" },
            set: {
                settings.accountNames[id] = $0; model.applyAccountNames()
            })
    }

    /// Percent chips with an "add %" chip that commits on Return or focus loss, for usage and spend alerts alike. A new
    /// value must be a percentage in 1...100 not already listed. Disabled chips dim like a disabled row's title.
    private func thresholdChips(_ values: Binding<[Double]>, draft: Binding<String>, disabled: Bool = false) -> some View {
        let pending = Double(draft.wrappedValue).flatMap { (1...100).contains($0) && !values.wrappedValue.contains($0) ? $0 : nil }
        func add() {
            guard let pending else { return }
            values.wrappedValue = (values.wrappedValue + [pending]).sorted()
            draft.wrappedValue = ""
        }
        let invalid = !draft.wrappedValue.isEmpty && pending == nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                ForEach(values.wrappedValue, id: \.self) { value in
                    chip {
                        Text("\(Int(value))%").font(.detail)
                        Button {
                            values.wrappedValue.removeAll { $0 == value }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.dim)
                                .frame(width: 18, height: 18).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, -2)
                        .accessibilityLabel("Remove \(Int(value)) percent")
                    }
                }
                if values.wrappedValue.count < Self.maxThresholds {
                    chip { ThresholdDraftField(draft: draft, add: add) }
                }
            }
            if invalid {
                Text("1 to 100, not already listed").font(.detail).foregroundStyle(Color.warn)
            }
        }
        .foregroundStyle(disabled ? Color.dim : .white)
        .disabled(disabled)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: ExpandedView.rowHeight, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.rule).frame(height: 1) }
    }

    /// Whole dollars as text for a field; empty means no limit. Takes the integer part of what is
    /// typed or pasted, so "$60.50" is 60, not 6050, and "1,200" is 1200.
    private func dollars(_ limit: Binding<Double>) -> Binding<String> {
        Binding(
            get: { limit.wrappedValue > 0 ? String(Int(limit.wrappedValue)) : "" },
            set: { text in
                let whole = text.filter { !",_".contains($0) && !$0.isWhitespace }.drop { $0 == "$" }.prefix(while: \.isNumber).prefix(5)
                limit.wrappedValue = Double(String(whole)) ?? 0
            })
    }

    // MARK: Notifications

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggle("Peek in the notch on events", $settings.peekEnabled)
            segmented(
                "Peek duration", $settings.peekDuration, options: [2.0, 3.0, 5.0, 8.0].map { ($0, "\(Int($0)) s") },
                disabled: !settings.peekEnabled)
            section("Notification Center")
            if !Notifier.shared.available {
                row("Permission", detail: Self.needsApplications, detailColor: .warn) { EmptyView() }
            } else if let fix = setup.notificationFix {
                row("Permission", detail: setup.notificationDetail, detailColor: .warn) { FixLink(fix: fix, setup: setup) }
            }
            ForEach(NotificationGroup.allCases, id: \.self) { group in
                Text(group.rawValue).font(.detail).foregroundStyle(Color.dim).padding(.top, 16).accessibilityAddTraits(.isHeader)
                ForEach(Event.Kind.configurable.filter { NotificationGroup($0) == group }, id: \.self) { kind in
                    toggle(
                        kind.title,
                        Binding(get: { settings.notifies(kind) }, set: { settings.setNotifies(kind, $0) }),
                        disabled: !Notifier.shared.available || setup.notificationFix != nil)
                }
            }
        }
        .onAppear { setup.refreshNotificationStatus() }
    }

    /// The Notification Center switches by subject, so "Usage failing" is not the twelfth row of one list.
    private enum NotificationGroup: String, CaseIterable {
        case prs = "PRs", usage = "Usage and spend", faults = "Faults"

        /// Nil for the kinds that only peek.
        init?(_ kind: Event.Kind) {
            switch kind {
            case .ciFailed, .conflicts, .changesRequested, .newThreads, .approved, .ready, .merged: self = .prs
            case .usageThreshold, .limitReset, .spendThreshold: self = .usage
            case .fetchBroken, .usageBroken: self = .faults
            case .welcome, .askResult: return nil
            }
        }
    }

    // MARK: Displays

    /// Whether any screen shows the tab: every notch-less Mac does, a notched one only with external displays on.
    private var tabShown: Bool {
        settings.externalDisplays || !NSScreen.screens.contains { $0.auxiliaryTopLeftArea != nil }
    }

    private var displays: some View {
        VStack(alignment: .leading, spacing: 0) {
            segmented("Hover delay", detail: "before the panel expands", $settings.hoverDelayMs, options: [0, 120, 250, 500].map { ($0, "\($0) ms") })
            let hotKeyTaken = settings.keyboardShortcut && model.hotKeyTaken
            toggle(
                "Open with ⌃⌥N",
                detail: hotKeyTaken ? "taken by another app" : "from any app; the panel lists its keys while you use them",
                detailColor: hotKeyTaken ? .warn : .dim, $settings.keyboardShortcut)
            toggle("Show on external displays too", detail: "screens without a notch get a black tab at the top centre", $settings.externalDisplays)
            section("In the tab")
            toggle("Usage", detail: "usage % and bar for one account", $settings.collapsedUsage, disabled: !tabShown)
            menu(
                "Account", $settings.underlineAccount,
                options: [("", "most used")] + model.accounts.map { ($0.id, $0.displayLabel) },
                disabled: !tabShown || !settings.collapsedUsage)
            segmented(
                "PRs", Binding(get: { settings.indicator }, set: { settings.indicator = $0 }),
                options: [(.counts, "counts"), (.dots, "dots"), (.none, "nothing")], disabled: !tabShown)
        }
    }
}

/// The "add %" field. Return, leaving the field, a tab switch or the window losing key adds a valid
/// draft, so typed digits never sit there unsaved; an invalid one stays for its hint.
private struct ThresholdDraftField: View {
    @Binding var draft: String
    let add: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField("add %", text: $draft)
            .textFieldStyle(.plain)
            .font(.detail)
            .frame(width: 40)
            .focused($focused)
            .onChange(of: draft) { _, text in draft = String(text.filter(\.isNumber).prefix(3)) }
            .onChange(of: focused) { _, now in if !now { add() } }
            .onSubmit(add)
            .onDisappear(perform: add)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in add() }
            .accessibilityLabel("Add threshold percent")
    }
}

/// Drag-to-reorder chips for the PR categories. One drag gesture on the whole row (a
/// per-chip gesture dies when the reorder rebuilds the chip). Slot positions are derived
/// from measured chip widths, so the target index never flickers while frames animate.
/// A focused chip moves with ⌥← / ⌥→ and keeps its focus as it goes.
struct CategoryOrderView: View {
    @Binding var order: [PRCategory]
    @State private var widths: [PRCategory: CGFloat] = [:]
    @State private var drag: (category: PRCategory, grabX: CGFloat)?
    @State private var pointerX: CGFloat = 0
    @FocusState private var focused: PRCategory?

    private let spacing: CGFloat = 6

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(order, id: \.self) { category in
                HStack(spacing: 6) {
                    Dot(color: .tone(for: category), size: 7)
                    Text(category.title).font(.detail)
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Color.black)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(drag?.category == category || focused == category ? Color(white: 0.5) : .stroke))
                .background(GeometryReader { geo in Color.clear.preference(key: ChipWidths.self, value: [category: geo.size.width]) })
                .offset(x: offset(for: category))
                .zIndex(drag?.category == category ? 1 : 0)
                .transaction { if drag?.category == category { $0.animation = nil } }
                .focusable()
                .focused($focused, equals: category)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    guard press.modifiers.contains(.option) else { return .ignored }
                    move(category, by: press.key == .leftArrow ? -1 : 1)
                    return .handled
                }
                // Dragging needs a pointer; these give the same reorder to the context menu and VoiceOver.
                .contextMenu {
                    Button("Move Left") { move(category, by: -1) }.disabled(order.first == category)
                    Button("Move Right") { move(category, by: 1) }.disabled(order.last == category)
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint("position \((order.firstIndex(of: category) ?? 0) + 1) of \(order.count)")
                .accessibilityAction(named: "Move Left") { move(category, by: -1) }
                .accessibilityAction(named: "Move Right") { move(category, by: 1) }
            }
        }
        .animation(.easeOut(duration: 0.15), value: order)
        .onPreferenceChange(ChipWidths.self) { widths = $0 }
        .contentShape(Rectangle())
        .gesture(gesture)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: ExpandedView.rowHeight, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.rule).frame(height: 1) }
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if drag == nil {
                    guard let hit = order.first(where: { slot(of: $0).contains(value.startLocation.x) }) else { return }
                    drag = (hit, value.startLocation.x - slot(of: hit).mid)
                }
                guard let drag, let from = order.firstIndex(of: drag.category) else { return }
                pointerX = value.location.x
                let mid = pointerX - drag.grabX
                let to = order.filter { $0 != drag.category && slot(of: $0).mid < mid }.count
                if from != to { order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to) }
            }
            .onEnded { _ in withAnimation(.easeOut(duration: 0.15)) { drag = nil } }
    }

    private func move(_ category: PRCategory, by step: Int) {
        guard let from = order.firstIndex(of: category), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step)
    }

    /// Where a chip rests in the row for the current order, from measured widths.
    private func slot(of category: PRCategory) -> (mid: CGFloat, contains: (CGFloat) -> Bool) {
        var x: CGFloat = 0
        for item in order {
            let width = widths[item] ?? 0
            if item == category { return (x + width / 2, { $0 >= x && $0 <= x + width }) }
            x += width + spacing
        }
        return (0, { _ in false })
    }

    private func offset(for category: PRCategory) -> CGFloat {
        guard let drag, drag.category == category else { return 0 }
        return pointerX - drag.grabX - slot(of: category).mid
    }
}

private struct ChipWidths: PreferenceKey {
    static let defaultValue: [PRCategory: CGFloat] = [:]
    static func reduce(value: inout [PRCategory: CGFloat], nextValue: () -> [PRCategory: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}
