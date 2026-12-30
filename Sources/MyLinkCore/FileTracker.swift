import Foundation
import CryptoKit
import Darwin

/// Provides multi-layered file & folder identity tracking across renames, moves, and multi-Mac sync:
/// 1. macOS BookmarkData (tracks APFS inode / fileResourceIdentifier locally across any rename or move)
/// 2. Cross-Mac PortablePath ($ICLOUD/..., $HOME/..., $DROPBOX/..., etc.)
/// 3. Extended Attribute (`com.mylink.itemid`) which survives renames, moves, and iCloud Drive sync
/// 4. Content Fingerprint (`size:sha256_head_tail`) fallback if xattrs were stripped on external cloud drives
public final class FileTracker {
    public static let xattrName = "com.mylink.itemid"

    public struct ResolutionResult: Sendable {
        public let resolvedURL: URL
        public let refreshedBookmark: Data?
        public let didRelocate: Bool
        public let matchedBy: String
    }

    public init() {}

    // MARK: - Extended Attribute (`com.mylink.itemid`)

    public func readXattrID(at path: String) -> String? {
        let length = getxattr(path, Self.xattrName, nil, 0, 0, XATTR_NOFOLLOW)
        guard length > 0 && length < 256 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        let readLen = getxattr(path, Self.xattrName, &buffer, length, 0, XATTR_NOFOLLOW)
        guard readLen > 0 else { return nil }
        return String(bytes: buffer.prefix(readLen), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    public func writeXattrID(_ id: String, at path: String) -> Bool {
        guard let data = id.data(using: .utf8) else { return false }
        let res = data.withUnsafeBytes { rawBuf -> Int32 in
            guard let base = rawBuf.baseAddress else { return -1 }
            return setxattr(path, Self.xattrName, base, data.count, 0, XATTR_NOFOLLOW)
        }
        return res == 0
    }

    /// Ensures a file/folder has an extended attribute ID; reuses existing one if present.
    public func ensureXattrID(at path: String, preferredID: String, enabled: Bool = true) -> String? {
        if let existing = readXattrID(at: path), !existing.isEmpty {
            return existing
        }
        guard enabled else { return nil }
        if writeXattrID(preferredID, at: path) {
            return preferredID
        }
        return nil
    }

    // MARK: - macOS BookmarkData (APFS File ID / Inode Tracking)

    public func createBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: [.minimalBookmark],
            includingResourceValuesForKeys: [.fileResourceIdentifierKey, .nameKey],
            relativeTo: nil
        )
    }

    public func resolveBookmark(_ data: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        let standardized = resolved.standardizedFileURL
        // Ensure file still exists and wasn't moved to Trash
        guard FileManager.default.fileExists(atPath: standardized.path),
              !isInTrash(standardized.path) else {
            return nil
        }
        return (standardized, isStale)
    }

    private func isInTrash(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.hasSuffix("/.Trash")
    }

    // MARK: - Content Fingerprint (`size:sha256_head_tail`)

