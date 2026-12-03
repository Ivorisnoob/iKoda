import KodaCore
import SwiftUI

// The second half of the story: when the listening happened, the moments in it, and the record
// it all pressed.

// MARK: - Your hours

/// The day as a ring of twenty-four wedges, each as long as that hour's listening and in the
/// colour of the song heard most in it; the busiest two hours are marked round the outside and
/// their song's cover sits in the middle.
struct HoursCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(RecapSongColors.self) private var colors
    @Environment(\.recapCard) private var card

    private var hours: RecapHours { story.recap.hours }

    var body: some View {
        let heard = hours.heard
        let tints: [Color?] = story.hourSongs.map { song in song.flatMap { colors.color(id: $0.id) } }
        let band = hours.bandStart
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your hours").recapRise(shown)
            RecapHeadline("You listened most from \(RecapHoursDial.hourText(band)) to \(RecapHoursDial.hourText((band + 2) % 24)).", size: 30)
                .recapRise(shown, delay: 0.15)
            Spacer(minLength: 4)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    ring(t: t, size: proxy.size, heard: heard, tints: tints, band: band)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 340)
            .frame(maxWidth: .infinity)
            Spacer(minLength: 4)
            if let artist = hours.bandArtist {
                RecapLine("Mostly with \(artist)\(hours.bandSong.map { ", and \($0.title) more than anything" } ?? "").")
                    .recapRise(shown, delay: 1.8)
            }
        }
    }

    private func ring(t: Double, size: CGSize, heard: [Double], tints: [Color?], band: Int) -> some View {
        let side = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = side / 2
        let marked = RecapTime.ease(t, from: 1.8, over: 0.8)
        return ZStack {
            Canvas { context, _ in
                RecapDraw.hoursRing(&context, center: center, inner: radius * 0.36, span: radius * 0.44,
                                    heard: heard, colors: tints, t: t, start: 0.5)
                if marked > 0 {
                    let arc = RecapDraw.dialArc(center: center, radius: radius * 0.88, from: Double(band), to: Double(band) + 2 * marked)
                    context.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                let angle = RecapDraw.dialAngle(hours: Double(hour))
                Text(RecapHoursDial.hourText(hour))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize()
                    .position(x: center.x + radius * 0.98 * cos(angle.radians), y: center.y + radius * 0.98 * sin(angle.radians))
            }
            Color.clear
                .frame(width: radius * 0.58, height: radius * 0.58)
                .recapSlot(RecapSlot(artwork: hours.bandSong?.artwork ?? story.recap.topSongs.first?.song.artwork, roundness: 1))
                .position(center)
        }
    }
}

// MARK: - Your days

