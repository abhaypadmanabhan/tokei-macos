import SwiftUI

/// Keep the entire primary-action shape inside the button label so its padding
/// receives clicks and keyboard focus follows the same rounded rectangle.
struct PrimaryButton: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: PadzyRadius.control)
        configuration.label
            .font(.sans(size: 13, weight: .semibold))
            .foregroundStyle(PadzyTheme.onAccent)
            .padding(.horizontal, PadzySpace.m)
            .frame(minHeight: 28)
            // A lighter pressed fill preserves the dark on-accent text contrast.
            .background {
                shape.fill(configuration.isPressed ? PadzyTheme.accentPressed : PadzyTheme.accent)
            }
            .contentShape(shape)
            .overlay {
                shape.stroke(PadzyTheme.accent, lineWidth: 2)
                    .padding(-3)
                    .opacity(isFocused ? 1 : 0)
            }
            .focusEffectDisabled()
    }
}
