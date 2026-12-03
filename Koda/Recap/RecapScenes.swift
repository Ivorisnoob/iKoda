import KodaCore
import SwiftUI

// The first half of the story: the period, its time, its songs and its artists. Each card lays
// out where the travelling cover goes (`recapSlot`) and draws the rest from its own clock.

// MARK: - The door

/// The period's covers take turns in the window, faster and then slower, like records flicked
/// through in a crate, until it lands on the top song's; under it the period, and what it held.
struct OpeningCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card

    private var recap: Recap { story.recap }
    private static let gaps: [Double] = [0.13, 0.15, 0.19, 0.25, 0.34, 0.46]

    var body: some View {
        let covers = RecapStory.openingCovers(recap)
        // The top song's comes last, so the flicking ends on it.
        let sequence = covers.count > 1 ? Array(covers.dropFirst()) + [covers[0]] : covers
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RecapEyebrow(text: "Koda Recap")
                if recap.period.inProgress {
                    Text("So Far")
                        .font(.scaled(.caption).weight(.semibold))
                        .textCase(.uppercase)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.2), in: .capsule)
                }
            }
            .recapRise(shown)
            Spacer(minLength: 8)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                let index = Self.showing(at: t, count: sequence.count)
                let landed = index >= sequence.count - 1
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 250, maxHeight: 250)
                    .recapSlot(RecapSlot(artwork: sequence.isEmpty ? nil : sequence[index],
                                         rotation: landed ? 0 : (index.isMultiple(of: 2) ? 4 : -5),
                                         fade: landed ? 0.3 : 0.08))
                    .sensoryFeedback(.impact(weight: .medium, intensity: 0.8), trigger: landed)
                    .frame(maxWidth: .infinity)
            }
            Spacer(minLength: 8)
            RecapHeadline(recap.period.title, size: 64)
                .lineLimit(1)
                .recapRise(shown, delay: 0.5)
            RecapLine(recap.period.caption(historyStarts: recap.historyStarts), quiet: true)
                .recapRise(shown, delay: 0.6)
            HStack(alignment: .top, spacing: 24) {
                figure(recap.plays, recap.plays == 1 ? "play" : "plays", delay: 0.8)
                figure(recap.songCount, recap.songCount == 1 ? "song" : "songs", delay: 0.9)
                figure(recap.activeDays, recap.activeDays == 1 ? "day" : "days", delay: 1.0)
            }
            .padding(.top, 10)
        }
    }

    private func figure(_ value: Int, _ label: String, delay: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RecapCount(value: value, shown: shown, delay: delay + 0.1)
                .font(.scaledSystem(size: 30, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.scaled(.subheadline).weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
        }
        .recapRise(shown, delay: delay)
    }

    /// Which cover is in the window at `t`: one after another, each a little longer.
    private static func showing(at t: Double, count: Int) -> Int {
        guard count > 1 else { return 0 }
        var next = 0.35
        var index = 0
        while index < count - 1, t >= next {
            next += gaps[min(index, gaps.count - 1)]
            index += 1
        }
        return index
    }
}

// MARK: - Minutes