/// The period's days as calendars, each square in the colour of that day's song and as strong as
/// its listening. The cover stands over the biggest day, and a finger drawn across the days takes
/// it from one to the next, saying what each was.
struct CalendarCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(RecapSongColors.self) private var colors
    @Environment(\.recapCard) private var card

    private var recap: Recap { story.recap }
    /// The cover standing over a day.
    private static let pin: CGFloat = 50

    var body: some View {
        let days = recap.days
        let busiest = days.indices.max { days[$0].heard < days[$1].heard }
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your days").recapRise(shown)
            RecapHeadline("Music on \(recap.activeDays) of \(recap.elapsedDays.counted("day", "days")).", size: 30)
                .recapRise(shown, delay: 0.15)
            GeometryReader { proxy in
                let lift = Self.pin + 14
                let layout = RecapCalendarLayout(dates: days.map(\.date), width: proxy.size.width,
                                                 height: proxy.size.height - lift - 96, calendar: .current)
                TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                    let t = stage.seconds(at: timeline.date, on: card)
                    grid(layout, lift: lift, t: t, busiest: busiest, width: proxy.size.width)
                }
            }
        }
    }

    private func grid(_ layout: RecapCalendarLayout, lift: CGFloat, t: Double, busiest: Int?, width: CGFloat) -> some View {
        let days = recap.days
        let heard = days.map(\.heard)
        let most = max(heard.max() ?? 1, 1)
        let tints = days.map { colors.color($0.song, fallback: .white) }
        let scrubbed: Int? = {
            guard let point = stage.scrub, let area = stage.scrubArea else { return nil }
            return layout.day(at: CGPoint(x: point.x - area.minX, y: point.y - area.minY - lift))
        }()
        let chosen = scrubbed ?? busiest
        let step = 1.4 / Double(max(1, days.count))
        let pin = Self.pin
        let chosenTile = chosen.flatMap { layout.tiles[$0] }
        return VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for (index, tile) in layout.tiles.enumerated() {
                        guard let tile else { continue }
                        let grown = min(1.12, RecapTime.spring(t, from: 0.5 + Double(index) * step, response: 0.4, damping: 0.58))
                        guard grown > 0 else { continue }
                        let placed = tile.offsetBy(dx: 0, dy: lift)
                        let rect = placed.insetBy(dx: placed.width * (1 - grown) / 2, dy: placed.height * (1 - grown) / 2)
                        let fill: Color = heard[index] > 0
                            ? tints[index].opacity(0.35 + 0.65 * (heard[index] / most).squareRoot())
                            : .white.opacity(0.1)
                        context.fill(Path(roundedRect: rect, cornerRadius: rect.width * 0.26, style: .continuous), with: .color(fill))
                        if index == chosen {
                            let ring = rect.insetBy(dx: -2.5, dy: -2.5)
                            context.stroke(Path(roundedRect: ring, cornerRadius: ring.width * 0.3, style: .continuous),
                                           with: .color(.white), lineWidth: 2)
                        }
                    }
                }
                .frame(width: width, height: lift + layout.height)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(RecapSpace.story)) } action: { stage.scrubArea = $0 }
                ForEach(Array(layout.months.enumerated()), id: \.offset) { _, month in
                    Text(month.title)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize()
                        .offset(x: month.origin.x, y: lift + month.origin.y)
                }
                ForEach(Array(layout.weekdays.enumerated()), id: \.offset) { _, weekday in
                    Text(weekday.0)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize()
                        .position(x: weekday.1.x, y: lift + weekday.1.y)
                }
                if let chosen, let tile = chosenTile {
                    Color.clear
                        .frame(width: pin, height: pin)
                        .recapSlot(RecapSlot(artwork: days[chosen].song?.artwork, roundness: 0.25,
                                             follows: scrubbed != nil, isSmall: true, fade: scrubbed != nil ? 0 : 0.35))
                        .position(x: min(max(pin / 2, tile.midX), width - pin / 2), y: lift + tile.minY - pin / 2 - 8)
                }
            }
            .frame(width: width, height: lift + layout.height, alignment: .topLeading)
            .sensoryFeedback(.selection, trigger: scrubbed)
            if let chosen {
                caption(days[chosen], isBusiest: scrubbed == nil)
                    .recapRise(shown, delay: 1.4)
            }
        }
    }

    private func caption(_ day: RecapDay, isBusiest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            RecapMark(text: isBusiest ? "Your biggest day · touch and drag across the days" : "Day \(day.index + 1)")
            Text(day.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(.scaled(.title3).weight(.semibold))
                .lineLimit(1)
            Text(day.heard > 0
                 ? "\(day.heard.recapMinutes.counted("minute", "minutes"))\(day.song.map { ", mostly \($0.title)" } ?? "")"
                 : "No music that day")
                .font(.scaled(.subheadline))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
    }
}

// MARK: - Back again

