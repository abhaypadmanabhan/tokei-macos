import SwiftUI

/// Plain buttons retain native Tab focus; Return activates the same action as a click.
/// The outline also works when a custom label hides the platform's default focus effect.
private struct KeyboardActivation: ViewModifier {
    let action: () -> Void
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($focused)
            .overlay {
                RoundedRectangle(cornerRadius: PadzyRadius.control)
                    .stroke(focused ? Color.accentColor : Color.clear, lineWidth: 2)
                    .padding(-3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onKeyPress(.return) {
                action()
                return .handled
            }
    }
}

extension View {
    func keyboardActivation(action: @escaping () -> Void) -> some View {
        modifier(KeyboardActivation(action: action))
    }
}