/// The time listened, then every day of the period drawn as a waveform in its songs' colours,
/// with the cover riding the drawing head through the days' songs and coming to rest over the
/// biggest day.
struct MinutesCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card
    @Environment(RecapSongColors.self) private var colors

    private var recap: Recap { story.recap }

    var body: some View {
        let minutes = recap.heard.recapMinutes
        let days = recap.days
        let heard = days.map(\.heard)
        let tints = days.map { colors.color($0.song, fallback: .white.opacity(0.85)) }
        let busiest = days.indices.max { days[$0].heard < days[$1].heard }
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "You listened for").recapRise(shown)
            RecapCount(value: minutes, shown: shown)
                .font(.scaledSystem(size: 88, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .recapRise(shown, delay: 0.1)
            RecapHeadline(minutes == 1 ? "minute" : "minutes", size: 34).recapRise(shown, delay: 0.25)
            Spacer(minLength: 6)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    wave(t: t, size: proxy.size, heard: heard, tints: tints, busiest: busiest)
                }
            }
            .frame(minHeight: 130, maxHeight: 190)
            if let first = days.first?.date, let last = days.last?.date {
                HStack {
                    RecapMark(text: first.formatted(.dateTime.day().month(.abbreviated)))
                    Spacer()
                    RecapMark(text: last.formatted(.dateTime.day().month(.abbreviated)))
                }
                .recapRise(shown, delay: 0.4)
            }
            Spacer(minLength: 6)
            if let busiest, days[busiest].heard > 0 {
                RecapLine(Text("Your biggest day was \(Text(days[busiest].date.formatted(.dateTime.weekday(.wide).day().month(.wide))).foregroundStyle(.white)), with \(days[busiest].heard.recapMinutes.counted("minute", "minutes")) of music."), quiet: true)
                    .recapRise(shown, delay: RecapRide.start + RecapRide.duration + 0.3)
            }
            RecapLine(daysLine).recapRise(shown, delay: 0.9)
            if recap.measuredShare < 0.5 {
                Text("Plays from before Koda measured listening are counted at the song's length.")
                    .font(.scaled(.footnote))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                    .recapRise(shown, delay: 1.2)
            }
        }
    }

    private func wave(t: Double, size: CGSize, heard: [Double], tints: [Color], busiest: Int?) -> some View {
        let days = recap.days
        let progress = RecapTime.linear(t, from: RecapRide.start, over: RecapRide.duration)
        let riding = t >= RecapRide.start && progress < 1
        let landed = progress >= 1
        let cover: CGFloat = 46
        let waveTop = cover + 14
        let waveHeight = max(1, size.height - waveTop)
        let pitch = size.width / CGFloat(max(1, days.count))
        // Where the head is, then the biggest day once the days are drawn.
        let x: CGFloat = {
            if landed, let busiest { return pitch * (CGFloat(busiest) + 0.5) }
            return size.width * CGFloat(progress)
        }()
        let coverX = min(max(cover / 2, x), size.width - cover / 2)
        let day: Int? = {
            if landed { return busiest }
            let steps = RecapStory.ridingDays(days.count)
            guard !steps.isEmpty else { return nil }
            let step = min(steps.count - 1, Int(progress * Double(steps.count)))
            return steps[step]
        }()
        let song = day.flatMap { RecapStory.song(near: $0, in: days) }
        return ZStack(alignment: .topLeading) {
            Canvas { context, canvasSize in
                RecapDraw.waveform(&context, size: canvasSize, heard: heard, colors: tints, progress: progress)
            }
            .frame(width: size.width, height: waveHeight)
            .offset(y: waveTop)
            // The needle from the cover down through the days.
            Rectangle()
                .fill(.white.opacity(t >= RecapRide.start ? 0.75 : 0))
                .frame(width: 1.5, height: waveHeight + 8)
                .position(x: x, y: waveTop - 4 + (waveHeight + 8) / 2)
                .animation(riding ? nil : .spring(duration: 0.7, bounce: 0.22), value: x)
            Color.clear
                .frame(width: cover, height: cover)
                .recapSlot(RecapSlot(artwork: song?.artwork, roundness: 1, follows: riding, isSmall: true, fade: riding ? 0 : 0.35))
                .position(x: coverX, y: cover / 2)
        }
    }

    private var daysLine: String {
        let hours = recap.heard / 3600
        let lead = hours >= 2 ? "That's \(Int(hours.rounded())) hours" : "That's \(recap.plays.counted("song", "songs"))"
        var line = "\(lead), on \(recap.activeDays) of \(recap.elapsedDays.counted("day", "days"))."
        if recap.longestStreak >= 3 { line += " Your longest run was \(recap.longestStreak) days in a row." }
        return line
    }
}

// MARK: - Your song

