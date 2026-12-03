import KodaCore
import SwiftUI

/// The pictures a story draws by hand: the days as a waveform, a song's days as ticks, an
/// artist's day as a ridge, the hours as a ring of the songs heard in them, and the record the
/// period pressed. Each is a function of how far along it is, so a card can draw any moment.
nonisolated enum RecapDraw {
    // MARK: Days

    /// Every day of the period as a bar standing on the middle line, as tall as the listening
    /// that day and in the colour of its song: the period drawn like a song's waveform, growing
    /// out from the left as `progress` runs.
    static func waveform(_ context: inout GraphicsContext, size: CGSize, heard: [Double], colors: [Color], progress: Double) {
        let count = heard.count
        guard count > 0, colors.count == count else { return }
        let most = max(heard.max() ?? 0, 1)
        let pitch = size.width / CGFloat(count)
        let width = min(max(1, pitch * 0.62), 14)
        let middle = size.height / 2
        let head = progress * Double(count)
        for index in 0..<count {
            let grown = RecapTime.ease(head, from: Double(index), over: 1)
            guard grown > 0 else { break }
            let share = heard[index] > 0 ? 0.1 + 0.9 * (heard[index] / most).squareRoot() : 0.04
            let height = max(width, size.height * CGFloat(share * grown))
            let x = pitch * (CGFloat(index) + 0.5)
            let rect = CGRect(x: x - width / 2, y: middle - height / 2, width: width, height: height)
            let fill: Color = heard[index] > 0 ? colors[index] : .white.opacity(0.18)
            context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(fill))
        }
    }

    /// One tick for each day of the period, lit in the song's colour on the days it was played;
    /// they spring up one after another from `start`.
    static func dayTicks(_ context: inout GraphicsContext, size: CGSize, count: Int, lit: Set<Int>, color: Color, t: Double, start: Double) {
        guard count > 0 else { return }
        let pitch = size.width / CGFloat(count)
        let width = max(1.5, min(pitch * 0.55, 5))
        let step = 1.3 / Double(count)
        for day in 0..<count {
            let grown = RecapTime.spring(t, from: start + Double(day) * step, response: 0.4, damping: 0.55)
            guard grown > 0 else { break }
            let isLit = lit.contains(day)
            let reach = (size.height - width) * CGFloat(min(1.15, grown)) * (isLit ? 1 : 0.4)
            let x = pitch * (CGFloat(day) + 0.5)
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: size.height - width / 2))
            tick.addLine(to: CGPoint(x: x, y: size.height - width / 2 - reach))
            context.stroke(tick, with: .color(isLit ? color : .white.opacity(0.2)),
                           style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }

    // MARK: The race

    /// A series' plays so far at a fractional day, between the ends of the days around it.
    static func value(_ series: [Int], at day: Double) -> Double {
        guard !series.isEmpty else { return 0 }
        let low = min(max(0, Int(day)), series.count - 1)
        let high = min(low + 1, series.count - 1)
        let part = day - Double(low)
        return Double(series[low]) + Double(series[high] - series[low]) * part
    }

    /// Where a series' line is at `day` in `rect`, the plays rising from its foot.
    static func point(_ series: [Int], at day: Double, days: Int, most: Int, in rect: CGRect) -> CGPoint {
        let x = rect.minX + rect.width * CGFloat(day / Double(max(1, days - 1)))
        let y = rect.maxY - rect.height * CGFloat(value(series, at: day) / Double(max(1, most)))
        return CGPoint(x: x, y: y)
    }

    /// A series' line from the first day to `day`.
    static func line(_ series: [Int], to day: Double, days: Int, most: Int, in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: point(series, at: 0, days: days, most: most, in: rect))
        var at = 0.0
        while at < day {
            at = min(day, at + 0.25)
            path.addLine(to: point(series, at: at, days: days, most: most, in: rect))
        }
        return path
    }

    // MARK: Ridges

    /// An artist's day (97 samples, midnight to midnight, scaled to their busiest moment) as a
    /// landscape standing on `rect`'s foot: the filled area and its edge.
    static func ridge(_ samples: [Double], in rect: CGRect) -> (area: Path, edge: Path) {
        var area = Path()
        var edge = Path()
        guard samples.count > 1 else { return (area, edge) }
        area.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        for (index, sample) in samples.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(samples.count - 1)
            let point = CGPoint(x: x, y: rect.maxY - rect.height * CGFloat(sample))
            area.addLine(to: point)
            if index == 0 { edge.move(to: point) } else { edge.addLine(to: point) }
        }
        area.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        area.closeSubpath()
        return (area, edge)
    }

    // MARK: The hours

    /// The angle of a moment of the day on a dial with midnight at the top, going clockwise.
    static func dialAngle(hours: Double) -> Angle {
        .degrees(hours / 24 * 360 - 90)
    }

    /// Twenty-four wedges round `center`, each as long as that hour's listening (square-rooted,
    /// so a quiet hour still shows) and in the colour of the song heard most in it. They grow
    /// one after another, clockwise from midnight, from `start`.
    static func hoursRing(_ context: inout GraphicsContext, center: CGPoint, inner: CGFloat, span: CGFloat,
                          heard: [Double], colors: [Color?], t: Double, start: Double) {
        guard heard.count == 24, colors.count == 24 else { return }
        let most = max(heard.max() ?? 0, 1)
        for hour in 0..<24 {
            let grown = RecapTime.spring(t, from: start + Double(hour) * 0.045, response: 0.5, damping: 0.6)
            guard grown > 0 else { continue }
            let share = heard[hour] > 0 ? 0.12 + 0.88 * (heard[hour] / most).squareRoot() : 0.05
            let outer = inner + span * CGFloat(share * min(1.12, grown))
            let from = dialAngle(hours: Double(hour)).degrees + 1.3
            let to = dialAngle(hours: Double(hour + 1)).degrees - 1.3
            var wedge = Path()
            wedge.addArc(center: center, radius: outer, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
            wedge.addArc(center: center, radius: inner, startAngle: .degrees(to), endAngle: .degrees(from), clockwise: true)
            wedge.closeSubpath()
            let fill: Color = heard[hour] > 0 ? (colors[hour] ?? .white) : .white.opacity(0.12)
            context.fill(wedge, with: .color(fill))
        }
    }

    /// An arc along a circle, clockwise from `from` to `to` hours of the day.
    static func dialArc(center: CGPoint, radius: CGFloat, from: Double, to: Double) -> Path {
        var path = Path()
        let start = dialAngle(hours: from)
        path.move(to: CGPoint(x: center.x + radius * CGFloat(cos(start.radians)), y: center.y + radius * CGFloat(sin(start.radians))))
        path.addArc(center: center, radius: radius, startAngle: start, endAngle: dialAngle(hours: to), clockwise: false)
        return path
    }

    // MARK: The record

    /// The label's width as a share of the record's.
    static let labelShare: CGFloat = 0.31

    /// The period pressed into a record, as Koda for Android presses it: a ring for each day, the
    /// first nearest the label, every play an arc along its day from the minute it started, as
    /// long as it was heard, midnight at the top, in its song's colour. `cut` (0 to 1) cuts the
    /// plays in the order they happened, so the record grows outward as it is pressed.
    static func pressing(_ context: inout GraphicsContext, size: CGSize, grooves: [RecapGroove], days: Int,
                         colors: [String: Color], cut: Double) {
        let side = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = side / 2
        let disc = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: side, height: side))
        context.fill(disc, with: .radialGradient(
            Gradient(colors: [Color(white: 0.13), Color(white: 0.04), Color(white: 0.09)]),
            center: center, startRadius: 0, endRadius: radius))
        context.stroke(disc, with: .color(.white.opacity(0.08)), lineWidth: 1)
        guard !grooves.isEmpty, days > 0 else { return }

        let label = radius * labelShare
        let first = label * 1.12
        let pitch = (radius * 0.96 - first) / CGFloat(days)
        // Where rings are wide apart (a week) each stands alone; packed finer than a point (a
        // year) they overlap a little, so the colour reads as bands rather than a haze.
        let width = pitch >= 2 ? pitch * 0.72 : max(0.9, pitch * 1.25)
        let shown = cut * Double(grooves.count)
        let lastIndex = min(grooves.count - 1, max(0, Int(shown)))
        let lastDay = shown <= 0 ? -1 : grooves[lastIndex].day

        // The empty grooves of every day reached, faintly, where they can be told apart: a
        // year's worth at this size would only be a grey disc.
        if pitch >= 2, lastDay >= 0 {
            var rings = Path()
            for day in 0...lastDay {
                let r = first + pitch * (CGFloat(day) + 0.5)
                rings.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            context.stroke(rings, with: .color(.white.opacity(0.06)), lineWidth: width)
        }

        // One path per song, stroked once in its colour.
        var paths: [String: Path] = [:]
        for (index, groove) in grooves.enumerated() {
            let local = min(1, max(0, shown - Double(index)))
            if local <= 0 { break }
            let r = first + pitch * (CGFloat(groove.day) + 0.5)
            let start = dialAngle(hours: groove.minute / 60)
            let sweep = max(0.4, groove.length / 1440 * 360) * local
            let from = CGPoint(x: center.x + r * CGFloat(cos(start.radians)), y: center.y + r * CGFloat(sin(start.radians)))
            var path = paths[groove.songID] ?? Path()
            path.move(to: from)
            path.addArc(center: center, radius: r, startAngle: start, endAngle: .degrees(start.degrees + sweep), clockwise: false)
            paths[groove.songID] = path
        }
        for (songID, path) in paths {
            context.stroke(path, with: .color(colors[songID] ?? .white.opacity(0.85)), style: StrokeStyle(lineWidth: width, lineCap: .butt))
        }
    }

    /// Light falling on a record from above: two soft gleams across the grooves, which stay put
    /// while the record turns under them.
    static func sheen(_ context: inout GraphicsContext, size: CGSize) {
        let side = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let disc = Path(ellipseIn: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
        let gleam = Gradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .white.opacity(0.13), location: 0.08),
            .init(color: .clear, location: 0.18),
            .init(color: .clear, location: 0.5),
            .init(color: .white.opacity(0.09), location: 0.58),
            .init(color: .clear, location: 0.68),
            .init(color: .clear, location: 1),
        ])
        context.fill(disc, with: .conicGradient(gleam, center: center, angle: .degrees(-60)))
    }

    // MARK: A clock

    /// Sixty marks round a clock face, the hours longer, and the time so far drawn as an arc from
    /// twelve: an hour hand's sweep, for an hour of the small hours.
    static func clockFace(_ context: inout GraphicsContext, size: CGSize, hours: Double, color: Color, progress: Double) {
        let side = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outer = side / 2 - 2
        for mark in 0..<60 {
            let angle = Angle.degrees(Double(mark) * 6 - 90)
            let isHour = mark % 5 == 0
            let length: CGFloat = isHour ? side * 0.05 : side * 0.025
            var tick = Path()
            tick.move(to: CGPoint(x: center.x + outer * CGFloat(cos(angle.radians)), y: center.y + outer * CGFloat(sin(angle.radians))))
            tick.addLine(to: CGPoint(x: center.x + (outer - length) * CGFloat(cos(angle.radians)),
                                     y: center.y + (outer - length) * CGFloat(sin(angle.radians))))
            context.stroke(tick, with: .color(.white.opacity(isHour ? 0.6 : 0.25)), lineWidth: isHour ? 2 : 1)
        }
        // Twelve hours round the face, so 3:12 sits where a clock's hour hand would.
        let swept = hours.truncatingRemainder(dividingBy: 12) * progress
        guard swept > 0 else { return }
        let radius = outer - side * 0.085
        let start = Angle.degrees(-90)
        let end = Angle.degrees(swept / 12 * 360 - 90)
        var arc = Path()
        arc.move(to: CGPoint(x: center.x, y: center.y - radius))
        arc.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
        context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: side * 0.022, lineCap: .round))
        let dot = CGPoint(x: center.x + radius * CGFloat(cos(end.radians)), y: center.y + radius * CGFloat(sin(end.radians)))
        let r = side * 0.03
        context.fill(Path(ellipseIn: CGRect(x: dot.x - r, y: dot.y - r, width: r * 2, height: r * 2)), with: .color(.white))
    }
}