/// A song left alone for weeks: its cover greyed where it was last heard, and the cover itself
/// flying back across the gap, the days counting up under it, to where it returned.
struct CameBackCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(RecapSongColors.self) private var colors
    @Environment(\.recapCard) private var card

    var body: some View {
        if let back = story.recap.cameBack {
            content(back)
        }
    }

    private func content(_ back: RecapReturn) -> some View {
        let tint = colors.color(back.song.song)
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Back again").recapRise(shown)
            Spacer(minLength: 6)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    flight(back, t: t, size: proxy.size, tint: tint)
                }
            }
            .frame(maxHeight: 280)
            HStack {
                RecapMark(text: back.lastBefore.formatted(.dateTime.day().month(.abbreviated)))
                Spacer()
                RecapMark(text: back.returned.formatted(.dateTime.day().month(.abbreviated)))
            }
            .recapRise(shown, delay: 0.4)
            Spacer(minLength: 6)
            RecapHeadline(Text("\(back.gapDays) days without \(Text(back.song.song.title).foregroundStyle(tint))."), size: 34)
                .lineLimit(3)
                .recapRise(shown, delay: 0.3)
            RecapLine("Then on \(back.returned.formatted(.dateTime.day().month(.wide))) it came back\(back.playsWithinWeek > 1 ? ", and you played it \(back.playsWithinWeek) times that week" : "").")
                .recapRise(shown, delay: 2.4)
        }
    }

    private func flight(_ back: RecapReturn, t: Double, size: CGSize, tint: Color) -> some View {
        let side = min(size.width * 0.38, size.height * 0.5)
        let low = size.height - side / 2
        let from = CGPoint(x: side / 2, y: low)
        let to = CGPoint(x: size.width - side / 2, y: low)
        // The control point that puts the top of the flight just under the card's top.
        let top = side / 2 + 6
        let control = CGPoint(x: size.width / 2, y: 2 * top - low)
        let flown = RecapTime.smooth(t, from: 0.9, over: 1.6)
        let flying = flown > 0 && flown < 1
        let at = Self.bezier(from, control, to, flown)
        var trail = Path()
        trail.move(to: from)
        trail.addQuadCurve(to: to, control: control)
        let drawn = trail.trimmedPath(from: 0, to: flown)
        let days = Int((Double(back.gapDays) * flown).rounded())
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                context.stroke(drawn, with: .color(tint.opacity(0.9)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [2, 9]))
            }
            ArtworkView(artwork: back.song.song.artwork, size: RecapStory.Size.ghost, cornerRadius: side * 0.08, fillsFrame: true)
                .frame(width: side, height: side)
                .grayscale(1)
                .opacity(0.4)
                .position(from)
                .recapRise(shown, delay: 0.2)
            VStack(spacing: 0) {
                Text(days, format: .number)
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                Text(days == 1 ? "day" : "days")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .fixedSize()
            .position(x: size.width / 2, y: low + side * 0.1)
            .opacity(flown > 0 ? 1 : 0)
            Color.clear
                .frame(width: side, height: side)
                .recapSlot(RecapSlot(artwork: back.song.song.artwork, roundness: 0.1,
                                     rotation: -10 * sin(flown * .pi), follows: flying, spins: flying))
                .position(at)
        }
    }

    private static func bezier(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ p: Double) -> CGPoint {
        let q = 1 - p
        return CGPoint(x: q * q * a.x + 2 * q * p * c.x + p * p * b.x,
                       y: q * q * a.y + 2 * q * p * c.y + p * p * b.y)
    }
}

// MARK: - The longest sitting

