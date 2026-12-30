import Foundation

public enum ItemKind: String, Codable, CaseIterable, Sendable {
    case file = "file"
    case folder = "folder"
    case web = "web"
    case mail = "mail"
    case devonthink = "devonthink"
    case zotero = "zotero"
    case bibdesk = "bibdesk"
    case bookends = "bookends"
    case notes = "notes"
    case obsidian = "obsidian"
    case customURL = "custom_url"

    public var displayName: String {
        switch self {
        case .file: return "文件"
        case .folder: return "文件夹"
        case .web: return "网页"
        case .mail: return "邮件"
        case .devonthink: return "DEVONthink"
        case .zotero: return "Zotero"
        case .bibdesk: return "BibDesk"
        case .bookends: return "Bookends"
        case .notes: return "备忘录"
        case .obsidian: return "Obsidian"
        case .customURL: return "应用链接"
        }
    }

    public var systemImage: String {
        switch self {
        case .file: return "doc.fill"
        case .folder: return "folder.fill"
        case .web: return "globe"
        case .mail: return "envelope.fill"
        case .devonthink: return "tray.full.fill"
        case .zotero: return "books.vertical.fill"
        case .bibdesk: return "graduationcap.fill"
        case .bookends: return "book.closed.fill"
        case .notes: return "note.text"
        case .obsidian: return "sparkles.rectangle.stack.fill"
        case .customURL: return "link"
        }
    }

    public var isFileSystemItem: Bool {
        self == .file || self == .folder
    }
}

public struct LinkItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: ItemKind
    public var title: String
    public var isCustomTitle: Bool
    /// Primary URI (file:///..., https://..., message://..., x-devonthink-item://..., zotero://..., x-bdsk://..., etc.)
    public var rawURI: String
    /// Cross-Mac portable representation for file paths (e.g. $ICLOUD/Docs/a.pdf, $HOME/Desktop/b.md)
    public var portablePath: String?
    /// Extended attribute UUID stored in `com.mylink.itemid` on files/folders
    public var xattrID: String?
    /// Lightweight file fingerprint (`size:head_tail_sha256`) for recovery when xattrs are stripped
    public var contentFingerprint: String?
    /// Originating application name or bundle identifier
    public var sourceApp: String?
    public var tags: [String]
    public var notes: String
    public var isPinned: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var lastAccessedAt: Date
    /// Tombstone flag for conflict-free cross-Mac deletion sync
    public var isDeleted: Bool
    /// Last device ID that updated this record
    public var updatedByDevice: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        kind: ItemKind,
        title: String,
        isCustomTitle: Bool = false,
        rawURI: String,
        portablePath: String? = nil,
        xattrID: String? = nil,
        contentFingerprint: String? = nil,
        sourceApp: String? = nil,
        tags: [String] = [],
        notes: String = "",
        isPinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastAccessedAt: Date = Date(),
        isDeleted: Bool = false,
        updatedByDevice: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.isCustomTitle = isCustomTitle
        self.rawURI = rawURI
        self.portablePath = portablePath
        self.xattrID = xattrID
        self.contentFingerprint = contentFingerprint
        self.sourceApp = sourceApp
        self.tags = tags
        self.notes = notes
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastAccessedAt = lastAccessedAt
        self.isDeleted = isDeleted
        self.updatedByDevice = updatedByDevice
    }

    /// Permanent MyLink deep URL that resolves renamed/moved files automatically
    public var permanentURL: String {
        "mylink://open/\(id)"
    }

    /// MyLink inspector URL to view this item's graph in MyLink.app
    public var inspectURL: String {
        "mylink://show/\(id)"
    }

    /// Markdown link using permanent URL for local files (survives rename/move!) or direct URI for web/app URLs
    public var markdownLink: String {
        let escapedTitle = title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        if kind.isFileSystemItem {
            return "[\(escapedTitle)](\(permanentURL))"
        } else {
            return "[\(escapedTitle)](\(rawURI))"
        }
    }

    /// Markdown link explicitly using `mylink://open/<id>` regardless of item type
    public var universalMarkdownLink: String {
        let escapedTitle = title.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[\(escapedTitle)](\(permanentURL))"
    }
}

public struct LinkEdge: Codable, Identifiable, Equatable, Hashable, Sendable {
    /// Deterministic canonical ID `minID__maxID` so linking A<->B on two Macs simultaneously merges cleanly
    public var id: String
    public var itemAID: String
    public var itemBID: String
    /// Optional relationship label (e.g. "引用", "附件", "笔记", "邮件沟通")
    public var label: String
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool
    public var updatedByDevice: String

