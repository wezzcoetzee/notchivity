import NotchivityKit
import SwiftUI

/// The in-notch checklist shown while required checks fail, or when pinned from the menu.
struct SetupView: View {
    @ObservedObject var setup: SetupModel
    @ObservedObject var geometry: NotchGeometry

    /// Same width as the dashboard so the swap between the two never resizes the shape.
    static let width = ExpandedView.width

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                // Amber like the same label under the notch, so the two counts read as one number.
                Text(setup.headline).font(.body).foregroundStyle(setup.headlineNeedsLook ? Color.warn : Color.dim)
                Spacer()
                // The dashboard is always one click away, whatever the results.
                // "skip" while required checks fail, so it is clear the checks are being set aside.
                Button(setup.skippable ? "skip for now" : "close", action: setup.skip).buttonStyle(.plain).foregroundStyle(Color.link)
                    .panelHitTarget()
            }
            .font(.detail).foregroundStyle(Color.dim)
            .padding(.horizontal, 18)
            .frame(height: geometry.notchHeight)
            .padding(.bottom, 8)

            if setup.firstRunInFlight {
                Text("click Always Allow in the macOS prompt").font(.body).foregroundStyle(Color.warn).padding(.horizontal, 18)
            }
            ForEach(setup.requiredToDo) { check in
                SetupRow(check: check, setup: setup)
            }
            if !setup.passed.isEmpty { passedRow }
            if setup.showPassed {
                ForEach(setup.passed) { check in
                    SetupRow(check: check, setup: setup, optional: !check.required)
                }
            }
            if !setup.optionalToDo.isEmpty {
                SectionTitle("Optional").padding(.horizontal, 18).padding(.top, 12)
                ForEach(setup.optionalToDo) { check in
                    SetupRow(check: check, setup: setup, optional: true)
                }
            }
            // Only once the arrow keys are on a row, like the dashboard's legend.
            if setup.focusedCheck != nil {
                Dotted(wraps: true) { ForEach(legend, id: \.self) { Text($0) } }
                    .font(.detail).foregroundStyle(Color.dim)
                    .padding(.horizontal, 18).padding(.top, 8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(legend.joined(separator: ", "))
            }
        }
        .padding(.bottom, 14)
        .frame(width: Self.width)
    }

    /// Passing checks fold into one line so the rows that need a look lead; "show" lists them.
    private var passedRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Dot(color: .good, size: 8).offset(y: 1)
            Text("\(setup.passed.count) passed").font(.body).foregroundStyle(Color.dim)
            Spacer()
            Button(setup.showPassed ? "hide" : "show", action: setup.togglePassed)
                .buttonStyle(.plain).font(.detail).foregroundStyle(Color.link).panelHitTarget()
        }
        .frame(minHeight: ExpandedView.rowHeight)
        .padding(.horizontal, 18)
        .overlay(alignment: .top) { Rectangle().fill(Color.rule).frame(height: 1).padding(.horizontal, 18) }
    }

    private var legend: [String] {
        ["↑↓ move"] + (setup.focusedHasFix ? ["↩ fix"] : []) + ["s \(setup.skippable ? "skip" : "close")"] + (setup.passed.isEmpty ? [] : ["p passed"]) + [
            "esc close"
        ]
    }
}

private struct SetupRow: View {
    let check: SetupCheck
    @ObservedObject var setup: SetupModel
    /// Under the "Optional" label, which already says it, so the detail drops its own "optional ·".
    var optional = false

    private var detail: String? {
        guard optional, let detail = check.detail else { return check.detail }
        if detail == "optional" { return nil }
        return detail.hasPrefix("optional · ") ? String(detail.dropFirst("optional · ".count)) : detail
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Dot(color: color, size: 8).offset(y: 1)
            VStack(alignment: .leading, spacing: 1) {
                // Passing and switched-off rows step back: only what needs a look stays white.
                Text(check.title).font(check.status == .fail ? .bodyStrong : .body)
                    .foregroundStyle(check.status == .pass || check.status == .off ? Color.dim : .white)
                if let detail {
                    Text(detail).font(.detail).foregroundStyle(Color.dim).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The row text reads as one element and the fix stays a separate, pressable button.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(check.spokenSummary)
            if let fix = check.fix { FixLink(fix: fix, setup: setup, checkID: check.id, quiet: optional, rowFocused: setup.focusedCheck == check.id) }
        }
        .padding(.vertical, 5)
        // The dashboard's 43pt row, so the checklist and the PR list share one rhythm.
        .frame(minHeight: ExpandedView.rowHeight)
        // The highlight reaches past the text by the same inset as a PR row's.
        .padding(.horizontal, ExpandedView.rowInset)
        .modifier(RowHighlight(focused: setup.focusedCheck == check.id))
        .overlay(alignment: .top) { Rectangle().fill(Color.rule).frame(height: 1).padding(.horizontal, ExpandedView.rowInset) }
        .padding(.horizontal, 18 - ExpandedView.rowInset)
        .accessibilityElement(children: .contain)
    }

    private var color: Color {
        switch check.status {
        case .pass: return .good
        case .fail: return .bad
        case .warn: return .warn
        case .off: return .standby
        }
    }
}

/// A setup fix as a plain blue link, in the checklist and under a dashboard error. When the
/// click has no other visible effect the link says so: "checking…" for as long as a retry runs,
/// "waiting for sign-in…" after "open Claude Code" (or "waiting for codex…"), "copying…" during a move, or the model's feedback ("copied") for a moment.
struct FixLink: View {
    let fix: SetupCheck.Fix
    @ObservedObject var setup: SetupModel
    /// The row's check id, which keys its feedback; dashboard links without one key it by the fix itself.
    var checkID: String?
    /// An optional fix: Dimmed Grey until hovered or its row has keyboard focus, so required fixes lead the eye.
    var quiet = false
    var rowFocused = false
    @State private var hovering = false

    private var key: String { checkID ?? fix.feedbackKey }

    private var shown: String? {
        if fix.isRetry && setup.retrying { return "checking…" }
        if setup.awaitingSignIn.contains(key) { return "waiting for sign-in…" }
        if let tool = setup.awaitingUsage[key] { return "waiting for \(tool)…" }
        if setup.copying.contains(key) { return "copying…" }
        if setup.terminalPending.contains(key) { return "opening Terminal…" }
        return setup.feedback[key]
    }

    var body: some View {
        Button(shown ?? fix.label) { setup.apply(fix, for: checkID) }
            .buttonStyle(.plain)
            .font(.detail)
            .panelHitTarget()
            .foregroundStyle(shown == nil && (!quiet || hovering || rowFocused) ? Color.link : Color.dim)
            .onHover { hovering = $0 }
    }
}
