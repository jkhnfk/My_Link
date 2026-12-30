import Foundation

/// Conflict-free multi-Mac sync engine backed by iCloud Drive (or user-selected cloud folder).
///
/// Architecture:
/// - Each Mac has a persistent `deviceID` and EXCLUSIVELY writes to `<SyncRoot>/devices/<deviceID>.json`.
/// - Because no two Macs ever write to the same file in iCloud Drive, file-level write conflicts
///   ("Conflicted Copy") are impossible by design.
/// - Every Mac reads all `<SyncRoot>/devices/*.json` files and merges records into its local SQLite DB
///   via Last-Write-Wins Element-Set CRDT (`updatedAt` + `isDeleted` tombstones).
/// - Also triggers download of evicted `.icloud` placeholder files automatically.
public final class SyncEngine {
    public let deviceID: String
    public let deviceName: String
    private var syncDirectoryURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedFD: Int32 = -1
    private let queue = DispatchQueue(label: "com.mylink.sync-watcher", qos: .utility)

    public init(deviceID: String, deviceName: String? = nil, syncDirectory: URL) {
        self.deviceID = deviceID
        self.deviceName = deviceName ?? Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        self.syncDirectoryURL = syncDirectory

        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(fmt.string(from: date))
        }

        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let str = try? container.decode(String.self) {
                let fmtFrac = ISO8601DateFormatter()
                fmtFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let d = fmtFrac.date(from: str) { return d }
                let fmtStd = ISO8601DateFormatter()
                fmtStd.formatOptions = [.withInternetDateTime]
                if let d = fmtStd.date(from: str) { return d }
            }
            if let ts = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: ts)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format")
        }

        ensureDirectories()
    }

    public var currentSyncDirectory: URL {
        syncDirectoryURL
    }

    public var devicesDirectoryURL: URL {
        syncDirectoryURL.appendingPathComponent("devices", isDirectory: true)
    }

    public var localDeviceFileURL: URL {
        devicesDirectoryURL.appendingPathComponent("\(deviceID).json")
    }

    public func updateSyncDirectory(_ newDirectory: URL) {
        stopWatching()
        self.syncDirectoryURL = newDirectory
        ensureDirectories()
    }

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: devicesDirectoryURL, withIntermediateDirectories: true)
    }

    /// Exports all records authored/last-updated by THIS device (or full snapshot if bootstrapping)
    /// into `<SyncRoot>/devices/<deviceID>.json` atomically.
    public func pushLocalState(from db: SQLiteDatabase) throws {
        ensureDirectories()
        // Include records updated by this device (plus any legacy records with empty updatedByDevice)
        let allItems = db.allItemsForSync()
        let myItems = allItems.filter { $0.updatedByDevice == deviceID || $0.updatedByDevice.isEmpty }
        let allEdges = db.allEdgesForSync()
        let myEdges = allEdges.filter { $0.updatedByDevice == deviceID || $0.updatedByDevice.isEmpty }

        let envelope = DeviceSyncEnvelope(
            schemaVersion: 1,
            deviceID: deviceID,
            deviceName: deviceName,
            exportedAt: Date(),
            items: myItems,
            edges: myEdges
        )

        let data = try encoder.encode(envelope)
        try data.write(to: localDeviceFileURL, options: [.atomic])
    }

    /// Reads all peer `<SyncRoot>/devices/*.json` files, triggers iCloud downloads for `.icloud` stubs,
    /// and merges newer records into the local SQLite database.
    @discardableResult
    public func pullPeerStates(into db: SQLiteDatabase) -> (mergedItems: Int, mergedEdges: Int, peerFiles: [String]) {
        ensureDirectories()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: devicesDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return (0, 0, [])
        }

        var mergedItems = 0
        var mergedEdges = 0
        var peerFiles: [String] = []

        for url in entries {
            let fileName = url.lastPathComponent
            // Trigger download for iCloud evicted placeholder files (`.<name>.json.icloud`)
            if fileName.hasPrefix(".") && fileName.hasSuffix(".icloud") {
                try? fm.startDownloadingUbiquitousItem(at: url)
                continue
            }
            guard fileName.hasSuffix(".json") else { continue }
            peerFiles.append(fileName)

            // Skip re-reading our own file unless our local DB is completely empty (e.g. fresh reinstall)
            let isOwnFile = (fileName == "\(deviceID).json")
            if isOwnFile {
                let (itemCount, edgeCount) = db.counts()
                if itemCount > 0 || edgeCount > 0 {
                    continue
                }
            }

            guard let data = try? Data(contentsOf: url),
                  let envelope = try? decoder.decode(DeviceSyncEnvelope.self, from: data) else {
                continue
            }

            for remoteItem in envelope.items {
                if (try? db.mergeRemoteItem(remoteItem)) == true {
                    mergedItems += 1
                }
            }
            for remoteEdge in envelope.edges {
                if (try? db.mergeRemoteEdge(remoteEdge)) == true {
                    mergedEdges += 1
                }
            }
        }

        try? db.setMeta("last_synced_at", value: String(Date().timeIntervalSince1970))
        return (mergedItems, mergedEdges, peerFiles.sorted())
    }

    /// Performs a full bidirectional sync (pull peers -> push local state).
    @discardableResult
    public func syncNow(db: SQLiteDatabase) throws -> (mergedItems: Int, mergedEdges: Int, peerFiles: [String]) {
        let pulled = pullPeerStates(into: db)
        try pushLocalState(from: db)
        let refreshedPeers = (try? FileManager.default.contentsOfDirectory(atPath: devicesDirectoryURL.path))?
            .filter { $0.hasSuffix(".json") }
            .sorted() ?? pulled.peerFiles
        return (pulled.mergedItems, pulled.mergedEdges, refreshedPeers)
    }

    // MARK: - Live File System Watcher for Incoming iCloud Updates

    public func startWatching(onRemoteChange: @escaping () -> Void) {
        stopWatching()
        ensureDirectories()
        let fd = open(devicesDirectoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFD = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete],
            queue: queue
        )
        source.setEventHandler {
            onRemoteChange()
        }
        source.setCancelHandler {
            close(fd)
        }
        directoryWatcher = source
        source.resume()
    }

    public func stopWatching() {
        if let watcher = directoryWatcher {
            watcher.cancel()
            directoryWatcher = nil
            watchedFD = -1
        }
    }

    deinit {
        stopWatching()
    }
}