/// The top song large, how many days it was played, and a tick for every day of the period, lit
/// in the song's own colour on the days it was.
struct TopSongCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card
    @Environment(RecapSongColors.self) private var colors

    private var recap: Recap { story.recap }

    var body: some View {
        if let entry = recap.topSongs.first {
            content(entry)
        }
    }

    private func content(_ entry: RecapSong) -> some View {
        let tint = colors.color(entry.song)
        let count = max(1, recap.elapsedDays)
        let lit = Set(entry.dayIndexes)
        let last = Calendar.current.date(byAdding: .day, value: count - 1, to: recap.period.start) ?? recap.period.start
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your top song").recapRise(shown)
            Spacer(minLength: 6)
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 260, maxHeight: 260)
                .recapSlot(RecapSlot(artwork: entry.song.artwork))
                .frame(maxWidth: .infinity)
            Spacer(minLength: 6)
            RecapHeadline(entry.song.title, size: 36).lineLimit(2).recapRise(shown, delay: 0.3)
            RecapLine(entry.song.artistLine, quiet: true).lineLimit(1).recapRise(shown, delay: 0.4)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("On")
                    .font(.scaledSystem(size: 26, weight: .bold, design: .serif))
                RecapCount(value: entry.days, shown: shown, delay: 0.7)
                    .font(.scaledSystem(size: 40, weight: .heavy, design: .rounded))
                    .foregroundStyle(tint)
                Text("\(entry.days == 1 ? "day" : "days") of \(count)")
                    .font(.scaledSystem(size: 26, weight: .bold, design: .serif))
            }
            .padding(.top, 4)
            .recapRise(shown, delay: 0.55)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                Canvas { context, size in
                    RecapDraw.dayTicks(&context, size: size, count: count, lit: lit, color: tint, t: t, start: 0.9)
                }
            }
            .frame(height: 38)
            HStack {
                RecapMark(text: recap.period.start.formatted(.dateTime.day().month(.abbreviated)))
                Spacer()
                RecapMark(text: last.formatted(.dateTime.day().month(.abbreviated)))
            }
            .recapRise(shown, delay: 1.2)
            RecapLine("\(entry.plays.counted("play", "plays")), \(entry.heard.recapMinutes.counted("minute", "minutes")) in all.", quiet: true)
                .recapRise(shown, delay: 1.4)
        }
    }
}

// MARK: - The chart

/// The top five, each with a bar as long as its plays in its own colour; the top song's cover
/// drops from the card before into the first row.
struct ChartCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card
    @Environment(RecapSongColors.self) private var colors

    private var recap: Recap { story.recap }

    var body: some View {
        let songs = Array(recap.topSongs.prefix(5))
        let most = max(songs.map(\.plays).max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your top songs").recapRise(shown)
            RecapHeadline("The ones you kept coming back to.", size: 30).recapRise(shown, delay: 0.1)
            Spacer(minLength: 10)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, entry in
                        row(index, entry, most: most, t: t)
                    }
                }
            }
            Spacer(minLength: 10)
        }
    }

    private func row(_ index: Int, _ entry: RecapSong, most: Int, t: Double) -> some View {
        let tint = colors.color(entry.song)
        let grown = RecapTime.ease(t, from: 0.8 + Double(index) * 0.16, over: 0.9)
        let delay = 0.2 + Double(index) * 0.1
        return HStack(alignment: .center, spacing: 12) {
            Text("\(index + 1)")
                .font(.scaledSystem(size: 30, weight: .bold, design: .serif))
                .monospacedDigit()
                .frame(width: 24, alignment: .leading)
                .recapRise(shown, delay: delay)
            Group {
                if index == 0 {
                    Color.clear.recapSlot(RecapSlot(artwork: entry.song.artwork, roundness: 0.08))
                } else {
                    ArtworkView(artwork: entry.song.artwork, size: RecapStory.Size.row, cornerRadius: 7)
                        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                        .recapRise(shown, delay: delay)
                }
            }
            .frame(width: RecapStory.Size.row, height: RecapStory.Size.row)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.song.title)
                    .font(.scaled(.headline))
                    .lineLimit(1)
                Text(entry.song.artistLine)
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                GeometryReader { proxy in
                    let full = max(0, proxy.size.width - 44) * CGFloat(Double(entry.plays) / Double(most))
                    HStack(spacing: 6) {
                        Capsule()
                            .fill(tint)
                            .frame(width: max(5, full * CGFloat(grown)), height: 5)
                        Text("\(entry.plays)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.7))
                            .opacity(grown)
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 12)
            }
            .recapRise(shown, delay: delay)
        }
    }
}

// MARK: - The overtake

nonisolated enum RecapRaceTiming {
    /// The race starts once the cover has landed on the lines' start.
    static let start = 1.1
    static let length = 3.8
}

