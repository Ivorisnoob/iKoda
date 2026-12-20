import Foundation

/// When Koda puts its Christmas icon on by itself, and takes it off again. Pure, so the rules
/// are tested (`FestiveIconTests`); the app applies the answer with `setAlternateIconName`.
///
/// In season, once: only over the usual icon, only with snow on (someone who turned the snow off
/// has said what they think of the season), and the season is settled whatever the answer, so a
/// listener who switches the hat off is never argued with. After 6 January only an icon Koda put
/// on itself comes off.
public enum FestiveIcon {
    /// What the Home Screen is showing, as far as the season cares.
    public enum Look: Sendable { case usual, christmas, other }

    public enum Step: Equatable, Sendable {
        /// Nothing to do, now or later this season.
        case nothing
        /// Leave the icon as it is and settle this season.
        case settle
        /// Put the Christmas icon on and settle this season.
        case dress
        /// The season is over and Koda dressed itself: back to the usual icon.
        case undress
    }

    /// `settledYear` is the Christmas year (`FestiveSeason.christmasYear`) whose question has
    /// been answered, 0 for none.
    public static func step(on date: Date, calendar: Calendar = .current, settledYear: Int,
                            snowOn: Bool, look: Look, dressedByKoda: Bool) -> Step {
        guard FestiveSeason.isSnowing(on: date, calendar: calendar) else {
            return dressedByKoda && look == .christmas ? .undress : .nothing
        }
        if settledYear == FestiveSeason.christmasYear(of: date, calendar: calendar) { return .nothing }
        return snowOn && look == .usual ? .dress : .settle
    }
}
