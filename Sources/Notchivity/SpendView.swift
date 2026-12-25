import NotchivityKit
import SwiftUI

/// Daily spend and the weekly total share a fixed footprint while inspecting a day.
struct SpendView: View {
    let spend: Spend
    let dailyLimit: Double
    let weeklyLimit: Double

    @State private var hovered: Int?
    @State private var pinned: Int?
    private static let stripHeight: CGFloat = 30
    private static let barWidth: CGFloat = 12
    private static let letters = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        let index = hovered ?? pinned ?? spend.today
        let today = index == spend.today
        VStack(spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                figure(today ? "Today" : weekday(index), spend.days[index].cost, limit: dailyLimit, daily: true)
                Spacer(minLength: 0)
                figure("This week", spend.weekCost, limit: weeklyLimit, daily: false)
                    .overlay(alignment: .bottom) {
                        if weeklyLimit > 0 { Bar(pct: spend.weekCost / weeklyLimit * 100, height: 2, quiet: true) }
                    }
            }
            .lineLimit(1)
            strip.padding(.top, 4)
            letters
        }
        .padding(.horizontal, 14)
        .frame(width: 202, height: 118)
        .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.09)).allowsHitTesting(false) }
        .help("API list prices · " + summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary + ", " + summary)
        .onChange(of: spend.weekStart) { _, _ in
            hovered = nil; pinned = nil
        }
    }

    static var loading: some View {
        Text("Loading spend…").font(.body).foregroundStyle(Aurora.secondary)
            .frame(width: 202, height: 118)
    }

    private func figure(_ name: String, _ cost: Double, limit: Double, daily: Bool) -> some View {
        let period = daily ? "daily" : "weekly"
        return VStack(alignment: daily ? .leading : .trailing, spacing: 2) {
            Text(name).font(.detail).foregroundStyle(Aurora.secondary)
            Text(Spend.money(cost))
                .font(.system(size: daily ? 22 : 15, weight: .semibold).monospacedDigit())
                .minimumScaleFactor(0.6)
                .foregroundStyle(tone(cost, limit: limit) ?? .white)
                .frame(height: 26)
        }
        .padding(.bottom, 3)
        .help(limit > 0 ? "\(Int(cost / limit * 100))% of the \(Spend.limit(limit)) \(period) limit" : summary)
    }

    private func tone(_ cost: Double, limit: Double) -> Color? {
        guard limit > 0 else { return nil }
        let pct = cost / limit * 100
        return pct >= 90 ? Aurora.coral : pct >= 75 ? Aurora.amber : nil
    }

    /// Bars share one scale with the limit line, so a day over the line reads as over.
    private var strip: some View {
        let scale = max(spend.days.map(\.cost).max() ?? 0, dailyLimit, 0.01)
        let height = Self.stripHeight
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(spend.days.indices, id: \.self) { index in
                bar(index, height: height * spend.days[index].cost / scale, limitHeight: height * dailyLimit / scale)
            }
        }
        .frame(height: height, alignment: .bottom)
        .overlay(alignment: .top) {
            if dailyLimit > 0 {
                LimitLine()
                    .stroke(Color.dim, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    .frame(height: 1)
                    .offset(y: height - height * dailyLimit / scale).allowsHitTesting(false)
            }
        }
    }

    /// Past days in Past Bar grey, today mint (or its lamp), days ahead a 2pt Track Grey stub. A
    /// past day over the daily line splits at it, the overage above in Over Bar grey, so the line
    /// reads across every bar and the brighter part is exactly how far over the day went. Bars
    /// are a fixed width centred in their day slot, so the strip reads as a trace, lighter than
    /// the usage gauges above it.
    private func bar(_ index: Int, height: CGFloat, limitHeight: CGFloat) -> some View {
        let day = spend.days[index]
        let ahead = index > spend.today
        let today = index == spend.today
        let shown = ahead || day.cost == 0 ? 2 : max(2, height)
        let overage = !ahead && !today && dailyLimit > 0 && day.cost > dailyLimit ? shown - limitHeight : 0
        let color: Color = ahead ? .track : today ? tone(day.cost, limit: dailyLimit) ?? Aurora.mint : Color(white: 0.56)
        return VStack(spacing: 0) {
            if overage > 0 { Rectangle().fill(Color.overBar).frame(height: overage) }
            Rectangle().fill(hovered == index ? .white : color)
        }
        .frame(width: Self.barWidth, height: shown)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2))
        .frame(maxWidth: .infinity, minHeight: Self.stripHeight, alignment: .bottom)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside && !ahead { hovered = index } else if hovered == index { hovered = nil }
        }
        .onTapGesture { if !ahead { pinned = pinned == index ? nil : index } }
        .help(ahead ? "" : "\(weekday(index)) · \(Spend.money(day.cost)) · \(Spend.tokens(day.tokens)) tokens")
    }

    private var letters: some View {
        HStack(spacing: 5) {
            ForEach(Self.letters.indices, id: \.self) { index in
                Text(Self.letters[index])
                    .foregroundStyle(index == spend.today ? Aurora.mint : Aurora.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .font(.detail)
    }

    /// "1.42B tokens · limit $60/day · $400/week", naming only the limits that are set.
    private var summary: String {
        let tokens = "\(Spend.tokens(spend.weekTokens)) tokens"
        let limits = [(dailyLimit, "day"), (weeklyLimit, "week")].filter { $0.0 > 0 }.map { "\(Spend.limit($0.0))/\($0.1)" }
        return limits.isEmpty ? tokens + " this week" : tokens + " · limit " + limits.joined(separator: " · ")
    }

    private var spokenSummary: String {
        func part(_ name: String, _ cost: Double, _ limit: Double) -> String {
            "\(name) \(Spend.money(cost))" + (limit > 0 ? " of \(Spend.limit(limit))" : "")
        }
        let peak = spend.days.indices.filter { $0 <= spend.today }.max { spend.days[$0].cost < spend.days[$1].cost }
        let peakPart =
            peak.flatMap { spend.days[$0].cost > 0 ? $0 : nil }
            .map { ", peak \(weekday($0, style: .wide)) \(Spend.money(spend.days[$0].cost))" } ?? ""
        return "spend, " + part("today", spend.todayCost, dailyLimit) + ", " + part("this week", spend.weekCost, weeklyLimit) + peakPart
    }

    private func weekday(_ index: Int, style: Date.FormatStyle.Symbol.Weekday = .abbreviated) -> String {
        let date = Spend.calendar.date(byAdding: .day, value: index, to: spend.weekStart) ?? spend.weekStart
        return date.formatted(.dateTime.weekday(style))
    }
}

/// The daily limit across the strip.
private struct LimitLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