/// The longest stretch without a break as a tape of its songs, each as long as it was heard and
/// in its own colour, played through by a head with the cover riding on it.
struct SittingCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(RecapSongColors.self) private var colors
    @Environment(\.recapCard) private var card

    private static let pin: CGFloat = 52
    private static let start = 0.7
    private static let run = 5.0

    var body: some View {
        if let session = story.recap.longSitting {
            content(session)
        }
    }

    private func content(_ session: RecapSession) -> some View {
        let plays = story.sitting
        let lengths = plays.map { max(30, $0.heard ?? $0.song.duration ?? 180) }
        let end = plays.last.map { $0.date.addingTimeInterval($0.heard ?? $0.song.duration ?? 180) }
            ?? session.started.addingTimeInterval(session.heard)
        let tints = plays.map { colors.color($0.song, fallback: .white.opacity(0.85)) }
        let time = Date.FormatStyle.dateTime.hour().minute()
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your longest session").recapRise(shown)
            Text("\(session.started.formatted(time)) – \(end.formatted(time))")
                .font(.scaledSystem(size: 46, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .recapRise(shown, delay: 0.1)
            RecapLine(session.started.formatted(.dateTime.weekday(.wide).day().month(.wide).year()), quiet: true)
                .recapRise(shown, delay: 0.2)
            Spacer(minLength: 8)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    tape(plays, lengths: lengths, tints: tints, start: session.started, end: end, t: t, width: proxy.size.width)
                }
            }
            .frame(height: Self.pin + 12 + 44 + 30 + 46)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RecapCount(value: session.heard.recapMinutes, shown: shown, delay: 0.5)
                    .font(.scaledSystem(size: 56, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                Text("minutes")
                    .font(.scaledSystem(size: 26, weight: .bold, design: .serif))
            }
            .recapRise(shown, delay: 0.4)
            RecapLine("\(session.plays) songs without a break.")
                .recapRise(shown, delay: 0.6)
        }
    }

    private func tape(_ plays: [PlayEvent], lengths: [TimeInterval], tints: [Color], start: Date, end: Date, t: Double, width: CGFloat) -> some View {
        let total = max(1, lengths.reduce(0, +))
        let progress = RecapTime.linear(t, from: Self.start, over: Self.run)
        let riding = progress > 0 && progress < 1
        let head = width * CGFloat(progress)
        // Which song the head is in.
        var reached = 0.0
        var current = 0
        for (index, length) in lengths.enumerated() {
            if reached + length >= progress * total { current = index; break }
            reached += length
            current = index
        }
        let pin = Self.pin
        let tapeTop = pin + 12
        let tapeHeight: CGFloat = 44
        let gap: CGFloat = lengths.count > 60 ? 0 : 1.5
        let clock = start.addingTimeInterval(end.timeIntervalSince(start) * progress)
        let song = plays.indices.contains(current) ? plays[current].song : nil
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let shape = Path(roundedRect: CGRect(x: 0, y: tapeTop, width: width, height: tapeHeight), cornerRadius: 10, style: .continuous)
                context.clip(to: shape)
                context.fill(shape, with: .color(.white.opacity(0.1)))
                var x: CGFloat = 0
                for (index, length) in lengths.enumerated() {
                    let span = width * CGFloat(length / total)
                    let segment = CGRect(x: x, y: tapeTop, width: max(0.5, span - gap), height: tapeHeight)
                    if x < head {
                        let lit = CGRect(x: segment.minX, y: segment.minY, width: min(segment.width, head - x), height: segment.height)
                        context.fill(Path(lit), with: .color(tints[index]))
                    }
                    x += span
                }
            }
            .frame(width: width, height: tapeTop + tapeHeight)
            // The head.
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: tapeHeight + 16)
                .position(x: head, y: tapeTop + tapeHeight / 2)
                .opacity(progress > 0 ? 1 : 0)
            Text(clock.formatted(.dateTime.hour().minute()))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize()
                .position(x: min(max(30, head), width - 30), y: tapeTop + tapeHeight + 18)
                .opacity(progress > 0 ? 1 : 0)
            Color.clear
                .frame(width: pin, height: pin)
                .recapSlot(RecapSlot(artwork: song?.artwork, roundness: 1, follows: riding, isSmall: true, fade: riding ? 0 : 0.35))
                .position(x: min(max(pin / 2, head), width - pin / 2), y: pin / 2)
            if let song {
                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title)
                        .font(.scaled(.headline))
                        .lineLimit(1)
                    Text("\(song.artistLine) · \(current + 1) of \(plays.count)")
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                .frame(width: width, alignment: .leading)
                .offset(y: tapeTop + tapeHeight + 34)
                .opacity(progress > 0 ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: progress > 0)
            }
        }
    }
}

// MARK: - New to you

