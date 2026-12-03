import Foundation

public enum AppVersion {
    public static func display(in info: [String: Any]?) -> String? {
        guard let version = info?["CFBundleShortVersionString"] as? String, !version.isEmpty else {
            return nil
        }
        return version
    }
}
