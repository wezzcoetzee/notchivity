import NotchivityKit
import SwiftUI

/// Picks the view for the current state and draws the black shape that extends the notch.
struct RootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var geometry: NotchGeometry
    @ObservedObject private var setup: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, geometry: NotchGeometry) {
        self.model = model
        self.geometry = geometry
        setup = model.setup
    }

    var body: some View {
        content
            // Content fades in as the black shape finishes growing (100ms in, 100ms fade against
            // the 220ms ease-out, which is most of the way there by then), and vanishes
            // at once on the way back, so text never sits over a half-sized background.
            // `.id` makes the switch branch a real insertion; a transition on the bare switch never fires.
            // Removal needs its own zero-length animation: `.identity` inherits the 220ms state
            // animation below, so SwiftUI kept the old content on screen until it ended, then popped it.
            .transition(
                reduceMotion
                    ? .identity
                    : .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.1).delay(0.1)),
                        removal: .opacity.animation(.linear(duration: 0)))
            )
            .id(geometry.state)
            .foregroundStyle(.white)
            .background(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius).fill(.black))
            .contextMenu { menu }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { geometry.shapeFrame = $0 }
            .onHover { geometry.onHover($0) }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: geometry.state)
            .frame(width: NotchWindowController.windowSize.width, height: NotchWindowController.windowSize.height, alignment: .top)
    }

    @ViewBuilder private var content: some View {
        switch geometry.state {
        case .collapsed: CollapsedView(model: model, geometry: geometry, setup: setup)
        case .peek: PeekView(event: model.peek, geometry: geometry, dismiss: geometry.onPeekTap)
        case .expanded where setup.visible: SetupView(setup: setup, geometry: geometry)
        case .expanded: ExpandedView(model: model, geometry: geometry)
        }
    }

    private var radius: CGFloat { geometry.state == .collapsed ? 12 : 22 }

    @ViewBuilder private var menu: some View {
        Button("Refresh Now") { model.refreshAll() }
        if model.peek != nil { Button("Dismiss Peek") { model.dismissPeek() } }
        Button("Setup Check") { geometry.state == .expanded ? setup.pin() : model.openChecklist() }
        Button("Settings…") { SettingsWindowController.shared.show(model: model) }
        Divider()
        Button("Quit Notchivity") { NSApp.terminate(nil) }
    }
}

/// The collapsed state. On a hardware notch the shape matches the notch exactly, so nothing
/// shows and nothing overlaps the menu bar; the one exception is the setup line, which hangs
/// below the notch while first-run setup is incomplete: "click Always Allow" while the first
/// checks raise keychain prompts, then "N to set up". On other screens the black
/// tab carries the usage bar and PR indicator, each switchable in Displays settings.
struct CollapsedView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var geometry: NotchGeometry
    @ObservedObject var setup: SetupModel
    @ObservedObject private var settings = Settings.shared
    /// Overrides the Displays setting; only the screenshot gallery passes one.
    var indicator: Settings.Indicator?

    private static let setupLineHeight: CGFloat = 18
    /// Past this many PRs the dots draw one fewer and count the rest.
    private static let maxDots = 8
    /// Silent once setup has passed or was skipped, so a later outage stays on the dashboard's
    /// inline error line instead of hanging off the notch.
    private var setupPending: Bool { setup.outstanding > 0 || setup.firstRunInFlight }
    private var setupLine: Bool { setupPending && !geometry.isFake }
    private var setupText: String { setup.firstRunInFlight ? "click Always Allow" : "\(setup.outstanding) to set up" }
    /// Scales down rather than widen the shape past the notch onto the menu bar.
    private var setupLabel: some View {
        Text(setupText)
            .foregroundStyle(Color.warn)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    var body: some View {
        // A ZStack keeps its frame with no children; a Group would collapse to nothing on a hardware notch.
        ZStack {
            if setupLine {
                setupLabel
                    .font(.detail)
                    .padding(.horizontal, 8)
                    .frame(height: Self.setupLineHeight)
                    .padding(.top, geometry.notchHeight)
            } else if geometry.isFake {
                HStack(spacing: 10) {
                    if settings.collapsedUsage {
                        let account = model.underlineAccount
                        let pct = account.flatMap { model.displayPct($0, model.leadWindow($0)) }
                        // A reading that failed to refresh or is old greys out rather than posing as live.
                        let failing = account.map(model.isOld) ?? false
                        if let pct {
                            Text("\(Int(pct))%").foregroundStyle(Color.usage(pct, old: failing)).accessibilityHidden(true)
                        } else if account != nil {
                            Text("?").foregroundStyle(Color.dim).accessibilityHidden(true)
                        }
                        Bar(pct: pct, height: 2, old: failing)
                    } else {
                        Spacer(minLength: 0)
                    }
                    prIndicator
                }
                .font(.detail)
                .padding(.horizontal, 14)
            }
        }
        .frame(width: geometry.notchWidth, height: geometry.notchHeight + (setupLine ? Self.setupLineHeight : 0))
        .modifier(NotchAccessibility(model: model, geometry: geometry, label: accessibilityLabel))
    }

    /// The state the keyboard open also speaks, then what the tab shows. While the first checks
    /// run, the label under the notch says what to do instead.
    private var accessibilityLabel: String {
        let state = setup.firstRunInFlight ? setupText : model.spokenState
        let tab = geometry.isFake ? [settings.collapsedUsage ? usageSummary : nil, prSummary].compactMap { $0 } : []
        return (["Notchivity", state] + tab).joined(separator: ", ")
    }

    /// The tab's PR indicator in words. Nil while the setup label or the fetch-failing ring stands
    /// in for it, since the label already names those.
    private var prSummary: String? {
        let mode = indicator ?? settings.indicator
        guard !setupPending, model.prError == nil, mode != .none else { return nil }
        if model.orderedPRs.isEmpty, model.lastPRsAt != nil { return "no open PRs" }
        switch mode {
        case .counts:
            let failing = model.count(.failing), action = model.count(.needsAction)
            return failing + action == 0 ? nil : "\(failing) failing, \(action) needs action"
        case .dots: return PRCategory.allCases.map { "\(model.count($0)) \($0.title)" }.joined(separator: ", ")
        case .none: return nil
        }
    }

    /// What the usage bar and its percentage show, spoken once for the whole tab.
    private var usageSummary: String {
        let pct = model.underlineAccount.flatMap { model.displayPct($0, model.leadWindow($0)) }
        return "\(model.underlineAccount?.displayLabel ?? "usage") \(pct.map { "\(Int($0)) percent used" } ?? "usage unknown")"
    }

    @ViewBuilder private var prIndicator: some View {
        let failing = model.count(.failing), action = model.count(.needsAction)
        if setupPending {
            setupLabel.layoutPriority(1)
        } else if model.prError != nil {
            Dot(color: .warn, size: 7, hollow: true)
        } else {
            let mode = indicator ?? settings.indicator
            if mode != .none, model.orderedPRs.isEmpty, model.lastPRsAt != nil {
                // "Nothing open, all fetched" reads the same in either mode.
                Dot(color: .good, size: 5)
            } else {
                switch mode {
                case .counts:
                    HStack(spacing: 6) {
                        if failing > 0 { Text("\(failing)").foregroundStyle(Color.bad) }
                        if action > 0 { Text("\(action)").foregroundStyle(Color.warn) }
                    }
                case .dots:
                    let prs = model.orderedPRs
                    let shown = prs.count > Self.maxDots ? Self.maxDots - 1 : prs.count
                    HStack(spacing: 3) {
                        ForEach(prs.prefix(shown)) { Dot(color: .dot(for: $0), size: 5) }
                        if prs.count > shown { Text("+\(prs.count - shown)").foregroundStyle(Color.dim).padding(.leading, 1) }
                    }
                case .none:
                    EmptyView()
                }
            }
        }
    }
}

