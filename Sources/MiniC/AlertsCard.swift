import SwiftUI

struct AlertsCard: View {
    @ObservedObject var viewModel: TickerViewModel
    @State private var isExpanded = false
    @State private var thresholdInput = ""
    @State private var direction: PriceAlert.Direction = .above
    @State private var kind: PriceAlert.Kind = .price
    @State private var repeats = false
    @State private var note = ""

    private var selectedCoinAlerts: [PriceAlert] {
        viewModel.alerts.filter { $0.symbol == viewModel.selectedCoin.id }
    }

    private var parsedThreshold: Decimal? {
        Decimal(string: thresholdInput.trimmingCharacters(in: .whitespacesAndNewlines), locale: Locale(identifier: "en_US_POSIX"))
    }

    private var triggersImmediately: Bool {
        guard kind == .price, let threshold = parsedThreshold, let price = viewModel.ticker?.price else { return false }
        return direction == .above ? price >= threshold : price <= threshold
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bell.badge")
                    Text("Alerts")
                    if !selectedCoinAlerts.isEmpty {
                        Text("\(selectedCoinAlerts.count)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if selectedCoinAlerts.isEmpty {
                        Text("No alerts for \(viewModel.selectedCoin.symbol)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(selectedCoinAlerts) { alert in
                            alertRow(alert)
                        }
                    }

                    Divider()

                    addAlertRow

                    if triggersImmediately {
                        Text("Price is already \(direction.label.lowercased()) this — the alert will fire right away.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .cardSurface(cornerRadius: CryptoMinbarDesign.compactCornerRadius)
    }

    private var addAlertRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("Kind", selection: $kind) {
                    ForEach(PriceAlert.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Toggle("Repeat", isOn: $repeats)
                    .toggleStyle(.checkbox)
                    .help("Fire again each time the level is crossed")
            }
            .font(.caption)
            valueRow
            TextField("Note (optional)", text: $note)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
        }
    }

    private var valuePlaceholder: String {
        switch kind {
        case .price: "Price"
        case .dayChange: "e.g. 5 or -5"
        case .funding: "e.g. 0.01"
        case .rsi: "e.g. 70"
        }
    }

    private var valueRow: some View {
        HStack(spacing: 8) {
            Picker("Direction", selection: $direction) {
                ForEach(PriceAlert.Direction.allCases, id: \.self) { direction in
                    Text(direction.label).tag(direction)
                }
            }
            .labelsHidden()
            .fixedSize()

            TextField(valuePlaceholder, text: $thresholdInput)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .onSubmit(addAlert)

            Button(action: addAlert) {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(parsedThreshold == nil)
            .help("Add alert")
        }
    }

    private func alertRow(_ alert: PriceAlert) -> some View {
        HStack(spacing: 8) {
            Image(systemName: alert.isTriggered ? "checkmark.circle.fill" : "bell.fill")
                .foregroundStyle(alert.isTriggered ? CryptoMinbarDesign.positive : CryptoMinbarDesign.accent)

            VStack(alignment: .leading, spacing: 1) {
                Text("\(alert.kind == .price ? "" : alert.kind.label + " ")\(alert.direction.label.lowercased()) \(alert.kind.format(alert.threshold))")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(alert.isTriggered ? .secondary : .primary)
                if !alert.note.isEmpty {
                    Text(alert.note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            if alert.repeats {
                Image(systemName: "repeat")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Repeats")
            }

            if alert.isTriggered {
                Text("triggered")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if alert.isTriggered {
                Button(action: { viewModel.resetAlert(id: alert.id) }) {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset alert")
            }

            Button(action: { viewModel.deleteAlert(id: alert.id) }) {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Delete alert")
        }
    }

    private func addAlert() {
        guard let threshold = parsedThreshold else {
            return
        }
        viewModel.addAlert(PriceAlert(symbol: viewModel.selectedCoin.id, threshold: threshold, direction: direction,
                                      kind: kind, repeats: repeats, note: note.trimmingCharacters(in: .whitespacesAndNewlines)))
        thresholdInput = ""
        note = ""
    }
}
