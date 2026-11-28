import SwiftUI

struct PopoverActionBar: View {
    let isShowingSettings: Bool
    let isShowingDetails: Bool
    let toggleDetails: () -> Void
    let isShowingAgent: Bool
    let toggleAgent: () -> Void
    let refresh: () -> Void
    let toggleSettings: () -> Void
    let quit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                .buttonStyle(.borderedProminent)

            Spacer()

            if isShowingDetails {
                Toggle(isOn: Binding(get: { isShowingAgent }, set: { _ in toggleAgent() })) {
                    Image(systemName: "sparkles")
                }
                .toggleStyle(.button)
                .help(isShowingAgent ? "Hide agent" : "Show agent")
                .accessibilityLabel("Agent")
            }

            Toggle(isOn: Binding(get: { isShowingDetails }, set: { _ in toggleDetails() })) {
                Image(systemName: isShowingDetails
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
            }
            .toggleStyle(.button)
            .help(isShowingDetails ? "Hide market details" : "Show market details")
            .accessibilityLabel("Market details")

            Toggle(isOn: Binding(get: { isShowingSettings }, set: { _ in toggleSettings() })) {
                Image(systemName: "gearshape")
            }
            .toggleStyle(.button)
            .help(isShowingSettings ? "Hide settings" : "Settings")
            .accessibilityLabel("Settings")

            Button(action: quit) {
                Image(systemName: "power")
            }
            .buttonStyle(.bordered)
            .help("Quit MiniC")
            .accessibilityLabel("Quit")
        }
    }
}
