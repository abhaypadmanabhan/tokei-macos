import AppKit
import SwiftUI
import AIUsageDashboardCore

/// Provider identity, never a data-series tint. Official vectors retain their
/// original colours and clear space; a missing or unpermitted mark uses an initial.
/// Standalone icons speak their provider name. Hide decorative instances when the
/// parent already names the provider, so VoiceOver does not repeat it.
struct ProviderIcon: View {
    let provider: ProviderID?
    let size: CGFloat

    init(provider: ProviderID?, size: CGFloat) {
        self.provider = provider
        self.size = size
    }

    var body: some View {
        Group {
            if case .asset(let name) = ProviderMetadata.iconSource(for: provider, size: size),
               let image = NSImage(named: name) {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(.original)
                    .scaledToFit()
                    // OpenCode's minimum 16×20 mark plus two strokes of clear space.
                    .frame(width: provider == .opencode ? 16 : size,
                           height: provider == .opencode ? 20 : size)
            } else {
                Text(provider == nil ? "?" : String(ProviderMetadata.iconName(for: provider).prefix(1)))
                    .font(.system(size: size * 0.8, weight: .semibold))
                    .foregroundStyle(PadzyTheme.ink2)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ProviderMetadata.iconName(for: provider))
    }
}
