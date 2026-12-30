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
                .onOpenURL { url in
                    appDelegate.viewModel.handleIncomingURL(url)
                }
        }
        .defaultSize(width: 1120, height: 700)

        MenuBarExtra("MyLink", systemImage: "link.circle.fill") {
            MenuBarMenuView(
                viewModel: appDelegate.viewModel,
                onShowHUD: { appDelegate.hudController.showHUD() }
            )
        }
    }
}

@MainActor
final class MyLinkAppDelegate: NSObject, NSApplicationDelegate {
    let store: MyLinkStore
    let viewModel: AppViewModel
    let hudController: FloatingHUDController
    let hotKeyManager = GlobalHotKeyManager()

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
        viewModel.onOpenMainWindowRequested = {
            NSApp.activate(ignoringOtherApps: true)
            for win in NSApp.windows where win.title.contains("MyLink") {
                win.makeKeyAndOrderFront(nil)
            }
        }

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

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            viewModel.handleIncomingURL(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Stay alive in Menu Bar for instant hotkey (`⌃⌥Space`), `mylink://` deep links, and background sync
        return false
    }
}

struct MenuBarMenuView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow
    let onShowHUD: () -> Void

    var body: some View {
        Button("呼出当前窗口关联悬浮窗 (⌃⌥Space)") {
            onShowHUD()
        }

        Button("打开 MyLink 主管理中心") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main-manager")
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
