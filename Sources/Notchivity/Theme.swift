import NotchivityKit
import SwiftUI

extension Color {
    static let bad = Color(red: 0.97, green: 0.32, blue: 0.29)
    static let warn = Color(red: 0.82, green: 0.60, blue: 0.13)
    static let good = Color(red: 0.25, green: 0.73, blue: 0.31)
    static let info = Color(red: 0.74, green: 0.55, blue: 1.0)
    static let link = Color(red: 0.35, green: 0.65, blue: 1.0)
    static let dim = Color(white: 0.47)
    /// Dimmed Grey on a filled row (hover, selected, focused), where plain Dimmed Grey loses contrast.
    static let dimOnFill = Color(white: 0.62)
    static let standby = Color(white: 0.25)
    /// Past days on the spend strip: below Dimmed Grey, but at 3:1 on black because the bars carry data.
    static let pastBar = Color(white: 0.36)
    /// The part of a past day's bar over the daily limit: still grey, but a clear step above Past Bar.
    static let overBar = Color(white: 0.7)
    static let stroke = Color(white: 0.2)
    static let track = Color(white: 0.13)
    static let rule = Color(white: 0.09)
    static let hover = Color(white: 0.08)

    init(_ tone: Tone) {
        switch tone {
        case .bad: self = .bad
        case .warn: self = .warn
        case .good: self = .good
        case .dim: self = .dim
        case .info: self = .info
        case .waiting: self = .link
        }
    }

    static func tone(for category: PRCategory) -> Color {
        switch category {
        case .failing: return .bad
        case .needsAction: return .warn
        case .ready: return .good
        case .awaitingReview: return .link
        }
    }

    /// A PR's dot: its category's lamp, or Standby Grey for an idle draft, which its "draft" flag explains.
    static func dot(for pr: PullRequest) -> Color { pr.idleDraft ? .standby : .tone(for: pr.category) }

    /// White under 75%, amber to 90%, red above. An `old` reading (failed to refresh, or long
    /// ago) is grey unless it is red, which matters at any age.
    static func usage(_ pct: Double, old: Bool = false) -> Color {
        pct >= 90 ? .bad : old ? .dim : pct >= 75 ? .warn : .white
    }
}

/// The five sizes the app uses. Every value that ticks goes through these, so digits stay steady.
/// `title` and `body` deliberately shadow SwiftUI's statics of the same name inside this module:
/// the 28pt system title has no place in the notch.
extension Font {
    /// Peek headline only.
    static let title = Font.system(size: 13, weight: .semibold).monospacedDigit()
    /// PR titles, failing check titles, Settings body and tabs.
    static let bodyStrong = Font.system(size: 12.5, weight: .semibold).monospacedDigit()
    /// Usage labels and percentages, the header's worst item, empty-state lines.
    static let body = Font.system(size: 12, weight: .medium).monospacedDigit()
    /// Refs, flags, ages, sub-labels, links, chips.
    static let detail = Font.system(size: 11).monospacedDigit()
    /// Uppercase tracked section titles.
    static let label = Font.system(size: 10.5, weight: .semibold).monospacedDigit()
}

extension View {
    /// Pads a small link's hit area to at least 24pt tall without changing layout.
    func panelHitTarget() -> some View {
        padding(.vertical, 6).contentShape(Rectangle()).padding(.vertical, -6)
    }
}

/// Children joined by one dimmed " · ", so every separator in the panel looks and spaces alike.
/// The dot takes the font of its surroundings, so a site sets one on or above the `Dotted`.
/// `wraps` flows the children onto as many lines as they need, with a dot only between neighbours
/// on the same line, never at a line's start or end.
struct Dotted<Content: View>: View {
    var alignment: VerticalAlignment = .firstTextBaseline
    var wraps = false
    @ViewBuilder var content: Content

    var body: some View {
        _VariadicView.Tree(DottedLayout(alignment: alignment, wraps: wraps)) { content }
    }
}

private struct DottedLayout: _VariadicView_MultiViewRoot {
    let alignment: VerticalAlignment
    let wraps: Bool

    @ViewBuilder
    func body(children: _VariadicView.Children) -> some View {
        let joined = ForEach(Array(children.enumerated()), id: \.offset) { index, child in
            if index > 0 {
                Text(" · ").foregroundStyle(Color.dim).layoutPriority(1).accessibilityHidden(true)
                    .layoutValue(key: IsSeparator.self, value: true)
            }
            child
        }
        if wraps {
            DottedFlow { joined }
        } else {
            HStack(alignment: alignment, spacing: 0) { joined }
        }
    }
}

private struct IsSeparator: LayoutValueKey {
    static let defaultValue = false
}

/// Places each child at its ideal size, left to right, starting a new line when the next one
/// would not fit. A separator before a line break is placed at zero size, so it draws nothing.
private struct DottedFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + (frame?.minX ?? 0), y: bounds.minY + (frame?.minY ?? 0)),
                proposal: frame.map { ProposedViewSize($0.size) } ?? .zero)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect?], size: CGSize) {
        var frames = [CGRect?](repeating: nil, count: subviews.count)
        var origin = CGPoint.zero
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        var pendingSeparator: (index: Int, size: CGSize)?
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if subview[IsSeparator.self] {
                pendingSeparator = (index, size)
                continue
            }
            let separator = pendingSeparator
            pendingSeparator = nil
            if origin.x > 0, origin.x + (separator?.size.width ?? 0) + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + lineHeight)
                lineHeight = 0
            } else if origin.x > 0, let separator {
                frames[separator.index] = CGRect(origin: origin, size: separator.size)
                origin.x += separator.size.width
                lineHeight = max(lineHeight, separator.size.height)
            }
            frames[index] = CGRect(origin: origin, size: size)
            origin.x += size.width
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, origin.x)
        }
        return (frames, CGSize(width: widest, height: origin.y + lineHeight))
    }
}

struct Bar: View {
    let pct: Double?
    var height: CGFloat = 5
    /// Greys the fill like the percentage beside it when the reading is in doubt; red stays red.
    var old = false
    /// A secondary window's line: grey until it reaches amber, so only an alarm pulls the eye.
    var quiet = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.track)
                if let pct {
                    Capsule().fill(quiet && pct < 75 ? Color.dim : Color.usage(pct, old: old)).frame(
                        width: max(height, proxy.size.width * CGFloat(min(pct, 100) / 100)))
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
    }
}

/// Filled for a PR state; `hollow` marks a system fault, so the two never read alike.
struct Dot: View {
    let color: Color
    var size: CGFloat = 7
    var hollow = false
    var body: some View {
        Group {
            if hollow { Circle().strokeBorder(color, lineWidth: 1.5) } else { Circle().fill(color) }
        }
        .frame(width: size, height: size)
    }
}
