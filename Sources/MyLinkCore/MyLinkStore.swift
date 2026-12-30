import Foundation
import AppKit

public enum MyLinkError: Error, LocalizedError {
    case itemNotFound(String)
    case selfLinkNotAllowed
    case invalidInput(String)
    case openFailed(String)

    public var errorDescription: String? {
        switch self {
        case .itemNotFound(let target): return "未找到指定项目: \(target)"
        case .selfLinkNotAllowed: return "不能将项目与它自身建立关联"
        case .invalidInput(let msg): return "输入无效: \(msg)"
        case .openFailed(let msg): return "打开失败: \(msg)"
        }
    }
}

/// Central store managing items, bidirectional links, rename/move healing, Hook buffer, and iCloud sync.
public final class MyLinkStore: @unchecked Sendable {
    public static let distributedChangeNotification = NSNotification.Name("com.mylink.storeDidChange")

    public let appSupportDir: URL
    public let db: SQLiteDatabase
    public let fileTracker: FileTracker
    public let syncEngine: SyncEngine
    public private(set) var config: AppConfig
    private let homeDir: String

    /// Shared singleton pointing to standard `~/Library/Application Support/MyLink`
    public static func shared() throws -> MyLinkStore {
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MyLink", isDirectory: true)
        return try MyLinkStore(appSupportDirectory: base)
    }

    public init(
        appSupportDirectory: URL,
        overrideSyncDirectory: URL? = nil,
        homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) throws {
        self.appSupportDir = appSupportDirectory
        self.homeDir = homeDir
        try FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)