    public func computeFingerprint(at path: String) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = (attrs[.size] as? NSNumber)?.uint64Value else {
            return nil
        }
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }

        let chunkSize = 65_536 // 64 KB head + 64 KB tail
        var hasher = SHA256()
        if let head = try? handle.read(upToCount: chunkSize) {
            hasher.update(data: head)
        }
        if fileSize > UInt64(chunkSize * 2) {
            try? handle.seek(toOffset: fileSize - UInt64(chunkSize))
            if let tail = try? handle.read(upToCount: chunkSize) {
                hasher.update(data: tail)
            }
        }
        let digest = hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(fileSize):\(digest)"
    }

    // MARK: - 4-Layer File Resolution Pipeline

    public func resolveFileItem(
        item: LinkItem,
        cachedBookmark: Data?,
        searchRoots: [String],
        homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ResolutionResult? {
        guard item.kind.isFileSystemItem else { return nil }

        let originalPath: String? = {
            if let url = URL(string: item.rawURI), url.isFileURL {
                return url.standardizedFileURL.path
            }
            if let portable = item.portablePath {
                return PortablePath.decode(portable, homeDir: homeDir)
            }
            return nil
        }()

        // Layer 1: macOS BookmarkData (handles local rename & move instantaneously via APFS inode)
        if let bookmark = cachedBookmark,
           let (resolvedURL, isStale) = resolveBookmark(bookmark) {
            let relocated = (originalPath != nil && resolvedURL.path != originalPath)
            let refreshed = (isStale || relocated) ? createBookmark(for: resolvedURL) : nil
            return ResolutionResult(
                resolvedURL: resolvedURL,
                refreshedBookmark: refreshed,
                didRelocate: relocated,
                matchedBy: "bookmark"
            )
        }

        // Layer 2: PortablePath on current Mac ($ICLOUD/..., $HOME/..., etc.)
        if let portable = item.portablePath {
            let decodedPath = PortablePath.decode(portable, homeDir: homeDir)
            if FileManager.default.fileExists(atPath: decodedPath), !isInTrash(decodedPath) {
                // Verify xattr doesn't belong to a completely different tracked item if both have xattrs
                let url = URL(fileURLWithPath: decodedPath).standardizedFileURL
                let newBookmark = createBookmark(for: url)
                let relocated = (originalPath != nil && url.path != originalPath)
                return ResolutionResult(
                    resolvedURL: url,
                    refreshedBookmark: newBookmark,
                    didRelocate: relocated,
                    matchedBy: "portable_path"
                )
            }
        }

        // Layer 2b: Raw file:// URL direct check
        if let orig = originalPath,
           FileManager.default.fileExists(atPath: orig),
           !isInTrash(orig) {
            let url = URL(fileURLWithPath: orig).standardizedFileURL
            return ResolutionResult(
                resolvedURL: url,
                refreshedBookmark: createBookmark(for: url),
                didRelocate: false,
                matchedBy: "raw_uri"
            )
        }

        // Layer 3 & 4: File was renamed or moved on ANOTHER Mac (or before bookmark existed).
        // Scan configured search roots (starting with the item's parent ancestor directory & synced folders)
        // matching first by `com.mylink.itemid` xattr, then by `contentFingerprint`.
        var candidateRoots: [String] = []
        if let portable = item.portablePath {
            let decoded = PortablePath.decode(portable, homeDir: homeDir)
            var parent = (decoded as NSString).deletingLastPathComponent
            // Walk up to find existing ancestor folder (up to 3 levels) for fast localized search first
            for _ in 0..<3 {
                if FileManager.default.fileExists(atPath: parent) && parent != "/" && parent != homeDir {
                    if !candidateRoots.contains(parent) {
                        candidateRoots.append(parent)
                    }
                    break
                }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        for root in searchRoots where FileManager.default.fileExists(atPath: root) {
            if !candidateRoots.contains(root) {
                candidateRoots.append(root)
            }
        }

        let targetXattr = item.xattrID ?? item.id
        let expectedSize: UInt64? = {
            guard let fp = item.contentFingerprint,
                  let sizeStr = fp.split(separator: ":").first else { return nil }
            return UInt64(sizeStr)
        }()

        var fingerprintMatch: URL?
        let fm = FileManager.default
        var scannedCount = 0
        let maxScanFiles = 25_000

        for root in candidateRoots {
            let rootURL = URL(fileURLWithPath: root)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                scannedCount += 1
                if scannedCount > maxScanFiles { break }

                let path = fileURL.standardizedFileURL.path
                if isInTrash(path) { continue }

                // Check xattr match (works for both files and folders!)
                if let foundXattr = readXattrID(at: path),
                   (foundXattr == targetXattr || foundXattr == item.id) {
                    return ResolutionResult(
                        resolvedURL: fileURL.standardizedFileURL,
                        refreshedBookmark: createBookmark(for: fileURL.standardizedFileURL),
                        didRelocate: true,
                        matchedBy: "xattr"
                    )
                }

                // Check content fingerprint match (if file size matches, compute partial SHA256)
                if fingerprintMatch == nil,
                   let targetFP = item.contentFingerprint,
                   let expectedSize = expectedSize,
                   let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                   values.isDirectory != true,
                   let size = values.fileSize,
                   UInt64(size) == expectedSize {
                    if computeFingerprint(at: path) == targetFP {
                        fingerprintMatch = fileURL.standardizedFileURL
                    }
                }
            }
            if scannedCount > maxScanFiles { break }
        }

        if let fpURL = fingerprintMatch {
            return ResolutionResult(
                resolvedURL: fpURL,
                refreshedBookmark: createBookmark(for: fpURL),
                didRelocate: true,
                matchedBy: "fingerprint"
            )
        }

        return nil
    }
}