    public static func canonicalID(_ a: String, _ b: String) -> (id: String, first: String, second: String) {
        if a <= b {
            return ("\(a)__\(b)", a, b)
        } else {
            return ("\(b)__\(a)", b, a)
        }
    }

    public init(
        itemA: String,
        itemB: String,
        label: String = "",
        notes: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        isDeleted: Bool = false,
        updatedByDevice: String = ""
    ) {
        let canon = Self.canonicalID(itemA, itemB)
        self.id = canon.id
        self.itemAID = canon.first
        self.itemBID = canon.second
        self.label = label
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
        self.updatedByDevice = updatedByDevice
    }

    public func otherItemID(from itemID: String) -> String? {
        if itemAID == itemID { return itemBID }
        if itemBID == itemID { return itemAID }
        return nil
    }
}

public struct LinkedNeighbor: Codable, Identifiable, Equatable, Sendable {
    public var id: String { edge.id }
    public var item: LinkItem
    public var edge: LinkEdge
    public var resolvedPath: String?
    public var fileExists: Bool?

    public init(item: LinkItem, edge: LinkEdge, resolvedPath: String? = nil, fileExists: Bool? = nil) {
        self.item = item
        self.edge = edge
        self.resolvedPath = resolvedPath
        self.fileExists = fileExists
    }
}

public struct CapturedContext: Codable, Equatable, Sendable {
    public var title: String
    public var uri: String
    public var filePath: String?
    public var appName: String
    public var bundleID: String

    public init(title: String, uri: String, filePath: String? = nil, appName: String, bundleID: String) {
        self.title = title
        self.uri = uri
        self.filePath = filePath
        self.appName = appName
        self.bundleID = bundleID
    }
}

public struct HookBufferState: Codable, Equatable, Sendable {
    public var itemID: String
    public var title: String
    public var rawURI: String
    public var kind: ItemKind
    public var copiedAt: Date

    public init(item: LinkItem, copiedAt: Date = Date()) {
        self.itemID = item.id
        self.title = item.title
        self.rawURI = item.rawURI
        self.kind = item.kind
        self.copiedAt = copiedAt
    }
}

public struct DeviceSyncEnvelope: Codable, Sendable {
    public var schemaVersion: Int
    public var deviceID: String
    public var deviceName: String
    public var exportedAt: Date
    public var items: [LinkItem]
    public var edges: [LinkEdge]

    public init(
        schemaVersion: Int = 1,
        deviceID: String,
        deviceName: String,
        exportedAt: Date = Date(),
        items: [LinkItem],
        edges: [LinkEdge]
    ) {
        self.schemaVersion = schemaVersion
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.exportedAt = exportedAt
        self.items = items
        self.edges = edges
    }
}

public struct SyncStatusSummary: Codable, Sendable {
    public var syncDirectory: String
    public var isICloudBacked: Bool
    public var deviceID: String
    public var deviceName: String
    public var peerDeviceFiles: [String]
    public var totalActiveItems: Int
    public var totalActiveEdges: Int
    public var lastSyncedAt: Date?

    public init(
        syncDirectory: String,
        isICloudBacked: Bool,
        deviceID: String,
        deviceName: String,
        peerDeviceFiles: [String],
        totalActiveItems: Int,
        totalActiveEdges: Int,
        lastSyncedAt: Date?
    ) {
        self.syncDirectory = syncDirectory
        self.isICloudBacked = isICloudBacked
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.peerDeviceFiles = peerDeviceFiles
        self.totalActiveItems = totalActiveItems
        self.totalActiveEdges = totalActiveEdges
        self.lastSyncedAt = lastSyncedAt
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var customSyncDirectory: String?
    public var extraSearchRoots: [String]
    public var hotKeyCode: UInt32
    public var hotKeyModifiers: UInt32
    public var writeExtendedAttributes: Bool

    /// Default hotkey: Control + Option + Space (keyCode 49, controlKey 4096 + optionKey 2048 = 6144)
    public init(
        customSyncDirectory: String? = nil,
        extraSearchRoots: [String] = [],
        hotKeyCode: UInt32 = 49,
        hotKeyModifiers: UInt32 = 6144,
        writeExtendedAttributes: Bool = true
    ) {
        self.customSyncDirectory = customSyncDirectory
        self.extraSearchRoots = extraSearchRoots
        self.hotKeyCode = hotKeyCode
        self.hotKeyModifiers = hotKeyModifiers
        self.writeExtendedAttributes = writeExtendedAttributes
    }
}
