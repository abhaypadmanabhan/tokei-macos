import Foundation

/// Calendar dates on every trend chart; the current day reads "Today".
///
/// Shared because the provider's history chart and the per-account chart sit on the same
/// drill-in, one above the other. Two copies of this wording drift the moment either is
/// edited, and two charts on one screen labelling the same day differently reads as a bug
/// in the data rather than in the formatter.
enum ChartDayLabel {
    /// Calendar dates do not look like the range buttons. The current day is explicit.
    static func relative(_ date: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) { return "Today" }
        return date.formatted(.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US_POSIX")))
    }

    /// Callout header: the actual day (`Mon Jul 27`), because a hover is where the
    /// relative idiom stops being enough.
    static func callout(_ date: Date) -> String {
        calloutFormatter.string(from: date)
    }

    private static let calloutFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d"
        return formatter
    }()
}