/// Two songs' plays as they added up, day by day: the leader's cover rides the head of its
/// line, the one it passed rides its own, smaller, and the day the lead changed is marked.
struct RaceCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card
    @Environment(RecapSongColors.self) private var colors

    private var recap: Recap { story.recap }

    var body: some View {
        if let race = recap.race {
            content(race)
        }
    }

    private func content(_ race: RecapRace) -> some View {
        let tint = colors.color(race.leader.song)
        let date = Calendar.current.date(byAdding: .day, value: race.day, to: recap.period.start) ?? recap.period.start
        let days = race.leaderSoFar.count
        let last = Calendar.current.date(byAdding: .day, value: max(0, days - 1), to: recap.period.start) ?? recap.period.start
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "The overtake").recapRise(shown)
            RecapHeadline(Text("\(Text(race.leader.song.title).foregroundStyle(tint)) took the lead on \(date.formatted(.dateTime.day().month(.wide))).") , size: 30)
                .lineLimit(3)
                .recapRise(shown, delay: 0.15)
            RecapLine("It passed \(race.passed.song.title), which had led until then, and never gave it back.", quiet: true)
                .recapRise(shown, delay: 0.3)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    track(race, t: t, size: proxy.size, tint: tint, date: date)
                }
            }
            .frame(maxHeight: .infinity)
            .padding(.top, 8)
            HStack {
                RecapMark(text: recap.period.start.formatted(.dateTime.day().month(.abbreviated)))
                Spacer()
                RecapMark(text: last.formatted(.dateTime.day().month(.abbreviated)))
            }
            .recapRise(shown, delay: 0.5)
        }
    }

    private func track(_ race: RecapRace, t: Double, size: CGSize, tint: Color, date: Date) -> some View {
        let days = race.leaderSoFar.count
        let most = max(race.leaderSoFar.last ?? 1, race.passedSoFar.last ?? 1, 1)
        let head: CGFloat = 56
        let rect = CGRect(x: head / 2, y: head / 2 + 22, width: max(1, size.width - head * 2.2), height: max(1, size.height - head - 34))
        let day = RecapTime.ease(t, from: RecapRaceTiming.start, over: RecapRaceTiming.length) * Double(max(0, days - 1))
        let leader = RecapDraw.point(race.leaderSoFar, at: day, days: days, most: most, in: rect)
        let passed = RecapDraw.point(race.passedSoFar, at: day, days: days, most: most, in: rect)
        let cross = RecapDraw.point(race.leaderSoFar, at: Double(race.day), days: days, most: most, in: rect)
        let crossed = day >= Double(race.day)
        let running = t >= RecapRaceTiming.start
        let leaderSeries = race.leaderSoFar, passedSeries = race.passedSoFar, overtake = race.day
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                var base = Path()
                base.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                base.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                context.stroke(base, with: .color(.white.opacity(0.2)), lineWidth: 1)
                if day >= Double(overtake) {
                    var rule = Path()
                    rule.move(to: CGPoint(x: cross.x, y: rect.maxY))
                    rule.addLine(to: CGPoint(x: cross.x, y: rect.minY - 6))
                    context.stroke(rule, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 5]))
                }
                let style = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
                context.stroke(RecapDraw.line(passedSeries, to: day, days: days, most: most, in: rect),
                               with: .color(.white.opacity(0.45)), style: style)
                context.stroke(RecapDraw.line(leaderSeries, to: day, days: days, most: most, in: rect),
                               with: .color(tint), style: style)
            }
            Text(date.formatted(.dateTime.day().month(.abbreviated)))
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.8))
                .fixedSize()
                .position(x: cross.x, y: rect.minY - 16)
                .opacity(crossed ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: crossed)
            ArtworkView(artwork: race.passed.song.artwork, size: RecapStory.Size.passed, circle: true)
                .opacity(running ? 0.9 : 0)
                .position(passed)
            plays(passedSeries, at: day)
                .opacity(running ? 0.7 : 0)
                .position(x: passed.x + RecapStory.Size.passed / 2 + 16, y: passed.y)
            Color.clear
                .frame(width: head, height: head)
                .recapSlot(RecapSlot(artwork: race.leader.song.artwork, roundness: 1, follows: running))
                .position(leader)
            plays(leaderSeries, at: day)
                .opacity(running ? 1 : 0)
                .position(x: leader.x + head / 2 + 18, y: leader.y)
        }
    }

    private func plays(_ series: [Int], at day: Double) -> some View {
        Text("\(Int(RecapDraw.value(series, at: day).rounded()))")
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .monospacedDigit()
            .fixedSize()
    }
}

// MARK: - Your artist

