import AppKit
import SwiftUI
import AIUsageDashboardCore

/// Provider identity, never a data-series tint. Official vectors retain their
/// original colours and clear space; Gemini uses a shared symbol, and an unavailable
/// mark uses a distinct monogram.
/// Standalone icons speak their provider name. Hide decorative instances when the
/// parent already names the provider, so VoiceOver does not repeat it.
struct ProviderIcon: View {
    /// One identity column at compact sizes, independent of official artwork size.
    static let slotWidth: CGFloat = 18
    static let monogramFontSize: CGFloat = 10

    let provider: ProviderID?
    let size: CGFloat
    let bundle: Bundle

    init(provider: ProviderID?, size: CGFloat, bundle: Bundle = .main) {
        self.provider = provider
        self.size = size
        self.bundle = bundle
    }

    var body: some View {
        Group {
            switch ProviderMetadata.iconSource(for: provider, size: size) {
            case .asset(let name):
                if bundle.image(forResource: name) != nil {
                    Image(name, bundle: bundle)
                        .resizable()
                        .renderingMode(.original)
                        .scaledToFit()
                        // OpenCode's minimum 16×20 mark plus two strokes of clear space.
                        .frame(width: provider == .opencode ? 16 : size,
                               height: provider == .opencode ? 20 : size)
                } else {
                    monogramView("?")
                }
            case .symbol(let name):
                Image(systemName: name)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .foregroundStyle(PadzyTheme.ink2)
            case .monogram(let monogram):
                monogramView(monogram)
            }
        }
        .frame(width: max(size, Self.slotWidth), height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ProviderMetadata.iconName(for: provider))
    }

    private func monogramView(_ monogram: String) -> some View {
        Text(monogram)
            .font(.system(size: Self.monogramFontSize, weight: .semibold))
            .foregroundStyle(PadzyTheme.ink2)
            .fixedSize()
    }
}
