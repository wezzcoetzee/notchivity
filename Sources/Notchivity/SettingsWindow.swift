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
    private enum SlackField { case channel, token }

    private static let needsApplications = "needs Notchivity in /Applications"

    private static let narrowField: CGFloat = 60
    private static let maxThresholds = 8

    static let width: CGFloat = 660
    static let height: CGFloat = 580

    enum Tab: String, CaseIterable {
        case general = "General", prs = "PRs", usage = "Usage", notifications = "Notifications", displays = "Displays"

        var icon: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .prs: "arrow.triangle.branch"
            case .usage: "chart.pie"
            case .notifications: "bell"
            case .displays: "display"
            }
        }
    }

    init(model: AppModel, navigation: SettingsNavigation) {
        self.model = model
        setup = model.setup
        self.navigation = navigation
    }

    private var tab: Tab { navigation.tab }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                Text(tab == .prs ? "Pull requests" : tab.rawValue)
                    .font(.system(size: 19, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 22)
                    .frame(height: 60)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch tab {
                        case .general: general
                        case .prs: prs
                        case .usage: usage
                        case .notifications: notifications
                        case .displays: displays
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 22)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(tab)
            }
        }
        .frame(width: Self.width, height: min(Self.height, (NSScreen.main?.visibleFrame.height ?? 900) * 0.8))
        .background(Color(red: 0.055, green: 0.055, blue: 0.07))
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

    private var sidebar: some View {
        VStack(spacing: 4) {
            ForEach(Array(Tab.allCases.enumerated()), id: \.element) { index, item in
                Button {
                    navigation.tab = item
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon).frame(width: 17)
                        Text(item.rawValue)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(.white.opacity(tab == item ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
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
        .padding(.horizontal, 10)
        .padding(.top, 44)
        .frame(width: 174)
        .background {
            ZStack {
                Color.black
                RadialGradient(colors: [.pink.opacity(0.24), .clear], center: UnitPoint(x: 0, y: 0.15), startRadius: 0, endRadius: 240)
                RadialGradient(colors: [.purple.opacity(0.26), .clear], center: UnitPoint(x: 1, y: 0.38), startRadius: 0, endRadius: 230)
                RadialGradient(colors: [Aurora.mint.opacity(0.19), .clear], center: UnitPoint(x: 0, y: 0.72), startRadius: 0, endRadius: 180)
            }
            .clipped()
        }
        .overlay(alignment: .trailing) { Color.white.opacity(0.08).frame(width: 1) }
    }

    private func row<Control: View>(
        _ title: String, detail: String? = nil, detailColor: Color = Aurora.secondary, disabled: Bool = false, rule: Bool = true,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).foregroundStyle(disabled ? Aurora.secondary : .white)
                if let detail { Text(detail).font(.detail).foregroundStyle(detailColor) }
            }
            Spacer(minLength: 0)
            control().disabled(disabled)
        }
        .padding(.top, 8)
        .padding(.bottom, rule ? 8 : 0)
        .frame(minHeight: rule ? 41 : 0)
        .overlay(alignment: .bottom) { if rule { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) } }
    }

    private func toggle(
        _ title: String, detail: String? = nil, detailColor: Color = Aurora.secondary, _ binding: Binding<Bool>, disabled: Bool = false
    ) -> some View {
        row(title, detail: detail, detailColor: detailColor, disabled: disabled) {
            Toggle(title, isOn: binding).toggleStyle(.switch).labelsHidden().controlSize(.small).tint(Aurora.mint)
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
                            .background(selected ? Color.info : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(selected ? .black : Aurora.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title): \(option.1)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(2)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.white.opacity(0.12)))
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
                    Text(options.first { $0.0 == binding.wrappedValue }?.1 ?? options.first?.1 ?? "").font(.detail).lineLimit(1).frame(maxWidth: 195, alignment: .trailing)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Aurora.secondary)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(maxWidth: 240, alignment: .trailing)
            .accessibilityLabel(title)
            .accessibilityValue(options.first { $0.0 == binding.wrappedValue }?.1 ?? "")
        }
    }

    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6, content: content)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.stroke))
            .fixedSize()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.title).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .background(.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.09)))
        }
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(Color.link).font(.detail)
    }

    private func field(
        _ title: String, detail: String? = nil, detailColor: Color = Aurora.secondary, placeholder: String, _ binding: Binding<String>,
        secure: Bool = false, width: CGFloat = 180, focus: SlackField? = nil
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

    private var inApplications: Bool { LoginItemManager.inApplications }

    @ViewBuilder private var general: some View {
        section("Startup and setup") {
            if inApplications || !Notifier.shared.available {
                toggle(
                    "Launch at login", detail: loginItem.lastError ?? (inApplications ? nil : Self.needsApplications),
                    detailColor: loginItem.lastError == nil && inApplications ? Aurora.secondary : .warn,
                    Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }), disabled: !inApplications)
            } else {
                row("Launch at login", detail: Self.needsApplications, detailColor: .warn) {
                    FixLink(fix: .moveToApplications, setup: setup)
                }
            }
            row(
                "Setup check", detail: setup.headline,
                detailColor: setup.headlineNeedsLook ? .warn : Aurora.secondary
            ) {
                link("show") { model.openChecklist() }
            }
        }
        section("About") {
            row("Version") {
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev").font(.detail).foregroundStyle(Aurora.secondary)
            }
            row("Quit Notchivity") {
                link("quit") { NSApp.terminate(nil) }
            }
        }
    }

    /// How an ask posts, from the Slack setup check, so the note matches what the next ask will do.
    private var slackNote: (text: String, color: Color) {
        let gesture = "⌘-click several PRs or right-click one to ask for review."
        guard let check = setup.checks.first(where: { $0.id == "slack" }) else { return (gesture, Aurora.secondary) }
        switch check.status {
        case .warn: return (check.detail ?? gesture, .warn)
        case .pass: return ("\((check.detail ?? "").replacing("set up · ", with: "")) · \(gesture)", Aurora.secondary)
        case .fail, .off: return (gesture, Aurora.secondary)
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

    /// A saved channel that is not an ID, so every ask would fail; not shown while one is being typed.
    private var channelIsBad: Bool {
        !slackDirty && trimmed(slack.slackChannel).map { !Config.isChannelID($0) } ?? false
    }

    @ViewBuilder private var prs: some View {
        VStack(alignment: .leading, spacing: 6) {
            section("Category order") {
                CategoryOrderView(order: Binding(get: { settings.categoryOrder }, set: { settings.categoryOrder = $0 }))
            }
            Text("Drag to reorder, starting at the top left.").font(.detail).foregroundStyle(Aurora.secondary)
        }
        section("List display") {
            segmented(
                "Long lists", Binding(get: { settings.overflow }, set: { settings.overflow = $0 }),
                options: [(.viewAll, "View all"), (.scroll, "Scroll")])
            segmented("Visible rows", $settings.rowsBeforeOverflow, options: [4, 6, 8, 10, 12].map { ($0, "\($0)") })
            toggle("Hide drafts", $settings.hideDrafts)
            toggle("Show age", $settings.showAge)
        }
        VStack(alignment: .leading, spacing: 6) {
            section("Ask for review in Slack") {
                field(
                    "Channel ID", detail: channelIsBad ? "not a channel ID · copy it from channel details › About" : "Channel details › About",
                    detailColor: channelIsBad ? .warn : Aurora.secondary, placeholder: "C0123456789", slackField(\.slackChannel), focus: .channel)
                field(
                    "Bot token", detail: "Optional · needs chat:write", placeholder: "xoxb-…",
                    slackField(\.slackBotToken), secure: true, focus: .token)
            }
            .onSubmit { saveSlack() }
            Text(slackNote.text).font(.detail).foregroundStyle(slackNote.color)
            if slackSaveFailed {
                Text("could not update ~/.config/notchivity/config.json").font(.detail).foregroundStyle(Color.warn).padding(.top, 6)
            }
        }
    }

    @ViewBuilder private var usage: some View {
        section("Accounts and alerts") {
            row("Quota source", detail: proxyURL.isEmpty ? "accounts on this Mac" : "CLI proxy · \(URL(string: proxyURL)?.host ?? proxyURL)") {
                link("configure…") { showingProxyConnection = true }
            }
            segmented("Refresh interval", $settings.usageInterval, options: [120.0, 180.0, 300.0, 600.0].map { ($0, "\(Int($0 / 60)) min") })
            row("Notify when usage crosses", detail: "percent of every usage window, once per crossing", rule: false) { EmptyView() }
            thresholdChips($settings.thresholds, draft: $newThreshold)
        }
        section("Spend") {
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
        }
        if !model.accounts.isEmpty {
            section("Account names") {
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
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .leading), count: 5), spacing: 6) {
                ForEach(values.wrappedValue, id: \.self) { value in
                    chip {
                        Text("\(Int(value))%").font(.detail)
                        Button {
                            values.wrappedValue.removeAll { $0 == value }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Aurora.secondary)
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
        .foregroundStyle(disabled ? Aurora.secondary : .white)
        .disabled(disabled)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 41, alignment: .leading)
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

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Notch peek") {
                toggle("Peek in the notch on events", $settings.peekEnabled)
                segmented(
                    "Peek duration", $settings.peekDuration, options: [2.0, 3.0, 5.0, 8.0].map { ($0, "\(Int($0)) s") },
                    disabled: !settings.peekEnabled)
            }
            if !Notifier.shared.available {
                section("Notification Center") {
                    row("Permission", detail: Self.needsApplications, detailColor: .warn) { EmptyView() }
                }
            } else if let fix = setup.notificationFix {
                section("Notification Center") {
                    row("Permission", detail: setup.notificationDetail, detailColor: .warn) { FixLink(fix: fix, setup: setup) }
                }
            }
            ForEach(NotificationGroup.allCases, id: \.self) { group in
                section("Notification Center · \(group.rawValue)") {
                    ForEach(Event.Kind.configurable.filter { NotificationGroup($0) == group }, id: \.self) { kind in
                        toggle(
                            kind.title,
                            Binding(get: { settings.notifies(kind) }, set: { settings.setNotifies(kind, $0) }),
                            disabled: !Notifier.shared.available || setup.notificationFix != nil)
                    }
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

    /// Whether any screen shows the tab: every notch-less Mac does, a notched one only with external displays on.
    private var tabShown: Bool {
        settings.externalDisplays || !NSScreen.screens.contains { $0.auxiliaryTopLeftArea != nil }
    }

    @ViewBuilder private var displays: some View {
        section("Notch") {
            segmented("Hover delay", detail: "before the panel expands", $settings.hoverDelayMs, options: [0, 120, 250, 500].map { ($0, "\($0) ms") })
            let hotKeyTaken = settings.keyboardShortcut && model.hotKeyTaken
            toggle(
                "Open with ⌃⌥N",
                detail: hotKeyTaken ? "taken by another app" : "from any app; the panel lists its keys while you use them",
                detailColor: hotKeyTaken ? .warn : Aurora.secondary, $settings.keyboardShortcut)
            toggle("Show on external displays too", detail: "screens without a notch get a black tab at the top centre", $settings.externalDisplays)
        }
        section("In the tab") {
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

/// Keep the gesture on the grid so moving a category never interrupts the drag.
private struct CategoryOrderView: View {
    @Binding var order: [PRCategory]
    @GestureState private var drag: DragGesture.Value?
    private let rowHeight: CGFloat = 34

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / 2
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 0), GridItem(.flexible())], spacing: 0) {
                ForEach(order, id: \.self) { category in
                    let moving = drag.map { order[index(at: $0.startLocation, width: width)] == category } ?? false
                    HStack(spacing: 7) {
                        Image(systemName: "circle.grid.2x3.fill").font(.system(size: 10)).foregroundStyle(Aurora.secondary)
                        Text(category.title.prefix(1).uppercased() + category.title.dropFirst())
                            .foregroundStyle(color(for: category))
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                    .background(.white.opacity(moving ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .focusable()
                    .offset(moving ? drag?.translation ?? .zero : .zero)
                    .zIndex(moving ? 1 : 0)
                    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                        guard press.modifiers.contains(.option) else { return .ignored }
                        move(category, by: press.key == .leftArrow ? -1 : 1)
                        return .handled
                    }
                    // Dragging needs a pointer; these give the same reorder to the context menu and VoiceOver.
                    .contextMenu {
                        Button("Move earlier") { move(category, by: -1) }.disabled(order.first == category)
                        Button("Move later") { move(category, by: 1) }.disabled(order.last == category)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("position \((order.firstIndex(of: category) ?? 0) + 1) of \(order.count)")
                    .accessibilityAction(named: "Move earlier") { move(category, by: -1) }
                    .accessibilityAction(named: "Move later") { move(category, by: 1) }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).updating($drag) { value, state, _ in
                state = value
            }.onEnded { value in
                let from = index(at: value.startLocation, width: width)
                let to = index(at: value.location, width: width)
                withAnimation(.easeOut(duration: 0.15)) {
                    order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
                }
            })
        }
        .frame(height: rowHeight * 2)
        .padding(.vertical, 5)
        .help("Drag or use ⌥← and ⌥→ to reorder")
    }

    private func index(at point: CGPoint, width: CGFloat) -> Int {
        (point.y < rowHeight ? 0 : 2) + (point.x < width ? 0 : 1)
    }

    private func color(for category: PRCategory) -> Color {
        switch category {
        case .failing: Aurora.coral
        case .needsAction: Aurora.amber
        case .ready: Aurora.status(.good)
        case .awaitingReview: Aurora.status(.waiting)
        }
    }

    private func move(_ category: PRCategory, by step: Int) {
        guard let from = order.firstIndex(of: category), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step)
    }
}
