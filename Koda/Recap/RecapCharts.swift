import Charts
import KodaCore
import SwiftUI

/// The day as a clock face: twenty-four equal slices from midnight at the top, each as strong
/// as the listening that started in that hour.
struct RecapHoursDial: View {
    let hours: RecapHours
    var tint: Color = .primary
    /// Slices light up one after another, clockwise from midnight.
    var shown = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Slice: Identifiable {
        let hour: Int
        let share: Double
        var id: Int { hour }
    }

    private var slices: [Slice] {
        let most = max(hours.heard.max() ?? 0, 1)
        return hours.heard.enumerated().map { Slice(hour: $0.offset, share: $0.element / most) }
    }

    var body: some View {
        Chart(slices) { slice in
            SectorMark(angle: .value("Hour", 1), innerRadius: .ratio(0.58), angularInset: 1.5)
                .cornerRadius(3)
                .foregroundStyle(tint.opacity(shown ? 0.12 + 0.88 * slice.share : 0.06))
        }
        .chartLegend(.hidden)
        .animation(reduceMotion ? .easeOut(duration: 0.3) : .smooth(duration: 1.2), value: shown)
        .overlay {
            VStack(spacing: 0) {
                Text(Self.hourText(hours.bandStart))
                    .font(.scaledSystem(size: 28, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("to \(Self.hourText((hours.bandStart + 2) % 24))")
                    .font(.scaled(.subheadline).weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .overlay(alignment: .top) { Self.mark("0") }
        .overlay(alignment: .trailing) { Self.mark("6") }
        .overlay(alignment: .bottom) { Self.mark("12") }
        .overlay(alignment: .leading) { Self.mark("18") }
        .padding(18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Most listening between \(Self.hourText(hours.bandStart)) and \(Self.hourText((hours.bandStart + 2) % 24))")
    }

    private static func mark(_ text: String) -> some View {
        Text(text)
            .font(.scaled(.caption2).weight(.semibold).monospacedDigit())
            .foregroundStyle(.tertiary)
            .padding(-16)
    }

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
