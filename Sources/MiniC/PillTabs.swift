import SwiftUI

/// Compact capsule tab strip (interval picker, market tabs). Drawn in SwiftUI
/// rather than a segmented NSControl so it matches the card style.
struct PillTabs<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    /// Stretch tabs to equal widths across the available space.
    var fill = false
    let label: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .foregroundStyle(isSelected ? CryptoMinbarDesign.accent : .secondary)
                        .background(isSelected ? CryptoMinbarDesign.accent.opacity(0.15) : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }
}
