import Combine
import Foundation

/// The cache loader starts this only for a discarded format/schema; the enclosing
/// provider refresh clears it once every account has finished reparsing.
@MainActor
public final class ParseCacheUpgradeState: ObservableObject {
    public static let shared = ParseCacheUpgradeState()
    @Published public private(set) var isRefreshing = false

    public init() {}

    func begin() { isRefreshing = true }
    public func finish() { isRefreshing = false }
}