/// The top artist's face (Apple's moving portrait when there is one), their name set a word to a
/// line as large as it fits, and their part of the listening.
struct RecapArtistCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(AppModel.self) private var app
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card

    private var recap: Recap { story.recap }

    var body: some View {
        if let artist = recap.topArtists.first {
            content(artist)
        }
    }

    private func content(_ artist: RecapArtist) -> some View {
        let words = artist.name.split(separator: " ").map(String.init)
        let lines = words.count <= 3 ? words : Array(words.prefix(2)) + [words.dropFirst(2).joined(separator: " ")]
        return VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your top artist").recapRise(shown)
            Spacer(minLength: 6)
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 230, maxHeight: 230)
                .recapSlot(Self.face(artist, apple: stage.topApple, photo: app.recap.photo(of: artist)))
                .frame(maxWidth: .infinity)
            Spacer(minLength: 6)
            VStack(alignment: .leading, spacing: -4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, word in
                    Text(word)
                        .font(.scaledSystem(size: 58, weight: .bold, design: .serif))
                        .lineLimit(1)
                        .minimumScaleFactor(0.35)
                        .recapRise(shown, delay: 0.35 + Double(index) * 0.12)
                }
            }
            RecapLine(shareLine(artist)).recapRise(shown, delay: 0.8)
            RecapLine("\(artist.songs.counted("song", "songs")) · \(artist.days.counted("day", "days")) · \(artist.plays.counted("play", "plays"))", quiet: true)
                .recapRise(shown, delay: 0.9)
            Label(partLine(artist), systemImage: artist.dayPart.symbol)
                .font(.scaled(.subheadline).weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 4)
                .recapRise(shown, delay: 1.1)
        }
    }

    /// The artist's face wherever the story shows it: Apple's portrait, moving, when it has one.
    static func face(_ artist: RecapArtist, apple: AppleArtist?, photo: Artwork?) -> RecapSlot {
        RecapSlot(artwork: apple?.still(.square, pixels: RecapStory.Size.appleStill) ?? photo,
                  roundness: 1, motion: apple?.motion)
    }

    private func shareLine(_ artist: RecapArtist) -> String {
        let share = recap.topArtistShare
        switch share {
        case 0.45..<0.55: return "Half of everything you played."
        case 0.3..<0.37: return "A third of everything you played."
        case 0.22..<0.3: return "A quarter of everything you played."
        case 0.17..<0.22: return "A fifth of everything you played."
        default:
            let percent = Int((share * 100).rounded())
            return percent >= 2 ? "\(percent)% of everything you played." : "\(artist.heard.recapMinutes.counted("minute", "minutes")) of them."
        }
    }

    private func partLine(_ artist: RecapArtist) -> String {
        var line = "Mostly \(artist.dayPart.phrase)"
        if artist.everyWeek, recap.elapsedDays >= 14 { line += ", every week" }
        return line
    }
}

// MARK: - Your regulars