/// An artist found in the period: their face large, their name as a statement.
struct NewArtistCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        if let found = story.recap.newArtist {
            content(found)
        }
    }

    private func content(_ found: RecapNewArtist) -> some View {
        let face = story.newArtistEntry.flatMap { app.recap.photo(of: $0) } ?? found.song.artwork
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "New to you").recapRise(shown)
            Spacer(minLength: 6)
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 240, maxHeight: 240)
                .recapSlot(RecapSlot(artwork: face, roundness: 1))
                .frame(maxWidth: .infinity)
            Spacer(minLength: 6)
            RecapMark(text: "First played \(found.firstPlayed.formatted(.dateTime.day().month(.abbreviated))) · \(found.firstPlayed.formatted(.dateTime.hour().minute()))")
                .recapRise(shown, delay: 0.3)
            Text("\(found.name).")
                .font(.scaledSystem(size: 58, weight: .bold, design: .serif))
                .lineLimit(2)
                .minimumScaleFactor(0.4)
                .recapRise(shown, delay: 0.4)
            RecapLine("Since then they've been back on \(found.days.counted("day", "days")), \(found.song.title) most of all.")
                .recapRise(shown, delay: 0.8)
        }
    }
}

// MARK: - The small hours

/// A play at an hour hardly ever listened at: a clock face, the hour hand's sweep drawn to the
/// minute, and the song that was on in the middle of it.
struct OddHourCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(RecapSongColors.self) private var colors
    @Environment(\.recapCard) private var card

    var body: some View {
        if let play = story.recap.oddHour {
            content(play)
        }
    }

    private func content(_ play: PlayEvent) -> some View {
        let tint = colors.color(play.song)
        let parts = Calendar.current.dateComponents([.hour, .minute], from: play.date)
        let hours = Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "In the small hours").recapRise(shown)
            Spacer(minLength: 6)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                let swept = RecapTime.ease(t, from: 0.6, over: 1.8)
                GeometryReader { proxy in
                    let side = min(proxy.size.width, proxy.size.height)
                    ZStack {
                        Canvas { context, size in
                            RecapDraw.clockFace(&context, size: size, hours: hours, color: tint, progress: swept)
                        }
                        Color.clear
                            .frame(width: side * 0.56, height: side * 0.56)
                            .recapSlot(RecapSlot(artwork: play.song.artwork, roundness: 1))
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 270)
            .frame(maxWidth: .infinity)
            Spacer(minLength: 6)
            Text("At \(play.date.formatted(.dateTime.hour().minute())),")
                .font(.scaledSystem(size: 50, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .recapRise(shown, delay: 0.3)
            RecapHeadline(Text("\(Text(play.song.title).foregroundStyle(tint)), by \(play.song.artistLine)."), size: 32)
                .lineLimit(3)
                .recapRise(shown, delay: 0.5)
            RecapLine("\(play.date.formatted(.dateTime.weekday(.wide).day().month(.wide))). An hour you hardly ever listen at.", quiet: true)
                .recapRise(shown, delay: 0.9)
        }
    }
}

// MARK: - Milestones

/// What the period passed, stamped on one after another.
struct MilestonesCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card

    var body: some View {
        let milestones = Array(story.recap.milestones.suffix(5))
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Milestones").recapRise(shown)
            RecapHeadline("Along the way.", size: 36).recapRise(shown, delay: 0.1)
            Spacer(minLength: 10)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                let stamped = milestones.indices.filter { t >= 0.8 + Double($0) * 0.65 }.count
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(milestones.enumerated()), id: \.element.id) { index, milestone in
                        RecapStamp(milestone: milestone, stamped: index < stamped, tilt: index.isMultiple(of: 2) ? -4 : 3)
                    }
                }
                .sensoryFeedback(.impact(weight: .light, intensity: 0.8), trigger: stamped)
            }
            Spacer(minLength: 10)
        }
    }
}

/// One milestone, pressed onto the card: it lands from a little larger, as a stamp comes down.
private struct RecapStamp: View {
    let milestone: RecapMilestone
    let stamped: Bool
    let tilt: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            badge
                .rotationEffect(.degrees(tilt))
            VStack(alignment: .leading, spacing: 3) {
                Text(milestone.text)
                    .font(.scaled(.title3).weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                RecapMark(text: milestone.reached.formatted(.dateTime.day().month(.abbreviated).year()))
            }
        }
        .scaleEffect(stamped || reduceMotion ? 1 : 1.4, anchor: .leading)
        .opacity(stamped ? 1 : 0)
        .animation(reduceMotion ? .easeOut(duration: 0.25) : .spring(duration: 0.3, bounce: 0.35), value: stamped)
    }

    @ViewBuilder
    private var badge: some View {
        let side = RecapStory.Size.badge
        if let artwork = milestone.song?.artwork {
            ArtworkView(artwork: artwork, size: side, cornerRadius: 9)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.7), lineWidth: 1.5))
        } else {
            Image(systemName: milestone.symbol)
                .font(.scaled(.title3).weight(.semibold))
                .frame(width: side, height: side)
                .background(.white.opacity(0.14), in: .circle)
                .overlay(Circle().strokeBorder(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])))
        }
    }
}

