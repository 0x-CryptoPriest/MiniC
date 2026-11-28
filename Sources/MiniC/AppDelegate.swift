import AppKit
import Carbon.HIToolbox
import Combine
import Network
import SwiftUI
@preconcurrency import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let viewModel = TickerViewModel()
    /// Owned here (not by the popover's view) so scheduled tasks keep running while it is closed.
    private let agent = AgentViewModel()
    private let scheduledTasks = ScheduledTaskStore()
    private let mcp = MCPManager()
    private let memory = AgentMemoryStore()
    private let news = NewsStore()
    private let tape = TradeTape()
    private var cancellables = Set<AnyCancellable>()
    private let pathMonitor = NWPathMonitor()
    private var hadNetwork = true
    private var hotKey: EventHotKeyRef?
    private let updates = UpdateChecker()
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.editMenu()
        configureStatusItem()
        configurePopover()
        // UNUserNotificationCenter.current() traps when the process has no app
        // bundle (e.g. launched as a bare binary during development).
        if Bundle.main.bundleURL.pathExtension == "app" {
            UNUserNotificationCenter.current().delegate = self
        }
        bindStatusTitle()
        registerHotKey()
        observeNetworkAndWake()
        viewModel.start()
        agent.attach(host: viewModel, memory: memory, mcp: mcp)
        mcp.connectAll()
        // Live trades for the selected coin and favorites (trade list, big trades).
        viewModel.$selectedCoin.combineLatest(viewModel.$favorites)
            .map { [$0.id] + $1 }
            .removeDuplicates()
            .sink { [weak self] ids in self?.tape.watch(ids) }
            .store(in: &cancellables)
        scheduledTasks.start(agent: agent)
        Task { await updates.check() }
        // The gear button sets the flag; Settings open in their own window.
        viewModel.$isShowingSettings
            .filter { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.viewModel.isShowingSettings = false
                self?.showSettings()
            }
            .store(in: &cancellables)
    }

    /// Menu-bar apps have no menu bar, but ⌘C/⌘V/⌘A/⌘Z in text fields
    /// are dispatched through the main menu's key equivalents.
    private static func editMenu() -> NSMenu {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    private func showSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 720),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "MiniC Settings"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: ScrollView {
                SettingsCard(viewModel: viewModel, agent: agent, mcp: mcp, memory: memory, updates: updates,
                             close: { [weak window] in window?.close() })
                    .padding(8)
            }
            .frame(minWidth: 400, minHeight: 400))
            window.setContentSize(NSSize(width: 440, height: 720))
            window.center()
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Reconnect immediately when the network returns or the Mac wakes, instead
    /// of waiting out the websocket's reconnect backoff.
    private func observeNetworkAndWake() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                if satisfied && !self.hadNetwork {
                    self.tape.reconnect()
                    await self.viewModel.refreshNow()
                }
                self.hadNetwork = satisfied
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "network-path-monitor"))

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func systemDidWake() {
        tape.reconnect()
        Task { @MainActor in await viewModel.refreshNow() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.stop()
    }

    /// ⌃⌥M opens or closes the popover from any app.
    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated {
                NSApp.activate()
                delegate.togglePopover()
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x4D_69_6E_43), id: 1) // "MinC"
        RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        // Fixed width sized for a worst-case title (monospaced digits): wide
        // enough never to clip, constant so the item — and the popover anchored
        // to it — never shift when the price loads or changes width.
        button.font = Self.statusFont
        button.alignment = .left
        button.title = viewModel.statusTitle
        button.action = #selector(togglePopover)
        button.target = self
    }

    private func updateStatusItemWidth(_ content: StatusItemContent) {
        let width = (content.widthTemplate as NSString).size(withAttributes: [.font: Self.statusFont]).width
            + (content.sparkline != nil ? Self.sparklineSize.width + 4 : 0)
        statusItem.length = ceil(width) + 6
    }

    private static let sparklineSize = NSSize(width: 36, height: 14)

    /// Template image (tinted by the menu bar) of a close series.
    static func sparkline(_ closes: [Double]) -> NSImage? {
        guard closes.count > 1, let low = closes.min(), let high = closes.max() else { return nil }
        let size = sparklineSize
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath()
            let range = max(high - low, .ulpOfOne)
            for (i, close) in closes.enumerated() {
                let point = NSPoint(x: rect.width * CGFloat(i) / CGFloat(closes.count - 1),
                                    y: 1 + (rect.height - 2) * CGFloat((close - low) / range))
                i == 0 ? path.move(to: point) : path.line(to: point)
            }
            path.lineWidth = 1.2
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static let statusFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    private func configurePopover() {
        popover.behavior = .transient
        // Let SwiftUI drive the popover height: NSHostingController keeps its
        // preferredContentSize in sync with the view's fitting size, and the
        // popover animates to match. No manual height table required.
        let hostingController = NSHostingController(rootView: PopoverView(viewModel: viewModel, agent: agent, tasks: scheduledTasks, mcp: mcp, memory: memory, news: news, tape: tape))
        hostingController.sizingOptions = .preferredContentSize
        popover.contentViewController = hostingController
    }

    /// Redraws the menu bar item from `viewModel.statusItem` whenever any
    /// published state changes (throttled, and only when the result differs),
    /// so no hand-kept dependency list can go stale.
    private func bindStatusTitle() {
        viewModel.objectWillChange
            .throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)
            .receive(on: RunLoop.main) // objectWillChange fires before the change lands
            .compactMap { [weak self] in self?.viewModel.statusItem }
            .prepend(viewModel.statusItem)
            .removeDuplicates()
            .sink { [weak self] content in self?.apply(content) }
            .store(in: &cancellables)
    }

    private var lastStatus: StatusItemContent?

    private func apply(_ content: StatusItemContent) {
        applyStatusTitle(content.title)
        if content.widthTemplate != lastStatus?.widthTemplate || (content.sparkline == nil) != (lastStatus?.sparkline == nil) {
            updateStatusItemWidth(content)
        }
        if lastStatus == nil || content.sparkline != lastStatus?.sparkline {
            statusItem.button?.image = content.sparkline.flatMap(Self.sparkline)
            statusItem.button?.imagePosition = .imageLeading
        }
        lastStatus = content
    }

    private func applyStatusTitle(_ title: String) {
        guard let button = statusItem.button else { return }
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: Self.statusFont,
                .foregroundColor: NSColor.labelColor
            ]
        )
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