/// The top five artists down the card in a zig-zag, each face as large as their listening.
struct RegularsCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(AppModel.self) private var app
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card

    private var recap: Recap { story.recap }

    var body: some View {
        let artists = Array(recap.topArtists.prefix(5))
        let most = max(artists.first?.heard ?? 1, 1)
        let plays = artists.reduce(0) { $0 + $1.plays }
        let share = recap.plays > 0 ? Int((Double(plays) / Double(recap.plays) * 100).rounded()) : 0
        VStack(alignment: .leading, spacing: 6) {
            RecapEyebrow(text: "Your regulars").recapRise(shown)
            RecapHeadline("\(artists.count) artists, \(share)% of all you played.", size: 30).recapRise(shown, delay: 0.1)
            GeometryReader { proxy in
                let rowHeight = proxy.size.height / CGFloat(max(1, artists.count))
                let largest = min(rowHeight * 1.08, proxy.size.width * 0.36)
                VStack(spacing: 0) {
                    ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                        let side = largest * CGFloat(0.58 + 0.42 * (artist.heard / most).squareRoot())
                        row(index, artist, side: side)
                            .frame(height: rowHeight)
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private func row(_ index: Int, _ artist: RecapArtist, side: CGFloat) -> some View {
        let leading = index.isMultiple(of: 2)
        let delay = 0.3 + Double(index) * 0.14
        let names = VStack(alignment: leading ? .leading : .trailing, spacing: 2) {
            Text("\(index + 1)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
            Text(artist.name)
                .font(.scaledSystem(size: 24, weight: .bold, design: .serif))
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .multilineTextAlignment(leading ? .leading : .trailing)
            Text(artist.heard.recapMinutes.counted("minute", "minutes"))
                .font(.scaled(.subheadline))
                .foregroundStyle(.white.opacity(0.7))
        }
        .recapRise(shown, delay: delay)
        return HStack(spacing: 14) {
            if leading {
                face(index, artist, side: side, delay: delay)
                names
            } else {
                names
                face(index, artist, side: side, delay: delay)
            }
        }
        .frame(maxWidth: .infinity, alignment: leading ? .leading : .trailing)
    }

    @ViewBuilder
    private func face(_ index: Int, _ artist: RecapArtist, side: CGFloat, delay: Double) -> some View {
        if index == 0 {
            Color.clear
                .frame(width: side, height: side)
                .recapSlot(RecapArtistCard.face(artist, apple: stage.topApple, photo: app.recap.photo(of: artist)))
        } else {
            ArtworkView(artwork: app.recap.photo(of: artist), size: RecapStory.Size.regular, circle: true, fillsFrame: true)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                .recapRise(shown, delay: delay)
        }
    }
}

// MARK: - Your day, by artist

extension DayPart {
    /// "Mornings", "Nights": what the ridges' sentence starts with.
    var plural: String {
        switch self {
        case .morning: "Mornings"
        case .afternoon: "Afternoons"
        case .evening: "Evenings"
        case .night: "Nights"
        }
    }
}

/// Each top artist's day as a ridge, stacked like a ridgeline plot, so whose time was which
/// reads at a glance: nights were one artist, afternoons another. Koda has no genres to tell;
/// this says what was done rather than putting a label on it.
struct RidgeCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(AppModel.self) private var app
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card
    @Environment(RecapSongColors.self) private var colors

    var body: some View {
        let artists = story.ridgeArtists
        let ridges = artists.map(\.ridge)
        let tints = artists.map { colors.color($0.topSongs.first) }
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your day, by artist").recapRise(shown)
            RecapHeadline(sentence(artists, tints), size: 30)
                .lineLimit(4)
                .recapRise(shown, delay: 0.15)
            Spacer(minLength: 8)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    plot(artists, ridges: ridges, tints: tints, t: t, size: proxy.size)
                }
            }
            .frame(maxHeight: 380)
        }
    }

    private func plot(_ artists: [RecapArtist], ridges: [[Double]], tints: [Color], t: Double, size: CGSize) -> some View {
        let gutter: CGFloat = 96
        let axis: CGFloat = 22
        let area = CGRect(x: gutter, y: 0, width: max(1, size.width - gutter), height: max(1, size.height - axis))
        let count = artists.count
        let pitch = area.height / (CGFloat(count) + 0.7)
        let ridgeHeight = pitch * 1.7
        let sweep = RecapTime.ease(t, from: 0.7, over: 2.4)
        let reveal = area.minX + area.width * CGFloat(sweep)
        let baselines = (0..<count).map { area.minY + ridgeHeight + pitch * CGFloat($0) }
        return ZStack(alignment: .topLeading) {
            Canvas { context, canvasSize in
                context.clip(to: Path(CGRect(x: 0, y: 0, width: reveal, height: canvasSize.height)))
                for index in 0..<count {
                    let rect = CGRect(x: area.minX, y: baselines[index] - ridgeHeight, width: area.width, height: ridgeHeight)
                    let shape = RecapDraw.ridge(ridges[index], in: rect)
                    // Each ridge hides the ones behind it, as the lines of a ridgeline plot do.
                    context.fill(shape.area, with: .color(Color(white: 0.04).opacity(0.85)))
                    context.fill(shape.area, with: .color(tints[index].opacity(0.3)))
                    context.stroke(shape.edge, with: .color(tints[index]), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
            }
            ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                label(index, artist)
                    .frame(width: gutter - 8, alignment: .leading)
                    .position(x: (gutter - 8) / 2, y: baselines[index] - 14)
            }
            ForEach([0, 6, 12, 18], id: \.self) { hour in
                Text(RecapHoursDial.hourText(hour))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize()
                    .position(x: area.minX + area.width * CGFloat(hour) / 24 + (hour == 0 ? 14 : 0), y: size.height - 8)
            }
        }
    }

    @ViewBuilder
    private func label(_ index: Int, _ artist: RecapArtist) -> some View {
        HStack(spacing: 7) {
            Group {
                if index == 0 {
                    Color.clear.recapSlot(RecapArtistCard.face(artist, apple: stage.topApple, photo: app.recap.photo(of: artist)))
                } else {
                    ArtworkView(artwork: app.recap.photo(of: artist), size: RecapStory.Size.avatar, circle: true)
                }
            }
            .frame(width: RecapStory.Size.avatar, height: RecapStory.Size.avatar)
            Text(artist.name)
                .font(.scaled(.caption).weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .recapRise(shown, delay: 0.4 + Double(index) * 0.1)
    }

    /// "Nights were Cigarettes After Sex. Afternoons were Sabrina Carpenter.": the busiest artist
    /// of each part of the day, the first two parts.
    private func sentence(_ artists: [RecapArtist], _ tints: [Color]) -> Text {
        var parts: [(part: DayPart, index: Int)] = []
        for (index, artist) in artists.enumerated() where !parts.contains(where: { $0.part == artist.dayPart }) {
            parts.append((artist.dayPart, index))
        }
        guard let first = parts.first else { return Text("When you listened to whom.") }
        let opening = Text("\(first.part.plural) were \(Text(artists[first.index].name).foregroundStyle(tints[first.index])).")
        guard parts.count > 1 else { return opening }
        let second = parts[1]
        return Text("\(opening) \(second.part.plural) were \(Text(artists[second.index].name).foregroundStyle(tints[second.index])).")
    }
}

// MARK: - Your album

/// The album's sleeve, and its record sliding out from behind it and turning.
struct TopAlbumCard: View {
    let story: RecapStory
    let shown: Bool
    @Environment(RecapStage.self) private var stage
    @Environment(\.recapCard) private var card

    private var recap: Recap { story.recap }

    var body: some View {
        if let album = RecapStory.album(recap) {
            content(album)
        }
    }

    private func content(_ album: RecapAlbum) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RecapEyebrow(text: "Your top album").recapRise(shown)
            Spacer(minLength: 6)
            TimelineView(.animation(paused: !stage.isRunning)) { timeline in
                let t = stage.seconds(at: timeline.date, on: card)
                GeometryReader { proxy in
                    let side = min(proxy.size.height, proxy.size.width / 1.5, 250)
                    let out = RecapTime.ease(t, from: 0.7, over: 1.2)
                    let middle = proxy.size.height / 2
                    ZStack(alignment: .topLeading) {
                        RecapVinyl(artwork: album.artwork, side: side * 0.94, turn: stage.isStill ? 0 : t * 30)
                            .position(x: side / 2 + side * 0.48 * CGFloat(out), y: middle)
                        Color.clear
                            .frame(width: side, height: side)
                            .recapSlot(RecapSlot(artwork: album.artwork, roundness: 0.03))
                            .position(x: side / 2, y: middle)
                    }
                }
            }
            .frame(maxHeight: 260)
            Spacer(minLength: 6)
            RecapHeadline(album.album.title, size: 36).lineLimit(3).recapRise(shown, delay: 0.35)
            RecapLine(album.artistLine, quiet: true).lineLimit(1).recapRise(shown, delay: 0.45)
            RecapLine("\(album.plays.counted("play", "plays")) across \(album.songs) of its songs, \(album.heard.recapMinutes.counted("minute", "minutes")) in all.")
                .recapRise(shown, delay: 0.75)
        }
    }
}

/// A record: black, grooved, its label the album's cover, turning under a light that stays put.
struct RecapVinyl: View {
    let artwork: Artwork?
    let side: CGFloat
    var turn: Double = 0

    var body: some View {
        ZStack {
            ZStack {
                Canvas { context, size in
                    RecapDraw.pressing(&context, size: size, grooves: [], days: 0, colors: [:], cut: 0)
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    var rings = Path()
                    var radius = size.width * 0.2
                    while radius < size.width * 0.48 {
                        rings.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                        radius += 2.6
                    }
                    context.stroke(rings, with: .color(.white.opacity(0.05)), lineWidth: 0.6)
                }
                ArtworkView(artwork: artwork, size: RecapStory.Size.label, circle: true, fillsFrame: true)
                    .frame(width: side * 0.34, height: side * 0.34)
                Circle()
                    .fill(Color(white: 0.06))
                    .frame(width: side * 0.03, height: side * 0.03)
            }
            .rotationEffect(.degrees(turn))
            Canvas { context, size in
                RecapDraw.sheen(&context, size: size)
            }
        }
        .frame(width: side, height: side)
        .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
        .accessibilityHidden(true)
    }
}