/// Where each day of a period goes when it is laid out as calendars: one large month, or up to a
/// year of small months, three to a row, each with its weeks from the calendar's first weekday.
nonisolated struct RecapCalendarLayout: Sendable {
    nonisolated struct Month: Sendable {
        var title: String
        var origin: CGPoint
    }

    /// The square of each day, by its index in the period; nil for days not shown.
    var tiles: [CGRect?]
    var months: [Month]
    /// The weekday initials over a single month, and where each goes.
    var weekdays: [(String, CGPoint)]
    var tile: CGFloat
    var height: CGFloat

    init(dates: [Date], width: CGFloat, height available: CGFloat, calendar: Calendar) {
        tiles = Array(repeating: nil, count: dates.count)
        months = []
        weekdays = []
        tile = 0
        height = 0
        guard !dates.isEmpty, width > 0, available > 0 else { return }

        // The months the days fall in, the latest twelve.
        var keys: [DateComponents] = []
        for date in dates {
            let key = calendar.dateComponents([.year, .month], from: date)
            if keys.last != key { keys.append(key) }
        }
        let shownKeys = Array(keys.suffix(12))
        let single = shownKeys.count == 1
        let columns = single ? 1 : (shownKeys.count <= 4 ? 2 : 3)
        let rows = (shownKeys.count + columns - 1) / columns
        let gapX: CGFloat = single ? 0 : 16
        let gapY: CGFloat = single ? 0 : 14
        let header: CGFloat = single ? 22 : 18
        let blockWidth = (width - gapX * CGFloat(columns - 1)) / CGFloat(columns)

        func weeks(of key: DateComponents) -> Int {
            guard let first = calendar.date(from: key), let range = calendar.range(of: .day, in: .month, for: first) else { return 6 }
            let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
            return (lead + range.count + 6) / 7
        }
        // Small months all leave room for six weeks, so the grid of them lines up.
        let weekRows = single ? weeks(of: shownKeys[0]) : 6
        let byWidth = blockWidth / 7
        let byHeight = (available - gapY * CGFloat(rows - 1) - header * CGFloat(rows)) / CGFloat(rows * weekRows)
        let pitch = max(2, min(byWidth, byHeight, single ? 52 : 22))
        tile = pitch * 0.84
        let blockHeight = header + pitch * CGFloat(weekRows)
        height = blockHeight * CGFloat(rows) + gapY * CGFloat(rows - 1)

        var origins: [DateComponents: CGPoint] = [:]
        for (index, key) in shownKeys.enumerated() {
            let origin = CGPoint(x: CGFloat(index % columns) * (blockWidth + gapX), y: CGFloat(index / columns) * (blockHeight + gapY))
            origins[key] = origin
            let first = calendar.date(from: key) ?? Date()
            let title = single ? "" : first.formatted(.dateTime.month(.abbreviated))
            months.append(Month(title: title, origin: origin))
        }
        if single {
            let symbols = calendar.veryShortStandaloneWeekdaySymbols
            for column in 0..<7 {
                let symbol = symbols[(column + calendar.firstWeekday - 1) % 7]
                weekdays.append((symbol, CGPoint(x: pitch * (CGFloat(column) + 0.5), y: header / 2 - 2)))
            }
        }
        for (index, date) in dates.enumerated() {
            let key = calendar.dateComponents([.year, .month], from: date)
            guard let origin = origins[key], let first = calendar.date(from: key) else { continue }
            let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
            let place = lead + calendar.component(.day, from: date) - 1
            let x = origin.x + pitch * CGFloat(place % 7) + (pitch - tile) / 2
            let y = origin.y + header + pitch * CGFloat(place / 7) + (pitch - tile) / 2
            tiles[index] = CGRect(x: x, y: y, width: tile, height: tile)
        }
    }

    /// The day whose square is nearest `point`, if it is close enough to mean it.
    func day(at point: CGPoint) -> Int? {
        var best: (Int, CGFloat)?
        for (index, tile) in tiles.enumerated() {
            guard let tile else { continue }
            let dx = point.x - tile.midX, dy = point.y - tile.midY
            let distance = dx * dx + dy * dy
            if best == nil || distance < best!.1 { best = (index, distance) }
        }
        guard let best, best.1 <= pow(max(tile * 2.2, 26), 2) else { return nil }
        return best.0
    }
}
