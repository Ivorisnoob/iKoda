import Charts
import KodaCore
import SwiftUI

/// The day as a clock, midnight at the top: a bar for each hour, as long as the listening that
/// started in it, over a faint track, and the busiest two hours in full colour. Everything is
/// measured from the dial's own size, so the hour marks keep clear of the bars and the time in
/// the middle fits its hole however large the dial is drawn.
struct RecapHoursDial: View {
    let hours: RecapHours
    var tint: Color = .primary
    /// The bars grow out one after another, clockwise from midnight.
    var shown = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            dial(side: side)
                .frame(width: side, height: side)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your hours")
        .accessibilityValue("Most listening from \(Self.hourText(hours.bandStart)) to \(Self.hourText((hours.bandStart + 2) % 24))")
    }

    private func dial(side: CGFloat) -> some View {
        let gutter = side * 0.12
        let outer = side / 2 - gutter
        let inner = outer * 0.52
        let reach = outer - inner
        let width: CGFloat = max(3, 2 * .pi * inner / 24 * 0.58)
        let most: Double = max(hours.heard.max() ?? 0, 1)
        let peak: Set<Int> = [hours.bandStart, (hours.bandStart + 1) % 24]
        return ZStack {
            ForEach(0..<24, id: \.self) { hour in
                let share = CGFloat(hours.heard[hour] / most)
                let grown: CGFloat = shown ? share : 0
                let length: CGFloat = width + (reach - width) * grown
                let strength: Double = peak.contains(hour) ? 1 : (share > 0 ? 0.42 : 0)
                Capsule()
                    .fill(tint.opacity(0.09))
                    .frame(width: width, height: reach)
                    .offset(y: -(inner + reach / 2))
                    .rotationEffect(Self.angle(Double(hour) + 0.5))
                Capsule()
                    .fill(tint.opacity(strength))
                    .frame(width: width, height: length)
                    .offset(y: -(inner + length / 2))
                    .rotationEffect(Self.angle(Double(hour) + 0.5))
                    .animation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.7, bounce: 0.3).delay(Double(hour) * 0.03), value: shown)
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                let radians: Double = Self.angle(Double(hour)).radians
                let radius: CGFloat = outer + gutter / 2
                Text(Self.hourText(hour))
                    .font(.system(size: side * 0.042, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint.opacity(0.6))
                    .fixedSize()
                    .offset(x: CGFloat(sin(radians)) * radius, y: -CGFloat(cos(radians)) * radius)
            }
            VStack(spacing: inner * 0.04) {
                Image(systemName: DayPart(hour: (hours.bandStart + 1) % 24).symbol)
                    .font(.system(size: inner * 0.26, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolRenderingMode(.hierarchical)
                Text(Self.hourText(hours.bandStart))
                    .font(.system(size: inner * 0.4, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("to \(Self.hourText((hours.bandStart + 2) % 24))")
                    .font(.system(size: inner * 0.19, weight: .medium, design: .rounded))
                    .opacity(0.6)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(width: inner * 1.5)
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.8)
            .animation(reduceMotion ? .easeOut(duration: 0.3) : .smooth(duration: 0.6).delay(0.4), value: shown)
        }
    }

    /// Where an hour falls, clockwise from midnight at the top.
    private static func angle(_ hour: Double) -> Angle { .degrees(hour * 15) }

    /// The hour as the listener's clock writes it: "22:00", "10 PM".
    static func hourText(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(hour: hour)) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

/// The period's days in weeks, each square as strong as that day's listening, as Fitness lays
/// out a month of rings. Longer than a year, the latest 53 weeks.
struct RecapCalendarGrid: View {
    let days: [RecapDay]
    var tint: Color = .primary
    var shown = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shownDays: [RecapDay] { Array(days.suffix(53 * 7)) }

    var body: some View {
        let days = shownDays
        let most = max(days.map(\.heard).max() ?? 0, 1)
        let calendar = Calendar.current
        // Days before the first in its week stay empty, so every column is a weekday.
        let lead = days.first.map { (calendar.component(.weekday, from: $0.date) - calendar.firstWeekday + 7) % 7 } ?? 0
        let columns = Array(repeating: GridItem(.flexible(), spacing: days.count > 62 ? 3 : 6), count: 7)
        LazyVGrid(columns: columns, spacing: days.count > 62 ? 3 : 6) {
            ForEach(0..<lead, id: \.self) { _ in Color.clear.aspectRatio(1, contentMode: .fit) }
            ForEach(Array(days.enumerated()), id: \.element.id) { index, day in
                RoundedRectangle(cornerRadius: days.count > 62 ? 2 : 5, style: .continuous)
                    .fill(tint.opacity(day.heard > 0 ? 0.25 + 0.75 * day.heard / most : 0.08))
                    .aspectRatio(1, contentMode: .fit)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.2)
                    .opacity(shown ? 1 : 0)
                    .animation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.5, bounce: 0.3).delay(Double(index) * min(0.012, 1.0 / Double(days.count))), value: shown)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(days.filter { $0.plays > 0 }.count) of \(days.count) days with listening")
    }
}

/// Two songs' plays as they added up, day by day, and the day one overtook the other.
struct RecapRaceChart: View {
    let race: RecapRace
    var tint: Color = .primary
    var shown = true

    private struct Point: Identifiable {
        let song: String
        let day: Int
        let plays: Int
        var id: String { "\(song)-\(day)" }
    }

    private var points: [Point] {
        // Series by id: two versions of a song can share a title.
        let leader = race.leaderSoFar.enumerated().map { Point(song: race.leader.song.id, day: $0.offset, plays: $0.element) }
        let passed = race.passedSoFar.enumerated().map { Point(song: race.passed.song.id, day: $0.offset, plays: $0.element) }
        return leader + passed
    }

    var body: some View {
        Chart {
            ForEach(points) { point in
                LineMark(x: .value("Day", point.day), y: .value("Plays", point.plays))
                    .foregroundStyle(by: .value("Song", point.song))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            RuleMark(x: .value("Overtaken", race.day))
                .foregroundStyle(tint.opacity(0.4))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        .chartForegroundStyleScale([race.leader.song.id: tint, race.passed.song.id: tint.opacity(0.35)])
        .chartLegend(.hidden)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisValueLabel().foregroundStyle(tint.opacity(0.6))
            }
        }
        .mask {
            // Drawn from the left as the card appears.
            GeometryReader { proxy in
                Rectangle().frame(width: shown ? proxy.size.width : 0)
            }
        }
        .animation(.smooth(duration: 1.8).delay(0.3), value: shown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(race.leader.song.title) overtook \(race.passed.song.title)")
    }
}
