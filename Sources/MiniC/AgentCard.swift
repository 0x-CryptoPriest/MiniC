import SwiftUI

/// Chat panel on the right of the expanded view. Every question carries the
/// selected symbol's full data (see `MarketSnapshot`).
struct AgentCard: View {
    @ObservedObject var agent: AgentViewModel
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var tasks: ScheduledTaskStore
    /// Opens the app's Settings panel, where the agent's model is configured.
    let openSettings: () -> Void
    @State private var input = ""
    @FocusState private var inputFocused: Bool
    @State private var showTasks = false
    /// Replies whose proposed task the user already created.
    @State private var acceptedProposals: Set<UUID> = []

    private var symbol: String { viewModel.selectedCoin.symbol }

    private var suggestions: [String] {
        [
            "Summarize \(symbol) right now",
            "What do the indicators say?",
            "Where are the key support and resistance levels?",
            "Explain the funding rate and open interest",
            "How risky has \(symbol) been lately?",
            "Send me a \(symbol) summary every morning at 9",
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if showTasks {
                ScheduledTasksView(tasks: tasks, agent: agent, viewModel: viewModel)
            } else if agent.config.isComplete {
                conversation
            } else {
                setupPrompt
            }

            if let error = agent.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(CryptoMinbarDesign.negative)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            if let approval = agent.pendingApproval, !showTasks {
                approvalCard(approval)
            }

            if agent.config.isComplete && !showTasks {
                inputBar
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .foregroundStyle(CryptoMinbarDesign.accent)
            chatMenu
            Text(agent.model.trimmed.isEmpty ? "not set up" : agent.model.trimmed)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            let tokens = agent.chatTokens
            if tokens.input + tokens.output > 0 {
                Text("\(Self.compact(tokens.input)) in · \(Self.compact(tokens.output)) out")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .help("Tokens used by this conversation, as reported by the provider")
            }
            Button {
                showTasks.toggle()
            } label: {
                Image(systemName: showTasks ? "bubble.left.and.text.bubble.right" : "clock.badge")
                    .overlay(alignment: .topTrailing) {
                        let active = tasks.tasks.filter(\.isEnabled).count
                        if active > 0 && !showTasks {
                            Text("\(active)")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(2)
                                .background(CryptoMinbarDesign.accent, in: Circle())
                                .offset(x: 6, y: -5)
                        }
                    }
            }
            .buttonStyle(.plain)
            .foregroundStyle(showTasks ? CryptoMinbarDesign.accent : .secondary)
            .help(showTasks ? "Back to chat" : "Scheduled tasks")
            Button(action: agent.clear) {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(agent.messages.isEmpty)
            .help("Delete this chat")
        }
    }

    /// Chat title; opens the list of saved chats.
    private var chatMenu: some View {
        Menu {
            Button("New chat", systemImage: "plus.bubble") { agent.newChat() }
            Button("New chat about \(symbol)", systemImage: "plus.bubble") {
                agent.newChat(coinID: viewModel.selectedCoin.id, title: symbol)
            }
            if agent.chats.count > 1 {
                Divider()
                ForEach(agent.chats.sorted { $0.updatedAt > $1.updatedAt }) { chat in
                    Button {
                        agent.openChat(chat.id)
                        if let coin = chat.coinID { viewModel.selectCoin(id: coin) }
                        showTasks = false
                    } label: {
                        if chat.id == agent.currentChatID {
                            Label(chat.title, systemImage: "checkmark")
                        } else {
                            Text(chat.title)
                        }
                    }
                }
            }
        } label: {
            Text(agent.currentChat?.title ?? "Agent")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        // Capped, not fixed-size: AppKit sizes the menu to the whole title, which
        // would push the panel wider than its column for a long chat title.
        .frame(maxWidth: 170, alignment: .leading)
        .help("Chats")
    }

    // MARK: Setup

    private var setupPrompt: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.largeTitle)
                .foregroundStyle(CryptoMinbarDesign.accent.opacity(0.6))
            Text("Connect a model to ask questions about \(symbol).")
                .font(.callout)
                .multilineTextAlignment(.center)
            Text("Add the URL, API key and model in Settings. Works with Anthropic and OpenAI-compatible endpoints, including local servers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Settings", systemImage: "gearshape", action: openSettings)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if agent.messages.isEmpty {
                        emptyState
                    }
                    ForEach(agent.messages) { message in
                        bubble(message).id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: .infinity)
            .onChange(of: agent.messages.last?.text) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask about \(symbol). The agent sees its live price, market stats, candles, indicators and statistics.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(suggestions, id: \.self) { suggestion in
                Button {
                    ask(suggestion)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "text.bubble")
                            .foregroundStyle(CryptoMinbarDesign.accent)
                        Text(suggestion)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func bubble(_ message: AgentMessage) -> some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(CryptoMinbarDesign.accent, in: RoundedRectangle(cornerRadius: 10))
            }
        case .assistant:
            if message.text.isEmpty && message.tools.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Thinking…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                let parsed = ScheduledTask.proposal(in: message.text, coins: viewModel.coins, fallbackCoinID: viewModel.selectedCoin.id)
                VStack(alignment: .leading, spacing: 8) {
                    if !message.tools.isEmpty {
                        toolChips(message.tools)
                    }
                    Text(Self.markdown(parsed.text))
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let task = parsed.task {
                        proposalCard(task, messageID: message.id)
                    }
                    if let error = message.error {
                        HStack(alignment: .top, spacing: 6) {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(CryptoMinbarDesign.negative)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button("Retry", systemImage: "arrow.clockwise") { agent.retry() }
                                .controlSize(.small)
                                .disabled(agent.isStreaming || message.id != agent.messages.last?.id)
                        }
                    } else if !message.text.isEmpty, !(agent.isStreaming && message.id == agent.messages.last?.id) {
                        replyActions(message)
                    }
                }
            }
        }
    }

    /// Turn a finished reply into a recurring task or price alerts.
    private func replyActions(_ message: AgentMessage) -> some View {
        HStack(spacing: 10) {
            Button("Schedule", systemImage: "clock.badge") {
                let question = agent.messages.prefix { $0.id != message.id }.last { $0.role == .user }?.text ?? ""
                tasks.draft = ScheduledTask(title: String(question.prefix(40)), prompt: question,
                                            coinID: viewModel.selectedCoin.id, schedule: .daily(hour: 9, minute: 0))
                showTasks = true
            }
            .help("Run this question on a schedule")
            Button("Set alerts", systemImage: "bell.badge") {
                ask("Create price alerts for the key levels in your last answer, then list them.")
            }
            .help("Ask the agent to turn the levels in this answer into alerts")
            .disabled(agent.isStreaming)
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            }
        }
        .buttonStyle(.plain)
        .font(.caption)
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
    }

    private func toolChips(_ tools: [AgentMessage.ToolActivity]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(tools) { tool in
                HStack(spacing: 5) {
                    switch tool.state {
                    case .running: ProgressView().controlSize(.mini)
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(CryptoMinbarDesign.positive)
                    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(CryptoMinbarDesign.negative)
                    }
                    Text(tool.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func approvalCard(_ approval: AgentViewModel.ToolApproval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Allow \(approval.displayName)?", systemImage: "hand.raised.fill")
                .font(.callout.weight(.semibold))
                .lineLimit(2)
            if !approval.call.arguments.trimmed.isEmpty, approval.call.arguments.trimmed != "{}" {
                ScrollView {
                    Text(approval.call.arguments)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 80)
            }
            HStack {
                Button("Deny") { agent.resolveApproval(false) }
                Spacer()
                if approval.canAlwaysAllow {
                    Button("Always allow server") { agent.resolveApproval(true, alwaysAllowServer: true) }
                }
                Button("Allow") { agent.resolveApproval(true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func proposalCard(_ task: ScheduledTask, messageID: UUID) -> some View {
        let accepted = acceptedProposals.contains(messageID)
        return VStack(alignment: .leading, spacing: 4) {
            Label(task.title, systemImage: "clock.badge")
                .font(.callout.weight(.semibold))
            Text("\(viewModel.displaySymbol(for: task.coinID)) · \(task.schedule.label)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(task.prompt)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            HStack {
                Spacer()
                if accepted {
                    Label("Scheduled", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(CryptoMinbarDesign.positive)
                } else {
                    Button("Create task") {
                        tasks.add(task)
                        acceptedProposals.insert(messageID)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(CryptoMinbarDesign.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private static func compact(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }

    /// Inline markdown (bold, italics, code, links) with line breaks kept.
    /// `~` is escaped: models write it for "approximately" (~01:45 … ~06:30),
    /// which Apple's parser would otherwise render as strikethrough.
    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text.replacingOccurrences(of: "~", with: "\\~"),
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }

    // MARK: Input

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask about \(symbol)…", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit { ask(input) }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            if agent.isStreaming {
                Button(action: agent.stop) {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Stop")
            } else {
                Button { ask(input) } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(input.trimmed.isEmpty ? Color.secondary : CryptoMinbarDesign.accent)
                .disabled(input.trimmed.isEmpty)
                .help("Send")
            }
        }
    }

    private func ask(_ text: String) {
        guard !text.trimmed.isEmpty else { return }
        agent.send(text)
        input = ""
    }
}