        let configURL = appSupportDirectory.appendingPathComponent("config.json")
        if let data = try? Data(contentsOf: configURL),
           let loaded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            self.config = loaded
        } else {
            self.config = AppConfig()
        }

        let dbPath = appSupportDirectory.appendingPathComponent("mylink_cache.sqlite").path
        self.db = try SQLiteDatabase(path: dbPath)
        self.fileTracker = FileTracker()

        // Load or create persistent device ID
        let deviceID: String
        if let existingID = db.getMeta("device_id"), !existingID.isEmpty {
            deviceID = existingID
        } else {
            let newID = UUID().uuidString.lowercased()
            try db.setMeta("device_id", value: newID)
            deviceID = newID
        }

        let resolvedSyncDir: URL
        if let overrideSync = overrideSyncDirectory {
            resolvedSyncDir = overrideSync
        } else if let custom = config.customSyncDirectory, !custom.isEmpty {
            resolvedSyncDir = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let icloudRoot = URL(fileURLWithPath: "\(homeDir)/Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            if FileManager.default.fileExists(atPath: icloudRoot.path) {
                resolvedSyncDir = icloudRoot.appendingPathComponent("MyLinkSync", isDirectory: true)
            } else {
                resolvedSyncDir = appSupportDirectory.appendingPathComponent("LocalSyncFallback", isDirectory: true)
            }
        }

        self.syncEngine = SyncEngine(deviceID: deviceID, syncDirectory: resolvedSyncDir)
        // Pull any pending peer updates at startup
        _ = self.syncEngine.pullPeerStates(into: self.db)
    }

    // MARK: - Configuration

    public func updateConfig(_ newConfig: AppConfig) throws {
        self.config = newConfig
        let configURL = appSupportDir.appendingPathComponent("config.json")
        let data = try JSONEncoder().encode(newConfig)
        try data.write(to: configURL, options: [.atomic])

        if let custom = newConfig.customSyncDirectory, !custom.isEmpty {
            let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
            syncEngine.updateSyncDirectory(url)
        } else {
            let icloudRoot = URL(fileURLWithPath: "\(homeDir)/Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            let fallback = FileManager.default.fileExists(atPath: icloudRoot.path)
                ? icloudRoot.appendingPathComponent("MyLinkSync", isDirectory: true)
                : appSupportDir.appendingPathComponent("LocalSyncFallback", isDirectory: true)
            syncEngine.updateSyncDirectory(fallback)
        }
        _ = try? syncEngine.syncNow(db: db)
        notifyChange()
    }

    public func effectiveSearchRoots() -> [String] {
        var roots: [String] = []
        for custom in config.extraSearchRoots {
            let expanded = (custom as NSString).expandingTildeInPath
            if !roots.contains(expanded) { roots.append(expanded) }
        }
        let defaults = [
            "\(homeDir)/Library/Mobile Documents/com~apple~CloudDocs",
            "\(homeDir)/Desktop",
            "\(homeDir)/Documents",
            "\(homeDir)/Downloads",
            "\(homeDir)/Softsyn"
        ]
        for d in defaults where FileManager.default.fileExists(atPath: d) && !roots.contains(d) {
            roots.append(d)
        }
        return roots
    }

    // MARK: - Item Registration & Smart Deduplication (handles renamed/moved files!)

    /// Finds an existing tracked item for a path, URL, UUID, or `mylink://` link without creating one.
    public func lookupExistingItem(_ target: String) -> LinkItem? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct UUID match
        if let byID = db.getItem(byID: trimmed.lowercased()) {
            return healFileLocationIfNeeded(byID)
        }

        // 2. `mylink://open/<id>` or `mylink://show/<id>`
        if trimmed.lowercased().hasPrefix("mylink://"),
           let url = URL(string: trimmed) {
            let candidateID = url.lastPathComponent.lowercased()
            if let byID = db.getItem(byID: candidateID) {
                return healFileLocationIfNeeded(byID)
            }
        }

        let classified = PortablePath.classifyAndNormalize(trimmed)

        // 3. If it's a local file/folder, check xattr, rawURI, portablePath, AND existing bookmarks!
        if let filePath = classified.filePath {
            if FileManager.default.fileExists(atPath: filePath),
               let xattr = fileTracker.readXattrID(at: filePath),
               let byXattr = db.findItem(byXattrID: xattr) {
                return healFileLocationIfNeeded(byXattr, knownCurrentPath: filePath)
            }

            if let byURI = db.findItem(byRawURI: classified.normalizedURI) {
                return healFileLocationIfNeeded(byURI)
            }

            let portable = PortablePath.encode(filePath, homeDir: homeDir)
            if let byPortable = db.findItem(byPortablePath: portable) {
                return healFileLocationIfNeeded(byPortable, knownCurrentPath: filePath)
            }

            // Check if any local bookmark resolves to this exact moved/renamed path!
            if FileManager.default.fileExists(atPath: filePath) {
                let targetStandardPath = URL(fileURLWithPath: filePath).standardizedFileURL.path
                for (itemID, bmData) in db.allBookmarks() {
                    if let (resolved, _) = fileTracker.resolveBookmark(bmData),
                       resolved.path == targetStandardPath,
                       let matchedItem = db.getItem(byID: itemID) {
                        return healFileLocationIfNeeded(matchedItem, knownCurrentPath: targetStandardPath)
                    }
                }
            }
            return nil
        }

        // 4. Non-file URL match
        return db.findItem(byRawURI: classified.normalizedURI)
    }

    /// Registers a file/folder/URL (or returns & updates existing tracked item if already registered).
    @discardableResult
    public func registerOrGetItem(
        target: String,
        preferredTitle: String? = nil,
        sourceApp: String? = nil,
        tags: [String]? = nil,
        notes: String? = nil,
        isPinned: Bool? = nil
    ) throws -> LinkItem {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MyLinkError.invalidInput("路径或 URL 不能为空")
        }

        if var existing = lookupExistingItem(trimmed) {
            var didMutate = false
            if let title = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty,
               !existing.isCustomTitle,
               existing.title != title {
                // Upgrade auto-generated default title when richer app context title arrives
                existing.title = title
                didMutate = true
            }
            if let sourceApp = sourceApp, (existing.sourceApp == nil || existing.sourceApp?.isEmpty == true) {
                existing.sourceApp = sourceApp
                didMutate = true
            }
            if let addTags = tags, !addTags.isEmpty {
                let merged = Array(Set(existing.tags + addTags)).sorted()
                if merged != existing.tags {
                    existing.tags = merged
                    didMutate = true
                }
            }
            if let notes = notes, !notes.isEmpty, existing.notes != notes {
                existing.notes = notes
                didMutate = true
            }
            if let isPinned = isPinned, existing.isPinned != isPinned {
                existing.isPinned = isPinned
                didMutate = true
            }

            if didMutate {
                existing.updatedAt = Date()
                existing.lastAccessedAt = Date()
                existing.updatedByDevice = syncEngine.deviceID
                try db.upsertItem(existing)
                try? syncEngine.pushLocalState(from: db)
                notifyChange()
            }
            return existing
        }

        let classified = PortablePath.classifyAndNormalize(trimmed)
        let newID = UUID().uuidString.lowercased()
        let finalTitle: String = {
            if let t = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                return t
            }
            return classified.defaultTitle
        }()

        var portablePath: String?
        var xattrID: String?
        var fingerprint: String?
        var bookmarkData: Data?

        if let filePath = classified.filePath {
            portablePath = PortablePath.encode(filePath, homeDir: homeDir)
            if FileManager.default.fileExists(atPath: filePath) {
                let fileURL = URL(fileURLWithPath: filePath).standardizedFileURL
                xattrID = fileTracker.ensureXattrID(
                    at: fileURL.path,
                    preferredID: newID,
                    enabled: config.writeExtendedAttributes
                )
                fingerprint = fileTracker.computeFingerprint(at: fileURL.path)
                bookmarkData = fileTracker.createBookmark(for: fileURL)
            }
        }

        let now = Date()
        let item = LinkItem(
            id: newID,
            kind: classified.kind,
            title: finalTitle,
            isCustomTitle: false,
            rawURI: classified.normalizedURI,
            portablePath: portablePath,
            xattrID: xattrID,
            contentFingerprint: fingerprint,
            sourceApp: sourceApp,
            tags: tags?.sorted() ?? [],
            notes: notes ?? "",
            isPinned: isPinned ?? false,
            createdAt: now,
            updatedAt: now,
            lastAccessedAt: now,
            isDeleted: false,
            updatedByDevice: syncEngine.deviceID
        )

        try db.upsertItem(item)
        if let bm = bookmarkData {
            try? db.saveBookmark(itemID: item.id, data: bm)
        }
        try? syncEngine.pushLocalState(from: db)
        notifyChange()
        return item
    }

    public func registerContext(_ ctx: CapturedContext) throws -> LinkItem {
        let target = ctx.filePath ?? ctx.uri
        return try registerOrGetItem(
            target: target,
            preferredTitle: ctx.title,
            sourceApp: ctx.appName
        )
    }

    // MARK: - Automatic File Rename & Move Self-Healing

    /// Verifies and heals a file item's path, title (if not user-customized), bookmark, and sync state
    /// whenever the file has been renamed or moved locally or on another Mac.
    @discardableResult
    public func healFileLocationIfNeeded(_ item: LinkItem, knownCurrentPath: String? = nil) -> LinkItem {
        guard item.kind.isFileSystemItem else { return item }

        let resolvedURL: URL
        var newBookmark: Data?
        var didRelocate = false

        if let knownPath = knownCurrentPath, FileManager.default.fileExists(atPath: knownPath) {
            resolvedURL = URL(fileURLWithPath: knownPath).standardizedFileURL
            let oldPath = URL(string: item.rawURI)?.standardizedFileURL.path
            didRelocate = (oldPath != resolvedURL.path)
            newBookmark = fileTracker.createBookmark(for: resolvedURL)
        } else {
            let cachedBM = db.getBookmark(itemID: item.id)
            guard let res = fileTracker.resolveFileItem(
                item: item,
                cachedBookmark: cachedBM,
                searchRoots: effectiveSearchRoots(),
                homeDir: homeDir
            ) else {
                return item
            }
            resolvedURL = res.resolvedURL
            newBookmark = res.refreshedBookmark
            didRelocate = res.didRelocate
        }

        if let bm = newBookmark {
            try? db.saveBookmark(itemID: item.id, data: bm)
        }

        // Ensure xattr is present on resolved file (e.g. when newly synced to Mac B!)
        let ensuredXattr = fileTracker.ensureXattrID(
            at: resolvedURL.path,
            preferredID: item.xattrID ?? item.id,
            enabled: config.writeExtendedAttributes
        )

        let newPortable = PortablePath.encode(resolvedURL.path, homeDir: homeDir)
        let newRawURI = resolvedURL.absoluteString

        if didRelocate || item.portablePath != newPortable || (ensuredXattr != nil && item.xattrID == nil) {
            var updated = item
            let oldFilename = URL(string: item.rawURI)?.lastPathComponent
            updated.rawURI = newRawURI
            updated.portablePath = newPortable
            if let x = ensuredXattr {
                updated.xattrID = x
            }
            if !updated.isCustomTitle {
                // Automatically track file rename if user hadn't set a custom display title
                if oldFilename == nil || updated.title == oldFilename || updated.title.isEmpty {
                    updated.title = resolvedURL.lastPathComponent
                }
            }
            if let fp = fileTracker.computeFingerprint(at: resolvedURL.path) {
                updated.contentFingerprint = fp
            }
            updated.updatedAt = Date()
            updated.updatedByDevice = syncEngine.deviceID
            try? db.upsertItem(updated)
            try? syncEngine.pushLocalState(from: db)
            notifyChange()
            return updated
        }

        return item
    }

    /// Scans all tracked file items and heals any that were renamed or moved while MyLink wasn't open.
    @discardableResult
    public func healAllTrackedFiles() -> (checked: Int, relocated: Int, missing: Int) {
        let allItems = db.listItems(limit: 5000)
        var checked = 0
        var relocated = 0
        var missing = 0

        for item in allItems where item.kind.isFileSystemItem {
            checked += 1
            let oldURI = item.rawURI
            let healed = healFileLocationIfNeeded(item)
            if healed.rawURI != oldURI {
                relocated += 1
            } else if let path = URL(string: healed.rawURI)?.path,
                      !FileManager.default.fileExists(atPath: path) {
                missing += 1
            }
        }
        return (checked, relocated, missing)
    }

    // MARK: - Item Update & Delete

    @discardableResult
    public func updateItem(
        idOrTarget: String,
        newTitle: String? = nil,
        newRawURI: String? = nil,
        tags: [String]? = nil,
        notes: String? = nil,
        isPinned: Bool? = nil
    ) throws -> LinkItem {
        guard var item = lookupExistingItem(idOrTarget) else {
            throw MyLinkError.itemNotFound(idOrTarget)
        }
        if let newTitle = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !newTitle.isEmpty {
            item.title = newTitle
            item.isCustomTitle = true
        }
        if let newURI = newRawURI?.trimmingCharacters(in: .whitespacesAndNewlines), !newURI.isEmpty {
            let classified = PortablePath.classifyAndNormalize(newURI)
            item.kind = classified.kind
            item.rawURI = classified.normalizedURI
            if let fp = classified.filePath {
                item.portablePath = PortablePath.encode(fp, homeDir: homeDir)
                if FileManager.default.fileExists(atPath: fp),
                   let bm = fileTracker.createBookmark(for: URL(fileURLWithPath: fp)) {
                    try? db.saveBookmark(itemID: item.id, data: bm)
                }
            }
        }
        if let tags = tags {
            item.tags = tags
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if let notes = notes {
            item.notes = notes
        }
        if let isPinned = isPinned {
            item.isPinned = isPinned
        }
        item.updatedAt = Date()
        item.updatedByDevice = syncEngine.deviceID
        try db.upsertItem(item)
        try? syncEngine.pushLocalState(from: db)
        notifyChange()
        return item
    }

    public func deleteItem(idOrTarget: String) throws {
        guard var item = lookupExistingItem(idOrTarget) else {
            throw MyLinkError.itemNotFound(idOrTarget)
        }
        let now = Date()
        item.isDeleted = true
        item.updatedAt = now
        item.updatedByDevice = syncEngine.deviceID
        try db.upsertItem(item)

        // Tombstone all attached edges so peers sync edge removal cleanly
        for var edge in db.edgesForItem(item.id, includeDeleted: false) {
            edge.isDeleted = true
            edge.updatedAt = now
            edge.updatedByDevice = syncEngine.deviceID
            try db.upsertEdge(edge)
        }

        if getHookBuffer()?.itemID == item.id {
            clearHookBuffer()
        }

        try? syncEngine.pushLocalState(from: db)
        notifyChange()
    }

    // MARK: - Link / Unlink / Update Relationship

    @discardableResult
    public func linkItems(
        _ targetA: String,
        _ targetB: String,
        titleA: String? = nil,
        titleB: String? = nil,
        label: String = "",
        notes: String = ""
    ) throws -> (itemA: LinkItem, itemB: LinkItem, edge: LinkEdge) {
        let itemA = try registerOrGetItem(target: targetA, preferredTitle: titleA)
        let itemB = try registerOrGetItem(target: targetB, preferredTitle: titleB)
        guard itemA.id != itemB.id else {
            throw MyLinkError.selfLinkNotAllowed
        }

        let canon = LinkEdge.canonicalID(itemA.id, itemB.id)
        let now = Date()
        var edge: LinkEdge
        if var existing = db.getEdge(byID: canon.id, includeDeleted: true) {
            existing.isDeleted = false
            if !label.isEmpty { existing.label = label }
            if !notes.isEmpty { existing.notes = notes }
            existing.updatedAt = now
            existing.updatedByDevice = syncEngine.deviceID
            edge = existing
        } else {
            edge = LinkEdge(
                itemA: itemA.id,
                itemB: itemB.id,
                label: label,
                notes: notes,
                createdAt: now,
                updatedAt: now,
                isDeleted: false,
                updatedByDevice: syncEngine.deviceID
            )
        }

        try db.upsertEdge(edge)
        try? syncEngine.pushLocalState(from: db)
        notifyChange()
        return (itemA, itemB, edge)
    }

    @discardableResult
    public func updateEdge(itemA: String, itemB: String, label: String, notes: String? = nil) throws -> LinkEdge {
        guard let a = lookupExistingItem(itemA), let b = lookupExistingItem(itemB) else {
            throw MyLinkError.itemNotFound("\(itemA) / \(itemB)")
        }
        let canon = LinkEdge.canonicalID(a.id, b.id)
        guard var edge = db.getEdge(byID: canon.id, includeDeleted: false) else {
            throw MyLinkError.itemNotFound("关联不存在")
        }
        edge.label = label
        if let notes = notes {
            edge.notes = notes
        }
        edge.updatedAt = Date()
        edge.updatedByDevice = syncEngine.deviceID
        try db.upsertEdge(edge)
        try? syncEngine.pushLocalState(from: db)
        notifyChange()
        return edge
    }

    public func unlinkItems(_ targetA: String, _ targetB: String) throws {
        guard let a = lookupExistingItem(targetA), let b = lookupExistingItem(targetB) else {
            throw MyLinkError.itemNotFound("\(targetA) / \(targetB)")
        }
        let canon = LinkEdge.canonicalID(a.id, b.id)
        guard var edge = db.getEdge(byID: canon.id, includeDeleted: false) else {
            return
        }
        edge.isDeleted = true
        edge.updatedAt = Date()
        edge.updatedByDevice = syncEngine.deviceID
        try db.upsertEdge(edge)
        try? syncEngine.pushLocalState(from: db)
        notifyChange()
    }

    // MARK: - Querying Linked Neighbors & Search

    public func linkedNeighbors(for target: String, healFiles: Bool = true) -> (anchor: LinkItem?, neighbors: [LinkedNeighbor]) {
        guard let anchor = lookupExistingItem(target) else {
            return (nil, [])
        }
        let edges = db.edgesForItem(anchor.id, includeDeleted: false)
        var neighbors: [LinkedNeighbor] = []

        for edge in edges {
            guard let otherID = edge.otherItemID(from: anchor.id),
                  var otherItem = db.getItem(byID: otherID, includeDeleted: false) else {
                continue
            }
            if healFiles && otherItem.kind.isFileSystemItem {
                otherItem = healFileLocationIfNeeded(otherItem)
            }
            var resolvedPath: String?
            var exists: Bool?
            if otherItem.kind.isFileSystemItem {
                if let u = URL(string: otherItem.rawURI), u.isFileURL {
                    resolvedPath = u.path
                    exists = FileManager.default.fileExists(atPath: u.path)
                } else if let p = otherItem.portablePath {
                    let decoded = PortablePath.decode(p, homeDir: homeDir)
                    resolvedPath = decoded
                    exists = FileManager.default.fileExists(atPath: decoded)
                }
            }
            neighbors.append(LinkedNeighbor(item: otherItem, edge: edge, resolvedPath: resolvedPath, fileExists: exists))
        }
        return (anchor, neighbors)
    }

    /// Returns 2-hop indirect associations (items linked to neighbors of `anchor`, excluding direct neighbors & `anchor` itself).
    public func secondHopNeighbors(for anchorID: String) -> [LinkItem] {
        let directEdges = db.edgesForItem(anchorID, includeDeleted: false)
        let directIDs = Set(directEdges.compactMap { $0.otherItemID(from: anchorID) })
        var excluded = directIDs
        excluded.insert(anchorID)

        var indirect: [LinkItem] = []
        for neighborID in directIDs {
            for edge in db.edgesForItem(neighborID, includeDeleted: false) {
                if let hop2ID = edge.otherItemID(from: neighborID),
                   !excluded.contains(hop2ID),
                   let item = db.getItem(byID: hop2ID, includeDeleted: false) {
                    excluded.insert(hop2ID)
                    indirect.append(item)
                }
            }
        }
        return indirect
    }

    public func searchItems(query: String? = nil, kind: ItemKind? = nil, pinnedOnly: Bool = false, limit: Int = 300) -> [LinkItem] {
        db.listItems(query: query, kind: kind, pinnedOnly: pinnedOnly, includeDeleted: false, limit: limit)
    }

    // MARK: - Two-Step Hook Buffer ("Copy Link" -> "Hook to Copied Item" across App, CLI, and LaunchBar)

    public func setHookBuffer(item: LinkItem) throws {
        let state = HookBufferState(item: item)
        let data = try JSONEncoder().encode(state)
        try db.setMeta("hook_buffer", value: String(data: data, encoding: .utf8))
        notifyChange()
    }

    public func getHookBuffer() -> HookBufferState? {
        guard let str = db.getMeta("hook_buffer"),
              let data = str.data(using: .utf8),
              let state = try? JSONDecoder().decode(HookBufferState.self, from: data) else {
            return nil
        }
        // Verify item wasn't deleted
        guard db.getItem(byID: state.itemID, includeDeleted: false) != nil else {
            return nil
        }
        return state
    }

    public func clearHookBuffer() {
        try? db.setMeta("hook_buffer", value: nil)
        notifyChange()
    }

    // MARK: - Opening & Revealing Items (with Rename/Move Healing!)

    @discardableResult
    public func openItem(_ idOrTarget: String, revealInFinder: Bool = false) throws -> LinkItem {
        let item: LinkItem
        if let existing = lookupExistingItem(idOrTarget) {
            item = healFileLocationIfNeeded(existing)
        } else {
            item = try registerOrGetItem(target: idOrTarget)
        }

        // Update lastAccessedAt locally
        var touched = item
        touched.lastAccessedAt = Date()
        try? db.upsertItem(touched)

        if item.kind.isFileSystemItem {
            let path: String
            if let u = URL(string: item.rawURI), u.isFileURL {
                path = u.path
            } else if let p = item.portablePath {
                path = PortablePath.decode(p, homeDir: homeDir)
            } else {
                throw MyLinkError.openFailed("无法解析文件路径: \(item.rawURI)")
            }

            guard FileManager.default.fileExists(atPath: path) else {
                throw MyLinkError.openFailed("文件不存在或尚未从云盘下载: \(path)")
            }

            let fileURL = URL(fileURLWithPath: path)
            if revealInFinder {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            } else {
                NSWorkspace.shared.open(fileURL)
            }
            return touched
        }

        // Special handler for Apple Notes CoreData ID deep links (`mylink-note://<coredata-id>`)
        if item.rawURI.hasPrefix("mylink-note://") {
            let noteID = String(item.rawURI.dropFirst("mylink-note://".count)).removingPercentEncoding ?? ""
            openAppleNote(identifier: noteID)
            return touched
        }

        guard let url = URL(string: item.rawURI) else {
            throw MyLinkError.openFailed("无法解析 URL: \(item.rawURI)")
        }
        if !NSWorkspace.shared.open(url) {
            throw MyLinkError.openFailed("系统无法打开此 URL: \(item.rawURI)")
        }
        return touched
    }

    private func openAppleNote(identifier: String) {
        let escaped = identifier.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Notes"
            activate
            show note id "\(escaped)"
        end tell
        """
        if let appleScript = NSAppleScript(source: script) {
            var err: NSDictionary?
            appleScript.executeAndReturnError(&err)
        }
    }

    // MARK: - Sync Helpers

    @discardableResult
    public func syncNow() throws -> SyncStatusSummary {
        let res = try syncEngine.syncNow(db: db)
        let (items, edges) = db.counts()
        let syncPath = syncEngine.currentSyncDirectory.path
        let isICloud = syncPath.contains("/Library/Mobile Documents/")
        let lastSyncTS = db.getMeta("last_synced_at").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        notifyChange()
        return SyncStatusSummary(
            syncDirectory: syncPath,
            isICloudBacked: isICloud,
            deviceID: syncEngine.deviceID,
            deviceName: syncEngine.deviceName,
            peerDeviceFiles: res.peerFiles,
            totalActiveItems: items,
            totalActiveEdges: edges,
            lastSyncedAt: lastSyncTS
        )
    }

    public func syncStatus() -> SyncStatusSummary {
        let syncPath = syncEngine.currentSyncDirectory.path
        let isICloud = syncPath.contains("/Library/Mobile Documents/")
        let (items, edges) = db.counts()
        let peers = (try? FileManager.default.contentsOfDirectory(atPath: syncEngine.devicesDirectoryURL.path))?
            .filter { $0.hasSuffix(".json") }
            .sorted() ?? []
        let lastSyncTS = db.getMeta("last_synced_at").flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        return SyncStatusSummary(
            syncDirectory: syncPath,
            isICloudBacked: isICloud,
            deviceID: syncEngine.deviceID,
            deviceName: syncEngine.deviceName,
            peerDeviceFiles: peers,
            totalActiveItems: items,
            totalActiveEdges: edges,
            lastSyncedAt: lastSyncTS
        )
    }

    private func notifyChange() {
        DistributedNotificationCenter.default().postNotificationName(
            Self.distributedChangeNotification,
            object: syncEngine.deviceID,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
