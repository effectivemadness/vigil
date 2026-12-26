import AppKit
import VigilCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var updateTimer: Timer?

    private weak var engine: MonitoringEngine?
    private weak var appState: AppState?
    private var openMainWindowAction: (() -> Void)?

    func setup(
        engine: MonitoringEngine,
        appState: AppState,
        openMainWindow: @escaping () -> Void
    ) {
        self.engine = engine
        self.appState = appState
        self.openMainWindowAction = openMainWindow

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.image = NSImage(systemSymbolName: "eye", accessibilityDescription: "Vigil")
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.title = " --%"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        self.statusItem = item

        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                engine: engine,
                onOpenMainWindow: { [weak self] in
                    self?.popover.performClose(nil)
                    openMainWindow()
                },
                onOpenHistory: { [weak self] in
                    self?.popover.performClose(nil)
                    appState.selectedTab = .history
                    openMainWindow()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )

        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshMenuBarTitle()
            }
        }
    }

    private func refreshMenuBarTitle() {
        guard let engine, let button = statusItem?.button else { return }
        let sys = engine.latestSystem
        var parts = [String(format: "%.0f%%", sys.cpuTotalPercent)]
        if engine.settings.showMemoryInMenuBar {
            parts.append(String(format: "M %.0f%%", sys.memory.usedPercent))
        }
        if engine.settings.showDiskIOInMenuBar {
            parts.append("IO \(VigilFormat.rate(sys.disk.totalBytesPerSec))")
        }
        button.title = " " + parts.joined(separator: " · ")
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

@MainActor
final class VigilAppDelegate: NSObject, NSApplicationDelegate {
    let engine: MonitoringEngine
    let appState = AppState()
    let launchAtLogin = LaunchAtLoginManager()
    let menuBar = MenuBarController()

    override init() {
        do {
            self.engine = try MonitoringEngine()
        } catch {
            fatalError("Vigil 초기화 실패: \(error.localizedDescription)")
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        engine.start()
        menuBar.setup(engine: engine, appState: appState) { [weak self] in
            self?.showMainWindow()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay resident in the menu bar so background history collection continues!
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.stop()
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.title == "Vigil" || $0.identifier?.rawValue == "main" }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            NotificationCenter.default.post(name: .vigilOpenMainWindow, object: nil)
        }
    }
}

extension Notification.Name {
    static let vigilOpenMainWindow = Notification.Name("com.vigilmac.openMainWindow")
}

@main
struct VigilApp: App {
    @NSApplicationDelegateAdaptor(VigilAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Vigil", id: "main") {
            MainView()
                .environment(delegate.engine)
                .environment(delegate.appState)
                .environment(delegate.launchAtLogin)
                .onReceive(NotificationCenter.default.publisher(for: .vigilOpenMainWindow)) { _ in
                    openWindow(id: "main")
                }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandMenu("탐색") {
                Button("프로세스") { delegate.appState.selectedTab = .processes }
                    .keyboardShortcut("1", modifiers: .command)
                Button("성능") { delegate.appState.selectedTab = .performance }
                    .keyboardShortcut("2", modifiers: .command)
                Button("기록 조회") { delegate.appState.selectedTab = .history }
                    .keyboardShortcut("3", modifiers: .command)
                Button("설정") { delegate.appState.selectedTab = .settings }
                    .keyboardShortcut("4", modifiers: .command)

                Divider()

                Button("현재 페이지 검색") {
                    delegate.appState.searchFocusTrigger += 1
                }
                .keyboardShortcut("f", modifiers: .command)

                Button(delegate.engine.isUIPaused ? "화면 갱신 재개" : "화면 갱신 일시 정지") {
                    delegate.engine.isUIPaused.toggle()
                }
                .keyboardShortcut("p", modifiers: .command)
            }
        }
    }
}
