import NotchivityKit
import SwiftUI

/// The usage column's last block: today's and this week's spend at API list prices, and one bar
/// per day from Monday. Against a limit the figures and today's bar take the usage lamps (amber
/// from 75%, red from 90%); without one they stay white. A weekly limit adds a thin bar under the
/// week figure, as wide as it, in the usage bars' language.
struct SpendView: View {
    let spend: Spend
    let dailyLimit: Double
    let weeklyLimit: Double

    static let stripHeight: CGFloat = 44
    private static let barWidth: CGFloat = 14
    private static let letters = ["m", "t", "w", "t", "f", "s", "s"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Spend")
            HStack(alignment: .firstTextBaseline) {
                figure("today", spend.todayCost, limit: dailyLimit, period: "daily")
                Spacer(minLength: 8)
                figure("week", spend.weekCost, limit: weeklyLimit, period: "weekly")
                    .padding(.bottom, weeklyLimit > 0 ? 5 : 0)
                    .overlay(alignment: .bottom) {
                        if weeklyLimit > 0 { Bar(pct: spend.weekCost / weeklyLimit * 100, height: 2, quiet: true) }
                    }
            }
            .font(.body)
            .lineLimit(1)
            .padding(.top, ExpandedView.firstLineTop)
            strip.padding(.top, 8)
            letters.padding(.top, 3)
            Text(summary).font(.detail).foregroundStyle(Color.dim).padding(.top, 3)
        }
        .padding(.top, 12)
        .help("Claude Code, Codex and Grok Build tokens priced at API list prices. A subscription is billed differently.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary)
    }

    /// Stands in for the block until the first read of the logs finishes, so it never appears
    /// under the pointer.
    static var loading: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Spend")
            Text("loading…").font(.body).foregroundStyle(Color.dim).padding(.top, ExpandedView.firstLineTop)
        }
        .padding(.top, 12)
    }

    /// The period word is dim so the amount is the reading; the amount takes the lamp and stays
    /// bare. Its share of the limit is in the tooltip, and the limit itself in the summary line,
    /// where it has room.
    @ViewBuilder
    private func figure(_ name: String, _ cost: Double, limit: Double, period: String) -> some View {
        let text = Text("\(name) ").foregroundStyle(Color.dim) + Text(Spend.money(cost)).foregroundStyle(tone(cost, limit: limit) ?? .white)
        if limit > 0 {
            text.help("\(Int(cost / limit * 100))% of the \(Spend.limit(limit)) \(period) limit")
        } else {
            text
        }
    }

    private func tone(_ cost: Double, limit: Double) -> Color? {
        limit > 0 ? Color.usage(cost / limit * 100) : nil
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
                    .offset(y: height - height * dailyLimit / scale)
            }
        }
    }

    /// Past days in Past Bar grey, today white (or its lamp), days ahead a 2pt Track Grey stub. A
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
        let color: Color = ahead ? .track : today ? tone(day.cost, limit: dailyLimit) ?? .white : .pastBar
        return VStack(spacing: 0) {
            if overage > 0 { Rectangle().fill(Color.overBar).frame(height: overage) }
            Rectangle().fill(color)
        }
        .frame(width: Self.barWidth, height: shown)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2))
        .frame(maxWidth: .infinity)
        .help(ahead ? "" : "\(weekday(index)) · \(Spend.money(day.cost)) · \(Spend.tokens(day.tokens)) tokens")
    }

    private var letters: some View {
        HStack(spacing: 5) {
            ForEach(Self.letters.indices, id: \.self) { index in
                Text(Self.letters[index])
                    .foregroundStyle(index == spend.today ? .white : Color.dim)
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
