import SwiftUI

// MARK: History

/// Left column in the AI tab: every saved chat, newest first.
struct AgentHistoryCard: View {
    @ObservedObject var agent: AgentViewModel
    @ObservedObject var viewModel: TickerViewModel
    @State private var query = ""

    private var shown: [AgentChat] {
        let q = query.trimmed.lowercased()
        return agent.chats
            .filter { !$0.messages.isEmpty || $0.id == agent.currentChatID }
            .filter { q.isEmpty || $0.title.lowercased().contains(q)
                || $0.messages.contains { $0.text.lowercased().contains(q) } }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(CryptoMinbarDesign.accent)
                Text("Chats")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Menu {
                    Button("New chat", systemImage: "plus.bubble") { agent.newChat() }
                    Button("New chat about \(viewModel.selectedCoin.symbol)", systemImage: "plus.bubble") {
                        agent.newChat(coinID: viewModel.selectedCoin.id, title: viewModel.selectedCoin.symbol)
                    }
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("New chat")
            }

            TextField("Search chats", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.callout)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(shown) { chat in row(chat) }
                }
            }
            .frame(maxHeight: .infinity)

            Text("Right-click a chat to delete it.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    private func row(_ chat: AgentChat) -> some View {
        let selected = chat.id == agent.currentChatID
        return Button {
            agent.openChat(chat.id)
            if let coin = chat.coinID { viewModel.selectCoin(id: coin) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(chat.title)
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text([chat.coinID.map { viewModel.directory.displaySymbol($0) },
                      "\(chat.messages.count) messages",
                      chat.updatedAt.formatted(.relative(presentation: .named))]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(selected ? CryptoMinbarDesign.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Delete chat", role: .destructive) { agent.deleteChat(chat.id) }
        }
    }
}

// MARK: Settings

/// Right column in the AI tab: model, memory, MCP servers and scheduled tasks.
struct AgentSettingsCard: View {
    @ObservedObject var agent: AgentViewModel
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var tasks: ScheduledTaskStore
    let mcp: MCPManager
    let memory: AgentMemoryStore

    enum Pane: String, CaseIterable { case model = "Model", memory = "Memory", mcp = "MCP", tasks = "Tasks" }
    @AppStorage("agentTab.pane") private var pane: Pane = .model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PillTabs(options: Pane.allCases, selection: $pane, fill: true) { $0.rawValue }

            switch pane {
            case .tasks:
                // Has its own scroll view.
                ScheduledTasksView(tasks: tasks, agent: agent, viewModel: viewModel)
            case .model, .memory, .mcp:
                ScrollView {
                    Group {
                        switch pane {
                        case .model: AgentModelSettings(agent: agent, viewModel: viewModel)
                        case .memory: MemorySection(memory: memory)
                        default: MCPServersSection(mcp: mcp)
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }
}
