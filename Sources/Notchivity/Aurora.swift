import NotchivityKit
import SwiftUI

/// Local to the expanded panel. The top edge still meets a black hardware notch.
enum Aurora {
    static let secondary = Color(white: 0.73)
    static let mint = Color(red: 0.45, green: 0.94, blue: 0.84)
    static let amber = Color(red: 1, green: 0.75, blue: 0.39)
    static let coral = Color(red: 1, green: 0.52, blue: 0.51)

    static func status(_ tone: Tone) -> Color {
        switch tone {
        case .bad: return coral
        case .warn: return amber
        case .good: return Color(red: 0.45, green: 0.90, blue: 0.71)
        case .waiting: return Color(red: 0.51, green: 0.73, blue: 1)
        case .dim: return secondary
        case .info: return .info
        }
    }

    static var backdrop: some View {
        ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.055)
            glow(.pink, x: 0.15)
            glow(.purple, x: 0.48)
            glow(mint, x: 0.86)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 88).frame(maxHeight: .infinity, alignment: .top)
        }
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22))
    }

    private static func glow(_ color: Color, x: CGFloat) -> some View {
        RadialGradient(colors: [color.opacity(0.19), .clear], center: UnitPoint(x: x, y: 0.44), startRadius: 0, endRadius: 165)
            .frame(maxHeight: 300).frame(maxHeight: .infinity, alignment: .top)
    }
}

struct UsageRing: View {
    let account: AccountUsage
    let lead: AccountUsage.Window
    let percentage: Double?
    let alternate: Double?
    let reset: String?
    let twin: String?
    let old: Bool
    @State private var hovering = false
    @State private var pinned = false

    private var inspecting: Bool { hovering || pinned }

    private func tint(for value: Double?) -> Color {
        guard let percentage = value else { return Aurora.secondary }
        if percentage >= 90 { return Aurora.coral }
        if old { return Aurora.secondary }
        if percentage >= 75 { return Aurora.amber }
        switch account.provider {
        case .claude: return Color(red: 1, green: 0.6, blue: 0.81)
        case .codex: return Color(red: 0.74, green: 0.65, blue: 1)
        case .grok: return Aurora.mint
        case .antigravity: return Color(red: 0.49, green: 0.77, blue: 1)
        }
    }

    private var caption: String {
        if inspecting {
            if alternate != nil { return lead == .session ? "Weekly usage" : "Session usage" }
            return lead.label.capitalized + " usage"
        }
        guard let reset else { return lead.label.capitalized + " usage" }
        return lead == .session || lead == .monthly ? "Resets " + reset : "Week · " + reset
    }

    var body: some View {
        let value = inspecting ? alternate ?? percentage : percentage
        let tint = tint(for: value)
        VStack(spacing: 4) {
            ZStack {
                if let value {
                    Circle().stroke(tint.opacity(0.16), lineWidth: 5)
                    Circle().trim(from: 0, to: min(1, max(0, value / 100)))
                        .stroke(
                            LinearGradient(colors: [tint, tint.opacity(0.78)], startPoint: .leading, endPoint: .trailing),
                            style: StrokeStyle(lineWidth: 5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("\(Int(value))").font(.system(size: 19, weight: .semibold).monospacedDigit())
                        Text("%").font(.title)
                    }
                } else {
                    Text("?").font(.system(size: 19, weight: .semibold))
                }
            }
            .foregroundStyle(old ? Aurora.secondary : .white)
            .frame(width: 62, height: 62).padding(5)
            HStack(spacing: 3) {
                Text(account.displayLabel).font(.title)
                if let twin { Text(twin).font(.detail).fixedSize() }
            }
            Text(caption).font(.detail).minimumScaleFactor(0.85)
                .foregroundStyle((percentage ?? 0) >= 75 && !inspecting ? tint : Aurora.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 120)
        .background(.white.opacity(inspecting ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { pinned.toggle() }
    }
}
