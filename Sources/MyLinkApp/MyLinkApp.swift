import SwiftUI
import AppKit
import MyLinkCore

@main
struct MyLinkApplication: App {
    @NSApplicationDelegateAdaptor(MyLinkAppDelegate.self) var appDelegate

    var body: some Scene {
        Window("MyLink 关联管理中心", id: "main-manager") {
            MainManagerView(viewModel: appDelegate.viewModel)
                .frame(minWidth: 960, minHeight: 600)
                .background(OpenWindowBridge(appDelegate: appDelegate))
                .onAppear {
                    appDelegate.refreshDockIconPolicy()
                }
                .onOpenURL { url in
                    appDelegate.viewModel.handleIncomingURL(url)
                }
        }
        .defaultSize(width: 1120, height: 700)

        MenuBarExtra("MyLink", systemImage: "link.circle.fill") {
            MenuBarMenuView(
                viewModel: appDelegate.viewModel,
                appDelegate: appDelegate,
                onShowHUD: { appDelegate.hudController.showHUD() }
            )
        }
    }
}

/// Bridges SwiftUI's `openWindow` environment action into `MyLinkAppDelegate` so reopening from Finder,
/// LaunchBar, HUD, or `mylink://show/<id>` always restores the window and Dock icon reliably.
private struct OpenWindowBridge: View {
    @Environment(\.openWindow) private var openWindow
    let appDelegate: MyLinkAppDelegate

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                appDelegate.openWindowAction = openWindow
            }
    }
}

@MainActor
final class MyLinkAppDelegate: NSObject, NSApplicationDelegate {
    let store: MyLinkStore
    let viewModel: AppViewModel
    let hudController: FloatingHUDController
    let hotKeyManager = GlobalHotKeyManager()
    var openWindowAction: OpenWindowAction?

    override init() {
        let initializedStore: MyLinkStore
        do {
            initializedStore = try MyLinkStore.shared()
        } catch {
            fatalError("初始化 MyLink 数据库失败: \(error.localizedDescription)")
        }
        self.store = initializedStore
        self.viewModel = AppViewModel(store: initializedStore)
        self.hudController = FloatingHUDController(viewModel: self.viewModel)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        viewModel.onShowHUDRequested = { [weak self] in
            self?.hudController.showHUD()
        }
        viewModel.onOpenMainWindowRequested = { [weak self] in
            self?.showMainManagerWindow()
        }
        hudController.onVisibilityChanged = { [weak self] in
            self?.refreshDockIconPolicy()
        }

        setupWindowLifecycleObservers()

        // Register global hotkey (`⌃⌥Space` by default: keyCode 49, controlKey + optionKey = 6144)
        let cfg = store.config
        hotKeyManager.register(keyCode: cfg.hotKeyCode, carbonModifiers: cfg.hotKeyModifiers) { [weak self] in
            Task { @MainActor in
                self?.hudController.toggleHUD()
            }
        }

        // Run background file self-healing & peer sync shortly after launch
        DispatchQueue.global(qos: .utility).async { [store, weak viewModel] in
            _ = store.healAllTrackedFiles()
            _ = try? store.syncNow()
            Task { @MainActor in
                viewModel?.refreshAll()
            }
        }
    }

    private func setupWindowLifecycleObservers() {
        let nc = NotificationCenter.default

        // When any window closes, check on next runloop tick if all normal windows are now closed -> hide Dock icon
        nc.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let closingWindow = note.object as? NSWindow
            Task { @MainActor in
                self?.refreshDockIconPolicy(excludingClosingWindow: closingWindow)
                // Double-check on next runloop iteration once AppKit updates window.isVisible = false
                DispatchQueue.main.async {
                    self?.refreshDockIconPolicy()
                }
            }
        }

        // When a standard window becomes key or main, ensure Dock icon is visible
        nc.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDockIconPolicy()
            }
        }
    }

    /// Identifies standard user-facing app windows (excluding MenuBarExtra status windows, popovers, and floating HUD NSPanel).
    private func isStandardAppWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        let className = NSStringFromClass(type(of: window))
        if className.contains("StatusBar")
            || className.contains("MenuBar")
            || className.contains("Popover")
            || className.contains("Popup")
            || className.contains("Tooltip") {
            return false
        }
        guard window.styleMask.contains(.titled),
              window.styleMask.contains(.closable),
              window.level == .normal else {
            return false
        }
        return true
    }

    /// Shows the Dock icon (`.regular`) when at least one main window is open;
    /// completely hides the Dock icon (`.accessory`) as soon as the last window is closed.
    func refreshDockIconPolicy(excludingClosingWindow closingWindow: NSWindow? = nil) {
        let hasOpenMainWindow = NSApp.windows.contains { win in
            guard win !== closingWindow else { return false }
            guard isStandardAppWindow(win) else { return false }
            return win.isVisible || win.isMiniaturized
        }

        if hasOpenMainWindow {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
        } else {
            if NSApp.activationPolicy() != .accessory {
                NSApp.setActivationPolicy(.accessory)
                if !hudController.isVisible {
                    NSApp.deactivate()
                }
            }
        }
    }

    /// Restores Dock icon and brings the Main Manager Window to the front.
    func showMainManagerWindow() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindowAction?(id: "main-manager")

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            NSApp.activate(ignoringOtherApps: true)
            for win in NSApp.windows where self.isStandardAppWindow(win) {
                if win.isMiniaturized {
                    win.deminiaturize(nil)
                }
                win.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainManagerWindow()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            viewModel.handleIncomingURL(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Never quit when last window closes: hide Dock icon instead and stay resident in Menu Bar
        return false
    }
}

struct MenuBarMenuView: View {
    @ObservedObject var viewModel: AppViewModel
    let appDelegate: MyLinkAppDelegate
    @Environment(\.openWindow) private var openWindow
    let onShowHUD: () -> Void

    var body: some View {
        Button("呼出当前窗口关联悬浮窗 (⌃⌥Space)") {
            onShowHUD()
        }

        Button("打开 MyLink 主管理中心") {
            appDelegate.openWindowAction = openWindow
            appDelegate.showMainManagerWindow()
        }

        Divider()

        if let buf = viewModel.hookBuffer {
            Text("暂存项: \(buf.title)")
            Button("清空暂存项") {
                viewModel.store.clearHookBuffer()
                viewModel.refreshAll()
            }
            Divider()
        }

        let pinned = viewModel.allItems.filter(\.isPinned).prefix(8)
        if !pinned.isEmpty {
            Menu("星标收藏项目") {
                ForEach(Array(pinned)) { item in
                    Button(item.title) {
                        viewModel.open(item.id)
                    }
                }
            }
            Divider()
        }

        Button("立即同步 iCloud 与自检文件位置") {
            viewModel.syncAndHealNow()
        }

        Text("统计: \(viewModel.syncSummary.totalActiveItems) 项目 · \(viewModel.syncSummary.totalActiveEdges) 关联")

        Divider()

        Button("退出 MyLink") {
            NSApplication.shared.terminate(nil)
        }
    }
}
