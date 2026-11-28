import SwiftUI

/// Scheduled tasks inside the agent panel: list, run now, edit, and a form
/// for writing a task by hand (the chat can also propose them).
struct ScheduledTasksView: View {
    @ObservedObject var tasks: ScheduledTaskStore
    @ObservedObject var agent: AgentViewModel
    @ObservedObject var viewModel: TickerViewModel
    @State private var expanded: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let draft = Binding($tasks.draft) {
                TaskEditor(task: draft, coins: viewModel.coins, save: save, cancel: { tasks.draft = nil })
            } else {
                HStack {
                    Text("Runs while MiniC is open; answers arrive as notifications.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("New", systemImage: "plus") {
                        tasks.draft = ScheduledTask(title: "", prompt: "", coinID: viewModel.selectedCoin.id,
                                              schedule: .daily(hour: 9, minute: 0))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if tasks.tasks.isEmpty {
                            Text("No tasks yet. Write one with New, or ask in the chat, e.g. \"send me a BTC summary every morning at 9\".")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }
                        ForEach($tasks.tasks) { $task in
                            row($task)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ task: Binding<ScheduledTask>) -> some View {
        let t = task.wrappedValue
        let running = tasks.runningIDs.contains(t.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle("", isOn: task.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Text(t.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if running {
                    ProgressView().controlSize(.mini)
                } else {
                    Button { tasks.run(t.id, agent: agent) } label: { Image(systemName: "play.fill") }
                        .help("Run now")
                        .disabled(!agent.config.isComplete)
                }
                Button { tasks.draft = t } label: { Image(systemName: "pencil") }
                    .help("Edit")
                Button { tasks.delete(t.id) } label: { Image(systemName: "trash") }
                    .help("Delete")
            }
            .buttonStyle(.borderless)

            Text("\(viewModel.displaySymbol(for: t.coinID)) · \(t.schedule.label)"
                 + (t.isEnabled ? " · next \(t.nextRun.formatted(date: .omitted, time: .shortened))" : " · paused"))
                .font(.caption)
                .foregroundStyle(.secondary)

            if let error = t.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(CryptoMinbarDesign.negative)
                    .lineLimit(2)
            }
            if let result = t.lastResult, let lastRun = t.lastRun {
                let isOpen = expanded.contains(t.id)
                Button {
                    if isOpen { expanded.remove(t.id) } else { expanded.insert(t.id) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last run \(lastRun.formatted(.relative(presentation: .named)))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(result)
                            .font(.caption)
                            .lineLimit(isOpen ? nil : 3)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .textSelection(.enabled)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .opacity(t.isEnabled ? 1 : 0.6)
    }

    private func save(_ task: ScheduledTask) {
        var task = task
        if task.title.trimmed.isEmpty { task.title = String(task.prompt.trimmed.prefix(40)) }
        if let index = tasks.tasks.firstIndex(where: { $0.id == task.id }) {
            tasks.tasks[index] = task
        } else {
            tasks.add(task)
        }
        tasks.draft = nil
    }
}

private struct TaskEditor: View {
    @Binding var task: ScheduledTask
    let coins: [CoinInfo]
    let save: (ScheduledTask) -> Void
    let cancel: () -> Void

    private enum Kind: String, CaseIterable { case daily = "Daily", every = "Repeat" }
    private static let intervals = [5, 15, 30, 60, 120, 240, 480, 720]

    private var kind: Binding<Kind> {
        Binding {
            if case .daily = task.schedule { .daily } else { .every }
        } set: {
            task.schedule = $0 == .daily ? .daily(hour: 9, minute: 0) : .every(minutes: 60)
        }
    }

    private var time: Binding<Date> {
        Binding {
            guard case .daily(let hour, let minute) = task.schedule else { return Date() }
            return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        } set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            task.schedule = .daily(hour: parts.hour ?? 9, minute: parts.minute ?? 0)
        }
    }

    private var minutes: Binding<Int> {
        Binding {
            if case .every(let minutes) = task.schedule { minutes } else { 60 }
        } set: {
            task.schedule = .every(minutes: $0)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                field("Name") {
                    TextField("e.g. Morning BTC brief", text: $task.title)
                        .textFieldStyle(.roundedBorder)
                }
                field("Prompt") {
                    TextField("What should the agent do each time?", text: $task.prompt, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...8)
                }
                field("Symbol") {
                    Picker("Symbol", selection: $task.coinID) {
                        if !coins.contains(where: { $0.id == task.coinID }) {
                            Text(task.coinID).tag(task.coinID)
                        }
                        ForEach(coins) { coin in
                            Text(coin.symbol).tag(coin.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                field("Schedule") {
                    HStack {
                        PillTabs(options: Kind.allCases, selection: kind) { $0.rawValue }
                        if kind.wrappedValue == .daily {
                            DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                                .labelsHidden()
                        } else {
                            Picker("Every", selection: minutes) {
                                ForEach(Self.intervals, id: \.self) { m in
                                    Text(ScheduledTask.Schedule.every(minutes: m).label).tag(m)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button("Cancel", action: cancel)
                    Button("Save") { save(task) }
                        .buttonStyle(.borderedProminent)
                        .disabled(task.prompt.trimmed.isEmpty)
                }
                .controlSize(.small)
            }
            .font(.callout)
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            content()
        }
    }
}
