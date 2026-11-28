import Foundation
@preconcurrency import UserNotifications

/// A prompt the agent runs on a schedule; the answer arrives as a notification.
struct ScheduledTask: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var prompt: String
    var coinID: String
    var schedule: Schedule
    var isEnabled = true
    var createdAt = Date()
    var lastRun: Date?
    var lastResult: String?
    var lastError: String?

    enum Schedule: Codable, Equatable, Sendable {
        case every(minutes: Int)
        case daily(hour: Int, minute: Int)

        /// Shortest repeat interval, to keep API spend bounded.
        static let minimumMinutes = 5

        var label: String {
            switch self {
            case .every(let minutes):
                minutes % 60 == 0 ? "every \(minutes / 60)h" : "every \(minutes) min"
            case .daily(let hour, let minute):
                "daily at " + String(format: "%02d:%02d", hour, minute)
            }
        }

        /// The first run time strictly after `date`.
        func next(after date: Date, calendar: Calendar = .current) -> Date {
            switch self {
            case .every(let minutes):
                return date.addingTimeInterval(Double(max(minutes, Self.minimumMinutes)) * 60)
            case .daily(let hour, let minute):
                return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                         matchingPolicy: .nextTime) ?? date.addingTimeInterval(86_400)
            }
        }
    }

    var nextRun: Date { schedule.next(after: lastRun ?? createdAt) }

    // MARK: Proposals from chat

    /// Appended to the chat system prompt so the model can offer a task the
    /// user then confirms with one click.
    static let chatInstructions = """
    ## Scheduled tasks
    The app can run a prompt automatically on a schedule and notify the user with the answer. When the user asks \
    to schedule, monitor, watch, or get regular updates or reports, propose a task by ending your reply with \
    exactly one fenced block in this form (JSON, no comments):
    ```minic-task
    {"title": "short name", "prompt": "the instruction to run each time", "symbol": "BTC", "every_minutes": 60}
    ```
    Use "daily_at": "HH:MM" (24h local time) instead of "every_minutes" for once-a-day tasks. Minimum interval is \
    \(Schedule.minimumMinutes) minutes. Write "prompt" as a standalone instruction, since each run sees fresh data \
    for that symbol but not this conversation. The user confirms before it is created; don't claim it is already scheduled.
    """

    private static let fence = "```minic-task"

    /// Splits a reply into the text to show and the task it proposes, if any.
    static func proposal(in reply: String, coins: [CoinInfo], fallbackCoinID: String) -> (text: String, task: ScheduledTask?) {
        guard let start = reply.range(of: fence) else { return (reply, nil) }
        let afterFence = reply[start.upperBound...]
        let end = afterFence.range(of: "```")
        let json = String(afterFence[..<(end?.lowerBound ?? afterFence.endIndex)])
        let text = String(reply[..<start.lowerBound]).trimmed
        // Still streaming (no closing fence) or unparseable: hide the raw block.
        guard end != nil, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let prompt = (object["prompt"] as? String)?.trimmed, !prompt.isEmpty else {
            return (text, nil)
        }
        let schedule: Schedule
        if let daily = object["daily_at"] as? String {
            let parts = daily.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return (text, nil) }
            schedule = .daily(hour: parts[0], minute: parts[1])
        } else {
            let minutes = (object["every_minutes"] as? NSNumber)?.intValue ?? 60
            schedule = .every(minutes: max(minutes, Schedule.minimumMinutes))
        }
        let coinID = (object["symbol"] as? String).flatMap { CoinDirectory(coins: coins).resolve($0)?.id } ?? fallbackCoinID
        let title = (object["title"] as? String)?.trimmed ?? ""
        return (text, ScheduledTask(title: title.isEmpty ? String(prompt.prefix(40)) : title,
                                    prompt: prompt, coinID: coinID, schedule: schedule))
    }
}

extension ScheduledTask {
    /// How the prompt introduces a scheduled run.
    var promptIntro: String {
        "This is the scheduled task \"\(title)\", running automatically \(schedule.label). Its answer is shown to the user as a notification, so lead with the most important point in one sentence."
    }
}

/// Saved tasks plus the loop that runs them while the app is open.
@MainActor
final class ScheduledTaskStore: ObservableObject {
    @Published var tasks: [ScheduledTask] { didSet { save() } }
    /// A task open in the editor (set from a chat reply's "Schedule" action).
    @Published var draft: ScheduledTask?
    @Published private(set) var runningIDs: Set<UUID> = []

    private let defaults: UserDefaults
    private static let key = "agent.scheduledTasks"
    private var loop: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tasks = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ScheduledTask].self, from: $0) } ?? []
    }

    func add(_ task: ScheduledTask) { tasks.append(task) }
    func delete(_ id: UUID) { tasks.removeAll { $0.id == id } }

    /// Checks every 30s. A task missed while the Mac slept runs once on wake, not once per missed slot.
    func start(agent: AgentViewModel) {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = Date()
                for task in self.tasks where task.isEnabled && task.nextRun <= now && !self.runningIDs.contains(task.id) {
                    self.run(task.id, agent: agent)
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func run(_ id: UUID, agent: AgentViewModel) {
        guard let task = tasks.first(where: { $0.id == id }), !runningIDs.contains(id) else { return }
        runningIDs.insert(id)
        Task {
            var result: String?
            var failure: String?
            do {
                result = try await agent.complete(task).trimmed
            } catch {
                failure = error.localizedDescription
            }
            runningIDs.remove(id)
            guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
            tasks[index].lastRun = Date()
            tasks[index].lastResult = result ?? tasks[index].lastResult
            tasks[index].lastError = failure
            Self.notify(title: tasks[index].title, symbol: agent.host?.directory.displaySymbol(task.coinID) ?? task.coinID,
                        body: failure.map { "Failed: \($0)" } ?? result ?? "")
        }
    }

    private static func notify(title: String, symbol: String, body: String) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(symbol) · \(title)"
        content.body = String(body.prefix(400))
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func save() {
        if let data = try? JSONEncoder().encode(tasks) { defaults.set(data, forKey: Self.key) }
    }
}
