import SwiftUI

/// Settings: MCP servers the agent can call tools on.
struct MCPServersSection: View {
    @ObservedObject var mcp: MCPManager
    @State private var draft: MCPServerConfig?
    @State private var draftSecret = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(mcp.servers) { server in
                if draft?.id == server.id {
                    editor
                } else {
                    row(server)
                }
            }
            if let draft, !mcp.servers.contains(where: { $0.id == draft.id }) {
                editor
            }
            if draft == nil {
                HStack {
                    Text(mcp.servers.isEmpty ? "Give the agent tools from any MCP server (local command or URL)." : "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Menu("Suggested") {
                        ForEach(MCPServerConfig.suggestions, id: \.name) { preset in
                            Button(preset.name) {
                                var server = preset
                                server.id = UUID()
                                draft = server
                                draftSecret = ""
                            }
                            .disabled(mcp.servers.contains { $0.name == preset.name })
                        }
                    }
                    .fixedSize()
                    .controlSize(.small)
                    Button("Add server", systemImage: "plus") {
                        draft = MCPServerConfig(name: "")
                        draftSecret = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func row(_ server: MCPServerConfig) -> some View {
        let status = mcp.status[server.id] ?? .off
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color(status))
                    .frame(width: 7, height: 7)
                Text(server.name).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Button { mcp.connect(server) } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reconnect")
                Button {
                    draft = server
                    draftSecret = mcp.secret(for: server)
                } label: { Image(systemName: "pencil") }
                    .help("Edit")
                Button { mcp.delete(server.id) } label: { Image(systemName: "trash") }
                    .help("Delete")
                Toggle("", isOn: Binding(get: { server.isEnabled }, set: { mcp.setEnabled($0, for: server.id) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
            .buttonStyle(.borderless)
            Text(statusText(status) + (server.autoApprove ? " · runs without asking" : " · asks before each call"))
                .font(.caption2)
                .foregroundStyle(status.isFailure ? CryptoMinbarDesign.negative : .secondary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var editor: some View {
        if let binding = Binding($draft) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Name, e.g. Filesystem", text: binding.name)
                PillTabs(options: MCPServerConfig.Kind.allCases, selection: binding.kind, fill: true) { $0.label }
                if binding.wrappedValue.kind == .command {
                    TextField("npx -y @modelcontextprotocol/server-filesystem ~/Documents", text: binding.command, axis: .vertical)
                        .lineLimit(1...3)
                    Text("Environment variables (KEY=value per line, kept in Keychain)")
                        .font(.caption2).foregroundStyle(.secondary)
                    TextField("API_KEY=…", text: $draftSecret, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.caption.monospaced())
                } else {
                    TextField("https://example.com/mcp", text: binding.url)
                    SecureField("Authorization token (optional, kept in Keychain)", text: $draftSecret)
                }
                Toggle("Run tools without asking", isOn: binding.autoApprove)
                    .font(.caption)
                    .help("Scheduled tasks can only use servers with this on.")
                HStack {
                    Spacer()
                    Button("Cancel") { draft = nil }
                    Button("Save") {
                        var server = binding.wrappedValue
                        if server.name.trimmed.isEmpty { server.name = "Server \(mcp.servers.count + 1)" }
                        mcp.save(server, secret: draftSecret)
                        draft = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(binding.wrappedValue.kind == .command ? binding.wrappedValue.command.trimmed.isEmpty : binding.wrappedValue.url.trimmed.isEmpty)
                }
                .controlSize(.small)
            }
            .textFieldStyle(.roundedBorder)
            .font(.callout)
            .autocorrectionDisabled()
            .padding(8)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func color(_ status: MCPManager.Status) -> Color {
        switch status {
        case .ready: CryptoMinbarDesign.positive
        case .connecting: .orange
        case .failed: CryptoMinbarDesign.negative
        case .off: .secondary
        }
    }

    private func statusText(_ status: MCPManager.Status) -> String {
        switch status {
        case .off: "Off"
        case .connecting: "Connecting…"
        case .ready(let tools): "\(tools) tool\(tools == 1 ? "" : "s")"
        case .failed(let message): "Failed: \(message)"
        }
    }
}

private extension MCPManager.Status {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

/// Settings: what the agent remembers about the user.
struct MemorySection: View {
    @ObservedObject var memory: AgentMemoryStore
    @State private var newNote = ""
    @State private var editing: UUID?
    @State private var editText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Remember across chats")
                    .font(.callout)
                Spacer()
                Toggle("Remember across chats", isOn: $memory.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Text("The agent saves notes when you tell it about yourself or ask it to remember something. They're sent with every question.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if memory.isEnabled {
                ForEach(memory.items) { item in
                    HStack(alignment: .top, spacing: 6) {
                        if editing == item.id {
                            TextField("Note", text: $editText, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(1...4)
                                .onSubmit { commit(item.id) }
                            Button { commit(item.id) } label: { Image(systemName: "checkmark") }
                        } else {
                            Text(item.text)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                editing = item.id
                                editText = item.text
                            } label: { Image(systemName: "pencil") }
                                .help("Edit")
                            Button { memory.delete(item.id) } label: { Image(systemName: "trash") }
                                .help("Forget")
                        }
                    }
                    .buttonStyle(.borderless)
                }
                HStack(spacing: 6) {
                    TextField("Add a note, e.g. I hold 0.5 BTC, long-term", text: $newNote)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addNote)
                    Button("Add", action: addNote)
                        .controlSize(.small)
                        .disabled(newNote.trimmed.isEmpty)
                }
                .font(.callout)
                if !memory.items.isEmpty {
                    Button("Forget everything", role: .destructive) { memory.clear() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        }
    }

    private func addNote() {
        memory.add(newNote)
        newNote = ""
    }

    private func commit(_ id: UUID) {
        memory.update(id, text: editText)
        editing = nil
    }
}