// MARK: - The pressing

/// The whole period pressed into one record, as Koda for Android presses it: a ring for every
/// day, every play an arc in its song's colour at the time it was played, cut in the order they
/// happened while the record turns. The travelling cover becomes its label.
struct PressingCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(RecapSongColors.self) private var colors
    @Environment(\.recapCard) private var card

    private var recap: Recap { story.recap }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your record").recapRise(shown)
            RecapHeadline("\(recap.plays.counted("play", "plays")), pressed into one record.", size: 30)
                .recapRise(shown, delay: 0.1)
            Spacer(minLength: 6)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                let cut = RecapTime.ease(t, from: 0.8, over: 4.6)
                let turn = stage.isStill ? 0 : (t * 18).truncatingRemainder(dividingBy: 360)
                GeometryReader { proxy in
                    let side = min(proxy.size.width, proxy.size.height)
                    ZStack {
                        RecapPressedDisc(grooves: story.grooves, days: story.pressingDays, colors: colors.colors,
                                         catalog: story.catalog, cut: cut)
                            .equatable()
                            .rotationEffect(.degrees(turn))
                        Canvas { context, size in
                            RecapDraw.sheen(&context, size: size)
                        }
                        Color.clear
                            .frame(width: side * RecapDraw.labelShare, height: side * RecapDraw.labelShare)
                            .recapSlot(RecapSlot(artwork: recap.topSongs.first?.song.artwork, roundness: 1,
                                                 rotation: turn, spins: true, isLabel: true))
                    }
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 14)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("A record of \(recap.plays.counted("play", "plays")) over \(story.pressingDays.counted("day", "days"))")
            Spacer(minLength: 6)
            RecapMark(text: "Koda · \(story.catalog)")
                .recapRise(shown, delay: 0.5)
            Text("A ring for each day, the first nearest the label. Each arc is a play, where the clock was when it started, midnight at the top.")
                .font(.scaled(.footnote))
                .foregroundStyle(.white.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
                .recapRise(shown, delay: 0.7)
        }
    }
}

/// The record, drawn only when what's cut into it changes: it turns as a whole, so a frame that
/// only turns it costs nothing.
struct RecapPressedDisc: View, Equatable {
    let grooves: [RecapGroove]
    let days: Int
    let colors: [String: Color]
    let catalog: String
    let cut: Double

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.catalog == rhs.catalog && lhs.cut == rhs.cut && lhs.days == rhs.days && lhs.colors.count == rhs.colors.count
    }

    var body: some View {
        let grooves = grooves, days = days, colors = colors, cut = cut
        Canvas { context, size in
            RecapDraw.pressing(&context, size: size, grooves: grooves, days: days, colors: colors, cut: cut)
        }
    }
}

// MARK: - The end

/// The recap at a glance, the travelling cover come to rest as the top song's picture, and the
/// record's catalogue number at the foot.
struct ClosingCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let recap = story.recap
        VStack(alignment: .leading, spacing: 18) {
            RecapEyebrow(text: recap.period.storyTitle).recapRise(shown)
            Spacer(minLength: 0)
            RecapSummaryGrid(recap: recap, artistPhoto: recap.topArtists.first.flatMap { app.recap.photo(of: $0) }, holdsCover: true)
                .recapRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            RecapMark(text: "Koda · \(story.catalog)")
                .recapRise(shown, delay: 0.5)
            // Room for the share and play buttons, which the story lays over the card.
            Color.clear.frame(height: 60)
        }
    }
}
