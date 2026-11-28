import SwiftUI

struct SettingsCard: View {
    @ObservedObject var viewModel: TickerViewModel
    @ObservedObject var agent: AgentViewModel
    let mcp: MCPManager
    let memory: AgentMemoryStore
    @ObservedObject var updates: UpdateChecker
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }

            sectionTitle("General")
            settingToggle("Show change in menu bar", isOn: $viewModel.showChangeInBar)
            settingToggle("Launch at login", isOn: $viewModel.launchAtLogin)
            HStack(spacing: 8) {
                Text("Version \(updates.currentVersion)")
                    .font(.callout)
                Spacer()
                if updates.updateAvailable, let latest = updates.latest {
                    Link("Download \(latest.version)", destination: latest.url)
                        .font(.callout)
                }
                Button("Check for updates") { Task { await updates.check() } }
                    .controlSize(.small)
            }
            if !updates.status.isEmpty {
                Text(updates.status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text("⌃⌥M opens MiniC from anywhere. ⌘K searches symbols. Arrow keys pan and zoom the chart under the pointer.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            settingToggle("Show 24h sparkline in menu bar", isOn: $viewModel.showSparklineInBar)
            HStack {
                Text("Also show in menu bar")
                    .font(.callout)
                Spacer()
                TextField("e.g. ETH, SOL", text: $viewModel.menuBarExtras)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
            }

            Divider()

            sectionTitle("Notifications")
            HStack(spacing: 6) {
                Image(systemName: "bell.badge")
                Text(viewModel.notificationStatusText)
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button("Enable / Test", systemImage: "bell.fill", action: viewModel.requestNotificationPermission)
                Button("System Settings", systemImage: "gearshape", action: viewModel.openNotificationSettings)
                Spacer()
            }
            .controlSize(.small)
            .buttonStyle(.bordered)

            Divider()

            sectionTitle("Agent model")
            AgentModelSettings(agent: agent, viewModel: viewModel)

            Divider()

            sectionTitle("MCP servers")
            MCPServersSection(mcp: mcp)

            Divider()

            sectionTitle("Agent memory")
            MemorySection(memory: memory)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(CryptoMinbarDesign.contentPadding)
        .cardSurface()
    }
}

/// Provider, key, model, limits and connection test for the agent. Shown in
/// Settings and in the AI tab.
struct AgentModelSettings: View {
    @ObservedObject var agent: AgentViewModel
    @ObservedObject var viewModel: TickerViewModel
    @State private var testResult: (ok: Bool, message: String)?
    @State private var isTesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Provider") {
                Picker("Provider", selection: $agent.provider) {
                    ForEach(AgentProvider.Group.allCases, id: \.self) { group in
                        Section(group.rawValue) {
                            ForEach(AgentProvider.allCases.filter { $0.group == group }) { provider in
                                Text(provider.name).tag(provider)
                            }
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if agent.provider == .custom {
                PillTabs(options: AgentAPIFormat.allCases, selection: $agent.format, fill: true) { $0.label }
            }

            field("URL") {
                HStack(spacing: 6) {
                    TextField(agent.provider.baseURL ?? "https://…", text: $agent.baseURL)
                    if let preset = agent.provider.baseURL, agent.baseURL.trimmed != preset {
                        Button {
                            agent.resetBaseURL()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(.borderless)
                        .help("Reset to \(preset)")
                    }
                }
            }

            field("API key") {
                SecureField(agent.provider.needsKey ? "Paste your \(agent.provider.name) key" : "Not needed for a local server", text: $agent.apiKey)
            }

            field("Model") {
                HStack(spacing: 6) {
                    TextField(agent.availableModels.first ?? "model name", text: $agent.model)
                    Menu {
                        if agent.availableModels.isEmpty {
                            Text(agent.provider.needsKey && agent.apiKey.trimmed.isEmpty
                                 ? "Enter the API key to load models" : "No models loaded")
                        }
                        ForEach(agent.availableModels, id: \.self) { id in
                            Button {
                                agent.model = id
                            } label: {
                                if id == agent.model.trimmed {
                                    Label(id, systemImage: "checkmark")
                                } else {
                                    Text(id)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose a model")

                    if agent.isLoadingModels {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button {
                            Task { await agent.refreshModels() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Reload the model list")
                    }
                }
            }

            settingToggle("Let the model use tools (alerts, memory, MCP)", isOn: $agent.toolsEnabled)

            HStack {
                Text("Daily token limit")
                    .font(.callout)
                Spacer()
                TextField("No limit", value: $agent.dailyTokenLimit, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 110)
                    .multilineTextAlignment(.trailing)
            }
            Text("Used today: \(agent.tokensToday.formatted()) tokens\(agent.dailyTokenLimit > 0 ? " of \(agent.dailyTokenLimit.formatted())" : ""). 0 means no limit.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            field("Hyperliquid wallet (optional, read-only)") {
                TextField("0x… public address: positions card, chart lines, agent", text: $viewModel.walletAddress)
                    .foregroundStyle(viewModel.walletAddress.trimmed.isEmpty || AgentAppTools.isAddress(viewModel.walletAddress.trimmed)
                                     ? Color.primary : CryptoMinbarDesign.negative)
            }

            HStack(spacing: 8) {
                Button(isTesting ? "Testing…" : "Test connection", systemImage: "bolt.horizontal") {
                    isTesting = true
                    Task {
                        testResult = await agent.testConnection()
                        isTesting = false
                    }
                }
                .controlSize(.small)
                .disabled(isTesting || !agent.config.isComplete)
                if let testResult {
                    Label(testResult.message, systemImage: testResult.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption2)
                        .foregroundStyle(testResult.ok ? CryptoMinbarDesign.positive : CryptoMinbarDesign.negative)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }

            Label(statusText, systemImage: statusIcon)
                .font(.caption2)
                .foregroundStyle(agent.modelsError != nil || agent.apiKey.trimmed.lowercased().hasPrefix("http") ? CryptoMinbarDesign.negative
                                 : agent.config.isComplete ? CryptoMinbarDesign.positive : .secondary)
                .lineLimit(2)
        }
        // Reload the list when the provider, key or URL changes (debounced while typing).
        .task(id: "\(agent.provider.rawValue)|\(agent.apiKey)|\(agent.baseURL)") {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await agent.refreshModels()
        }
    }

    private var statusText: String {
        if agent.apiKey.trimmed.lowercased().hasPrefix("http") { return "The API key field holds a URL. Paste your \(agent.provider.name) key there instead." }
        if let error = agent.modelsError { return "Couldn't load models: \(error)" }
        if !agent.config.isComplete { return "Enter a key and choose a model to use the agent." }
        let count = agent.availableModels.count
        let loaded = count > agent.provider.suggestedModels.count ? " \(count) models available." : ""
        return "Ready.\(loaded) Keys are stored in your macOS Keychain."
    }

    private var statusIcon: String {
        if agent.modelsError != nil || agent.apiKey.trimmed.lowercased().hasPrefix("http") { return "exclamationmark.triangle.fill" }
        return agent.config.isComplete ? "checkmark.seal.fill" : "lock.fill"
    }
}

// MARK: Shared rows

@MainActor
func sectionTitle(_ title: String) -> some View {
    Text(title.uppercased())
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
}

@MainActor
func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 3) {
        Text(title)
            .font(.caption2)
            .foregroundStyle(.secondary)
        content()
            .textFieldStyle(.roundedBorder)
            .font(.callout)
            .autocorrectionDisabled()
    }
}

@MainActor
func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
    HStack {
        Text(title)
            .font(.callout)
        Spacer()
        Toggle(title, isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}
