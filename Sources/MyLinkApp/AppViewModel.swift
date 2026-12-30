import Foundation
import AppKit
import SwiftUI
import MyLinkCore

public enum SidebarFilter: Hashable, Identifiable {
    case all
    case pinned
    case files
    case web
    case mailAndNotes
    case academic
    case appsAndObsidian

    public var id: Self { self }

    public var title: String {
        switch self {
        case .all: return "全部项目"
        case .pinned: return "星标收藏"
        case .files: return "文件与文件夹"
        case .web: return "网页链接"
        case .mailAndNotes: return "邮件与备忘录"
        case .academic: return "学术文献 (DT/Zotero/BibDesk)"
        case .appsAndObsidian: return "Obsidian 与应用链接"
        }
    }

    public var icon: String {
        switch self {
        case .all: return "square.grid.2x2.fill"
        case .pinned: return "star.fill"
        case .files: return "folder.fill"
        case .web: return "globe"
        case .mailAndNotes: return "envelope.fill"
        case .academic: return "graduationcap.fill"
        case .appsAndObsidian: return "link.circle.fill"
        }
    }

    public func matches(_ item: LinkItem) -> Bool {
        switch self {
        case .all: return true
        case .pinned: return item.isPinned
        case .files: return item.kind == .file || item.kind == .folder
        case .web: return item.kind == .web
        case .mailAndNotes: return item.kind == .mail || item.kind == .notes
        case .academic:
            return item.kind == .devonthink || item.kind == .zotero || item.kind == .bibdesk || item.kind == .bookends
        case .appsAndObsidian:
            return item.kind == .obsidian || item.kind == .customURL
        }
    }
}

@MainActor
public final class AppViewModel: ObservableObject {
    public let store: MyLinkStore
    public let capturer = ContextCapturer()

    // Main window state
    @Published public var sidebarFilter: SidebarFilter = .all
    @Published public var searchQuery: String = ""
    @Published public var allItems: [LinkItem] = []
    @Published public var edgeCounts: [String: Int] = [:]
    @Published public var selectedItemID: String?
    @Published public var selectedItemNeighbors: [LinkedNeighbor] = []
    @Published public var selectedItemSecondHop: [LinkItem] = []
    @Published public var hookBuffer: HookBufferState?
    @Published public var syncSummary: SyncStatusSummary
    @Published public var toastMessage: String?

    // HUD state
    @Published public var hudCapturedContext: CapturedContext?
    @Published public var hudAnchorItem: LinkItem?
    @Published public var hudNeighbors: [LinkedNeighbor] = []
    @Published public var hudErrorMessage: String?
    @Published public var hudQuickLinkQuery: String = ""

    // Track last active non-MyLink application so hotkey / menu bar knows what app user was working in
    public private(set) var lastExternalApp: NSRunningApplication?

    public var onShowHUDRequested: (() -> Void)?
    public var onOpenMainWindowRequested: (() -> Void)?

    public init(store: MyLinkStore) {
        self.store = store
        self.syncSummary = store.syncStatus()
        self.hookBuffer = store.getHookBuffer()

        setupObservers()
        refreshAll()
    }