/// A one-line drop-down for a fresh event, shown for a few seconds without hover.
struct PeekView: View {
    let event: Event?
    @ObservedObject var geometry: NotchGeometry
    var dismiss: () -> Void = {}

    /// Each part keeps the headline's style; the " · " between them is Dotted's dim regular one.
    /// The event words keep their room and later parts truncate in the middle, so a long PR ref
    /// keeps its number. A burst's trailing "3 more" is a count: dim like the notch's other
    /// counts, and never truncated.
    private var headline: some View {
        var parts = (event?.headline ?? "").components(separatedBy: " · ")
        let more = parts.count > 1 && parts.last?.wholeMatch(of: #/\d+ more/#) != nil ? parts.removeLast() : nil
        return Dotted {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                Text(part).font(.title).lineLimit(1)
                    .truncationMode(index == 0 ? .tail : .middle)
                    .layoutPriority(index == 0 ? 1 : 0)
            }
            if let more { Text(more).font(.title).foregroundStyle(Color.dim).fixedSize().layoutPriority(1) }
        }
    }

    /// A fault in the app's own plumbing, not a PR's state: drawn as the hollow ring, never a filled lamp.
    private var systemFault: Bool {
        guard let event else { return false }
        return event.kind == .fetchBroken || event.kind == .usageBroken || (event.kind == .askResult && event.tone == .warn)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Dot(color: Color(event?.tone ?? .dim), size: 14, hollow: systemFault)
            VStack(alignment: .leading, spacing: 2) {
                headline
                if let detail = event?.detail {
                    Text(detail).font(.detail).foregroundStyle(Color.dim).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, geometry.notchHeight + 6)
        .padding(.bottom, 12)
        .frame(width: 440)
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = event?.url {
                NSWorkspace.shared.open(url)
                dismiss()
            } else {
                geometry.onPeekExpand()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Makes the collapsed notch, a hardware one that draws nothing or the external display's tab, a
/// single control that names the app's state (plus the tab's readings) and opens the panel.
private struct NotchAccessibility: ViewModifier {
    @ObservedObject var model: AppModel
    @ObservedObject var geometry: NotchGeometry
    @ObservedObject private var settings = Settings.shared
    let label: String

    private var hint: String { settings.keyboardShortcut && !model.hotKeyTaken ? "control option N opens it" : "" }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityHint(hint)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { geometry.onKeyboardOpen() }
    }
}
