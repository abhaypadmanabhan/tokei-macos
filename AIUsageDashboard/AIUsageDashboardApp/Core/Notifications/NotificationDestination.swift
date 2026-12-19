/// Notification identifiers are owned by `NotificationEngine`. Unknown identifiers
/// deliberately leave the user's current destination alone.
public enum NotificationDestination: Equatable, Sendable {
    case overview

    public static func destination(for identifier: String) -> Self? {
        if identifier.hasPrefix("morning_") || identifier.hasPrefix("burn_") {
            return .overview
        }
        return nil
    }
}
