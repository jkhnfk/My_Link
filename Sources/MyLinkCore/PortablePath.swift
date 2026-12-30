import Foundation

public enum PortablePath {
    public struct RootMapping {
        public let token: String
        public let localPath: String
    }

    public static func currentMappings(homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path) -> [RootMapping] {
        var mappings: [RootMapping] = [
            RootMapping(token: "$ICLOUD", localPath: "\(homeDir)/Library/Mobile Documents/com~apple~CloudDocs"),
            RootMapping(token: "$ICLOUD_CONTAINER", localPath: "\(homeDir)/Library/Mobile Documents"),
            RootMapping(token: "$DROPBOX", localPath: "\(homeDir)/Library/CloudStorage/Dropbox"),
            RootMapping(token: "$DROPBOX_LEGACY", localPath: "\(homeDir)/Dropbox"),
            RootMapping(token: "$ONEDRIVE", localPath: "\(homeDir)/Library/CloudStorage/OneDrive-Personal"),
            RootMapping(token: "$HOME", localPath: homeDir)
        ]

        // Dynamically detect Google Drive or OneDrive CloudStorage mounts
        let cloudStorageDir = "\(homeDir)/Library/CloudStorage"
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: cloudStorageDir) {
            for entry in entries.sorted() {
                let full = "\(cloudStorageDir)/\(entry)"
                if entry.hasPrefix("GoogleDrive-") {
                    mappings.insert(RootMapping(token: "$GDRIVE", localPath: full), at: 2)
                } else if entry.hasPrefix("OneDrive-") && entry != "OneDrive-Personal" {
                    mappings.insert(RootMapping(token: "$ONEDRIVE_ORG", localPath: full), at: 2)
                }
            }
        }
        return mappings
    }

    /// Normalizes macOS firmlink / Cryptex internal paths (e.g. `/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app` -> `/Applications/Safari.app`)
    public static func cleanMacOSSystemPath(_ rawPath: String) -> String {
        var p = (rawPath as NSString).standardizingPath
        let cryptexPrefix = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/"
        if p.hasPrefix(cryptexPrefix) {
            let appName = String(p.dropFirst(cryptexPrefix.count))
            let canonical = "/Applications/\(appName)"
            if FileManager.default.fileExists(atPath: canonical) {
                return canonical
            }
        }
        let dataPrefix = "/System/Volumes/Data/"
        if p.hasPrefix(dataPrefix) {
            let candidate = "/" + String(p.dropFirst(dataPrefix.count))
            if FileManager.default.fileExists(atPath: candidate) {
                p = candidate
            }
        }
        return p
    }

    /// Converts an absolute local file path into a cross-Mac portable token path (e.g. `$ICLOUD/Papers/a.pdf`)
    public static func encode(_ rawPath: String, homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let standardized = cleanMacOSSystemPath(rawPath)
        for mapping in currentMappings(homeDir: homeDir) {
            let root = (mapping.localPath as NSString).standardizingPath
            if standardized == root {
                return mapping.token
            }
            if standardized.hasPrefix(root + "/") {
                let suffix = String(standardized.dropFirst(root.count))
                return mapping.token + suffix
            }
        }
        return standardized
    }

    /// Expands a portable token path (e.g. `$ICLOUD/Papers/a.pdf`) back into an absolute path on the current Mac
    public static func decode(_ portable: String, homeDir: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let mappings = currentMappings(homeDir: homeDir)
        for mapping in mappings {
            if portable == mapping.token {
                return mapping.localPath
            }
            if portable.hasPrefix(mapping.token + "/") {
                let suffix = String(portable.dropFirst(mapping.token.count))
                return mapping.localPath + suffix
            }
        }
        // Cross-compatible fallback for Dropbox legacy vs CloudStorage
        if portable.hasPrefix("$DROPBOX/") {
            let suffix = String(portable.dropFirst("$DROPBOX".count))
            let legacy = "\(homeDir)/Dropbox\(suffix)"
            if FileManager.default.fileExists(atPath: legacy) {
                return legacy
            }
        } else if portable.hasPrefix("$DROPBOX_LEGACY/") {
            let suffix = String(portable.dropFirst("$DROPBOX_LEGACY".count))
            let modern = "\(homeDir)/Library/CloudStorage/Dropbox\(suffix)"
            if FileManager.default.fileExists(atPath: modern) {
                return modern
            }
        }
        return (portable as NSString).expandingTildeInPath
    }

    /// Classifies a URI or file path into `ItemKind` and normalizes it
    public static func classifyAndNormalize(_ input: String) -> (kind: ItemKind, normalizedURI: String, filePath: String?, defaultTitle: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)

        // Check if it looks like a local file path or file:// URL
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let resolved = URL(fileURLWithPath: expanded).standardizedFileURL
            let kind = fileOrFolderKind(for: resolved)
            let name = displayNameForFileURL(resolved)
            return (kind, resolved.absoluteString, resolved.path, name)
        }

        let parsedURL: URL? = URL(string: trimmed) ?? {
            // Handle URLs pasted with unencoded spaces or Unicode characters
            guard trimmed.contains("://") else { return nil }
            let parts = trimmed.components(separatedBy: "://")
            guard parts.count >= 2 else { return nil }
            let schemePart = parts[0]
            let restPart = parts.dropFirst().joined(separator: "://").trimmingCharacters(in: .whitespaces)
            let encodedRest = restPart.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? restPart
            return URL(string: "\(schemePart)://\(encodedRest)")
        }()

        if let url = parsedURL, let scheme = url.scheme?.lowercased() {
            if scheme == "file" {
                let standardized = url.standardizedFileURL
                let kind = fileOrFolderKind(for: standardized)
                let name = displayNameForFileURL(standardized)
                return (kind, standardized.absoluteString, standardized.path, name)
            }

            switch scheme {
            case "http", "https":
                let host = url.host ?? trimmed
                let lastComp = url.lastPathComponent
                let defaultTitle = (!lastComp.isEmpty && lastComp != "/") ? "\(host) — \(lastComp)" : host
                return (.web, trimmed, nil, defaultTitle)
            case "message", "airmail":
                let decoded = trimmed.removingPercentEncoding ?? trimmed
                return (.mail, trimmed, nil, "邮件 (\(decoded.prefix(40)))")
            case "x-devonthink-item", "x-devonthink":
                let idPart = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return (.devonthink, trimmed, nil, "DEVONthink (\(idPart.prefix(12)))")
            case "zotero":
                return (.zotero, trimmed, nil, "Zotero 文献 (\(url.lastPathComponent))")
            case "x-bdsk":
                let rawSpec = url.host ?? (url as NSURL).resourceSpecifier ?? trimmed
                let citeKey = rawSpec.removingPercentEncoding ?? trimmed
                let cleanKey = citeKey.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return (.bibdesk, trimmed, nil, "BibDesk [\(cleanKey)]")
            case "bookends":
                return (.bookends, trimmed, nil, "Bookends (\(url.lastPathComponent))")
            case "notes", "applenotes", "mobilenotes", "mylink-note":
                return (.notes, trimmed, nil, "Apple 备忘录")
            case "obsidian":
                var docName = "Obsidian 笔记"
                if let comps = URLComponents(string: trimmed),
                   let fileParam = comps.queryItems?.first(where: { $0.name == "file" || $0.name == "path" })?.value {
                    docName = (fileParam as NSString).lastPathComponent
                }
                return (.obsidian, trimmed, nil, docName)
            default:
                return (.customURL, trimmed, nil, trimmed)
            }
        }

        // Fallback: treat bare domain or relative path carefully
        if FileManager.default.fileExists(atPath: trimmed) {
            let resolved = URL(fileURLWithPath: trimmed).standardizedFileURL
            let kind = fileOrFolderKind(for: resolved)
            return (kind, resolved.absoluteString, resolved.path, displayNameForFileURL(resolved))
        }

        return (.customURL, trimmed, nil, trimmed)
    }

    private static func fileOrFolderKind(for url: URL) -> ItemKind {
        // Treat .app bundles and macOS document packages (.pages, .rtfd, .key, etc.) as files rather than folders
        if url.pathExtension.lowercased() == "app" {
            return .file
        }
        if let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
            if vals.isPackage == true {
                return .file
            }
            if vals.isDirectory == true {
                return .folder
            }
        }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return (exists && isDir.boolValue) ? .folder : .file
    }

    private static func displayNameForFileURL(_ url: URL) -> String {
        if url.lastPathComponent.isEmpty {
            return url.path
        }
        return url.lastPathComponent
    }
}
