import Combine
import SwiftUI

/// Sparkle owns persistence. The model only forwards reads, user writes and redraws.
@MainActor
protocol AutomaticUpdateProviding: AnyObject {
    var automaticallyDownloadsUpdates: Bool { get set }
    var allowsAutomaticUpdates: Bool { get }
    var automaticUpdateChanges: AnyPublisher<Void, Never> { get }
}

@MainActor
final class AutomaticUpdateSettings: ObservableObject {
    private let updater: any AutomaticUpdateProviding
    private var observation: AnyCancellable?

    init(updater: any AutomaticUpdateProviding) {
        self.updater = updater
        observation = updater.automaticUpdateChanges.sink { [weak self] in
            self?.objectWillChange.send()
        }
    }

    var isVisible: Bool { updater.allowsAutomaticUpdates }

    var isOn: Bool {
        get { updater.automaticallyDownloadsUpdates }
        set {
            guard isVisible else { return }
            updater.automaticallyDownloadsUpdates = newValue
        }
    }
}

@MainActor
struct AutomaticUpdateSection: View {
    @StateObject private var settings: AutomaticUpdateSettings

    init(updater: any AutomaticUpdateProviding) {
        _settings = StateObject(wrappedValue: AutomaticUpdateSettings(updater: updater))
    }

    var body: some View {
        if settings.isVisible {
            VStack(alignment: .leading, spacing: PadzySpace.s) {
                Toggle("Install updates automatically", isOn: Binding(
                    get: { settings.isOn }, set: { settings.isOn = $0 }
                ))
                .toggleStyle(.switch)
                .font(.sans(size: 13))
                .foregroundColor(PadzyTheme.ink2)
                Text(Self.helpText)
                    .font(.sans(size: 11))
                    .foregroundColor(PadzyTheme.ink5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(Self.helpText)
        }
    }

    // Sparkle installs on quit; long-running apps can still see a restart reminder.
    // Authorization and critical updates may also require interaction.
    // Upstream references: docs/FEATURES.md.
    static let helpText = "Downloads updates in the background and installs them when Tokei quits. "
        + "If Tokei stays open for a week, Sparkle may ask to restart. "
        + "Some updates may still need your permission."
}