    private func setupObservers() {
        // Track frontmost external app transitions
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bid = app.bundleIdentifier,
                  !ContextCapturer.ignoredOverlayBundleIDs.contains(bid),
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                return
            }
            Task { @MainActor in
                self?.lastExternalApp = app
            }
        }

        // Initialize with current frontmost external app if available
        if let initial = capturer.detectTargetApplication() {
            self.lastExternalApp = initial
        }

        // Listen for cross-process changes from `mylink` CLI & LaunchBar Action
        DistributedNotificationCenter.default().addObserver(
            forName: MyLinkStore.distributedChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }

        // Watch iCloud sync directory for changes arriving from other Macs
        store.syncEngine.startWatching { [weak self] in
            guard let self = self else { return }
            _ = self.store.syncEngine.pullPeerStates(into: self.store.db)
            Task { @MainActor in
                self.refreshAll()
            }
        }
    }

    public var filteredItems: [LinkItem] {
        allItems.filter { item in
            guard sidebarFilter.matches(item) else { return false }
            let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return true }
            return item.title.lowercased().contains(q)
                || item.rawURI.lowercased().contains(q)
                || item.notes.lowercased().contains(q)
                || item.tags.contains(where: { $0.lowercased().contains(q) })
                || (item.portablePath?.lowercased().contains(q) ?? false)
        }
    }

    public var selectedItem: LinkItem? {
        guard let id = selectedItemID else { return nil }
        return allItems.first(where: { $0.id == id }) ?? store.db.getItem(byID: id)
    }

    public func refreshAll() {
        allItems = store.searchItems(limit: 2000)
        edgeCounts = store.db.allActiveEdgeCounts()
        hookBuffer = store.getHookBuffer()
        syncSummary = store.syncStatus()

        if let selID = selectedItemID {
            refreshSelectedInspector(for: selID)
        } else if let first = filteredItems.first {
            selectedItemID = first.id
            refreshSelectedInspector(for: first.id)
        }

        if let hudItem = hudAnchorItem {
            let res = store.linkedNeighbors(for: hudItem.id)
            hudAnchorItem = res.anchor
            hudNeighbors = res.neighbors
        }
    }

    public func selectItem(_ id: String?) {
        selectedItemID = id
        if let id = id {
            refreshSelectedInspector(for: id)
        } else {
            selectedItemNeighbors = []
            selectedItemSecondHop = []
        }
    }

    private func refreshSelectedInspector(for id: String) {
        let res = store.linkedNeighbors(for: id)
        selectedItemNeighbors = res.neighbors
        selectedItemSecondHop = store.secondHopNeighbors(for: id)
    }

    // MARK: - Context HUD Actions

    public func captureForHUD() {
        hudErrorMessage = nil
        hudQuickLinkQuery = ""
        do {
            let ctx = try capturer.captureCurrentContext(preferredApp: lastExternalApp)
            hudCapturedContext = ctx
            let target = ctx.filePath ?? ctx.uri
            if let existing = store.lookupExistingItem(target) {
                let res = store.linkedNeighbors(for: existing.id)
                hudAnchorItem = res.anchor
                hudNeighbors = res.neighbors
            } else {
                hudAnchorItem = nil
                hudNeighbors = []
            }
        } catch {
            hudCapturedContext = nil
            hudAnchorItem = nil
            hudNeighbors = []
            hudErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @discardableResult
    public func ensureHUDItemRegistered() -> LinkItem? {
        if let existing = hudAnchorItem { return existing }
        guard let ctx = hudCapturedContext else { return nil }
        do {
            let item = try store.registerContext(ctx)
            hudAnchorItem = item
            refreshAll()
            return item
        } catch {
            showToast(error.localizedDescription)
            return nil
        }
    }

    public func copyAndBufferHUDItem() {
        guard let item = ensureHUDItemRegistered() else { return }
        copyMarkdownAndBuffer(item)
    }

    public func linkHUDItemWithBuffer(label: String = "") {
        guard let buf = hookBuffer,
              let item = ensureHUDItemRegistered() else { return }
        do {
            _ = try store.linkItems(item.id, buf.itemID, label: label)
            refreshAll()
            showToast("已建立关联：\(item.title) ↔ \(buf.title)")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    // MARK: - Common CRUD Operations

    public func copyMarkdownAndBuffer(_ item: LinkItem, universal: Bool = false) {
        let md = universal ? item.universalMarkdownLink : item.markdownLink
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        try? store.setHookBuffer(item: item)
        refreshAll()
        showToast("已复制 Markdown 链接并暂存「\(item.title)」")
    }

    public func copyPermanentURL(_ item: LinkItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.permanentURL, forType: .string)
        showToast("已复制永久链接 \(item.permanentURL)")
    }

    public func addNewItem(target: String, title: String? = nil, tags: [String] = [], notes: String = "") -> LinkItem? {
        do {
            let item = try store.registerOrGetItem(
                target: target,
                preferredTitle: title,
                tags: tags,
                notes: notes
            )
            refreshAll()
            selectItem(item.id)
            showToast("已添加项目：\(item.title)")
            return item
        } catch {
            showToast(error.localizedDescription)
            return nil
        }
    }

    public func link(_ targetA: String, with targetB: String, label: String = "") {
        do {
            let res = try store.linkItems(targetA, targetB, label: label)
            refreshAll()
            showToast("已关联：\(res.itemA.title) ↔ \(res.itemB.title)")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func unlink(_ itemA: String, _ itemB: String) {
        do {
            try store.unlinkItems(itemA, itemB)
            refreshAll()
            showToast("已解除关联")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func updateRelationshipLabel(itemA: String, itemB: String, label: String) {
        do {
            _ = try store.updateEdge(itemA: itemA, itemB: itemB, label: label)
            refreshAll()
            showToast("已更新关系标签")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func saveItemEdits(
        itemID: String,
        title: String,
        rawURI: String,
        tagsString: String,
        notes: String,
        isPinned: Bool
    ) {
        let tags = tagsString
            .split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        do {
            _ = try store.updateItem(
                idOrTarget: itemID,
                newTitle: title,
                newRawURI: rawURI,
                tags: tags,
                notes: notes,
                isPinned: isPinned
            )
            refreshAll()
            showToast("已保存修改")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func togglePin(_ item: LinkItem) {
        do {
            _ = try store.updateItem(idOrTarget: item.id, isPinned: !item.isPinned)
            refreshAll()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func deleteItem(_ item: LinkItem) {
        do {
            try store.deleteItem(idOrTarget: item.id)
            if selectedItemID == item.id {
                selectedItemID = nil
            }
            refreshAll()
            showToast("已删除「\(item.title)」")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func open(_ target: String, revealInFinder: Bool = false) {
        do {
            _ = try store.openItem(target, revealInFinder: revealInFinder)
            refreshAll()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func syncAndHealNow() {
        let healStats = store.healAllTrackedFiles()
        do {
            syncSummary = try store.syncNow()
            refreshAll()
            if healStats.relocated > 0 {
                showToast("iCloud 同步完成，并自动追踪修复了 \(healStats.relocated) 个改名/移动文件")
            } else {
                showToast("iCloud 同步与文件位置校验完成")
            }
        } catch {
            showToast("同步出错: \(error.localizedDescription)")
        }
    }

    // MARK: - URL Scheme Router (`mylink://open/<id>`, `mylink://show/<id>`, `mylink://hud`)

    public func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "mylink" else { return }
        let action = url.host?.lowercased() ?? ""
        let pathComp = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        switch action {
        case "open":
            if !pathComp.isEmpty {
                open(pathComp)
            }
        case "show", "inspect", "hook":
            if !pathComp.isEmpty {
                refreshAll()
                selectItem(pathComp.lowercased())
                onOpenMainWindowRequested?()
            }
        case "hud":
            onShowHUDRequested?()
        default:
            break
        }
    }

    public func showToast(_ msg: String) {
        toastMessage = msg
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if self.toastMessage == msg {
                self.toastMessage = nil
            }
        }
    }
}
