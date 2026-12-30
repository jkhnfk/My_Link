import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import SQLite3

public enum ContextCaptureError: Error, LocalizedError {
    case noTargetApplication
    case nothingCapturable(appName: String, hint: String)

    public var errorDescription: String? {
        switch self {
        case .noTargetApplication:
            return "未检测到当前前台应用窗口"
        case .nothingCapturable(let appName, let hint):
            return "无法从「\(appName)」抓取当前项目：\(hint)"
        }
    }
}

/// Captures the active file, webpage, email, note, or academic reference from the frontmost macOS application.
public final class ContextCapturer {
    /// Bundle IDs of launcher/helper overlays that should be skipped when detecting the user's real working app.
    public static let ignoredOverlayBundleIDs: Set<String> = [
        "com.mylink.app",
        "at.obdev.LaunchBar",
        "com.runningwithcrayons.Alfred",
        "com.raycast.macos",
        "com.apple.Spotlight",
        "com.surteesstudios.Bartender",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui"
    ]

    public init() {}

    // MARK: - Frontmost Working Application Detection

    public func detectTargetApplication(preferredApp: NSRunningApplication? = nil) -> NSRunningApplication? {
        if let preferred = preferredApp,
           !preferred.isTerminated,
           let bid = preferred.bundleIdentifier,
           !Self.ignoredOverlayBundleIDs.contains(bid) {
            return preferred
        }

        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           !Self.ignoredOverlayBundleIDs.contains(bid),
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            return front
        }

        // Fallback: inspect on-screen normal window stack (layer 0) via CoreGraphics to find the topmost real app window
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        if let windowList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] {
            let myPID = ProcessInfo.processInfo.processIdentifier
            for win in windowList {
                guard let layer = win[kCGWindowLayer as String] as? Int, layer == 0,
                      let pid = win[kCGWindowOwnerPID as String] as? pid_t,
                      pid != myPID,
                      let runningApp = NSRunningApplication(processIdentifier: pid),
                      let bid = runningApp.bundleIdentifier,
                      !Self.ignoredOverlayBundleIDs.contains(bid) else {
                    continue
                }
                return runningApp
            }
        }

        return nil
    }

    // MARK: - Main Capture Entrypoint

    public func captureCurrentContext(preferredApp: NSRunningApplication? = nil) throws -> CapturedContext {
        guard let app = detectTargetApplication(preferredApp: preferredApp) else {
            throw ContextCaptureError.noTargetApplication
        }
        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? bundleID

        // 1. App-specific deep integrations
        switch bundleID {
        case "com.apple.finder":
            if let ctx = captureFinder(appName: appName, bundleID: bundleID) { return ctx }

        case "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.kagi.kagimacOS":
            if let ctx = captureSafariFamily(appName: appName, bundleID: bundleID) { return ctx }

        case "com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser",
             "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "org.chromium.Chromium":
            if let ctx = captureChromiumFamily(appName: appName, bundleID: bundleID) { return ctx }

        case "org.mozilla.firefox", "app.zen-browser.zen":
            if let ctx = captureFirefoxFamily(app: app, appName: appName, bundleID: bundleID) { return ctx }

        case "com.apple.mail":
            if let ctx = captureAppleMail(appName: appName, bundleID: bundleID) { return ctx }

        case "it.bloop.airmail2", "it.bloop.airmail.beta11":
            if let ctx = captureAirmail(appName: appName, bundleID: bundleID) { return ctx }

        case "com.apple.Notes":
            if let ctx = captureAppleNotes(appName: appName, bundleID: bundleID) { return ctx }

        case "com.devon-technologies.think", "com.devon-technologies.think3":
            if let ctx = captureDEVONthink(appName: appName, bundleID: bundleID) { return ctx }

        case "edu.ucsd.cs.mmccrack.bibdesk":
            if let ctx = captureBibDesk(appName: appName, bundleID: bundleID) { return ctx }

        case "com.sonnysoftware.bookends2":
            if let ctx = captureBookends(appName: appName, bundleID: bundleID) { return ctx }

        case "org.zotero.zotero":
            if let ctx = captureZotero(app: app, appName: appName, bundleID: bundleID) { return ctx }

        case "md.obsidian":
            if let ctx = captureObsidian(app: app, appName: appName, bundleID: bundleID) { return ctx }

        case "net.sourceforge.skim-app.skim":
            if let ctx = captureSkim(appName: appName, bundleID: bundleID) { return ctx }

        default:
            break
        }

        // 2. Universal macOS Accessibility API (`kAXDocumentAttribute`) — works for Preview, Pages, Word,
        //    CotEditor, TextEdit, VS Code, Cursor, Xcode, Affinity, PDF Expert, and almost all Cocoa/Electron apps!
        if let ctx = captureViaAccessibilityDocument(app: app, appName: appName, bundleID: bundleID) {
            return ctx
        }

        // 3. Universal AppleScript `document 1` path/file fallback
        if !bundleID.isEmpty,
           let ctx = captureViaGenericAppleScriptDocument(appName: appName, bundleID: bundleID) {
            return ctx
        }

        // 4. Fallback: if the current app window has no obtainable document path / URL, return the current App's own bundle path!
        if let rawBundleURL = app.bundleURL?.standardizedFileURL {
            let cleanPath = PortablePath.cleanMacOSSystemPath(rawBundleURL.path)
            let appBundleURL = URL(fileURLWithPath: cleanPath)
            let title = appName.isEmpty ? appBundleURL.lastPathComponent : appName
            return CapturedContext(
                title: title,
                uri: appBundleURL.absoluteString,
                filePath: appBundleURL.path,
                appName: appName,
                bundleID: bundleID
            )
        }

        throw ContextCaptureError.nothingCapturable(appName: appName, hint: "无法定位该应用的安装路径。")
    }

    // MARK: - App-Specific Capturers

    private func captureFinder(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application "Finder"
            set sel to selection
            if (count of sel) > 0 then
                set theItem to item 1 of sel
                set thePath to POSIX path of (theItem as alias)
                set theName to name of theItem
                return theName & "\\n" & thePath
            else if (count of Finder windows) > 0 then
                set theTarget to target of front Finder window
                set thePath to POSIX path of (theTarget as alias)
                set theName to name of theTarget
                return theName & "\\n" & thePath
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2) else { return nil }
        let path = (lines[1] as NSString).standardizingPath
        let url = URL(fileURLWithPath: path).standardizedFileURL
        return CapturedContext(title: lines[0], uri: url.absoluteString, filePath: url.path, appName: appName, bundleID: bundleID)
    }

    private func captureSafariFamily(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            if (count of windows) > 0 then
                set t to name of current tab of front window
                set u to URL of current tab of front window
                return t & "\\n" & u
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let filePath = lines[1].hasPrefix("file://") ? URL(string: lines[1])?.path : nil
        return CapturedContext(title: lines[0], uri: lines[1], filePath: filePath, appName: appName, bundleID: bundleID)
    }

    private func captureChromiumFamily(appName: String, bundleID: String) -> CapturedContext? {
        // Arc and Chrome share `title of active tab of front window` & `URL of active tab of front window`
        let script = """
        tell application id "\(bundleID)"
            if (count of windows) > 0 then
                set t to title of active tab of front window
                set u to URL of active tab of front window
                return t & "\\n" & u
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let filePath = lines[1].hasPrefix("file://") ? URL(string: lines[1])?.path : nil
        return CapturedContext(title: lines[0], uri: lines[1], filePath: filePath, appName: appName, bundleID: bundleID)
    }

    private func captureFirefoxFamily(app: NSRunningApplication, appName: String, bundleID: String) -> CapturedContext? {
        guard AXIsProcessTrusted() else { return nil }
        let appElem = AXUIElementCreateApplication(app.processIdentifier)
        guard let win = copyAXAttribute(appElem, kAXFocusedWindowAttribute) ?? copyAXAttribute(appElem, kAXMainWindowAttribute) else {
            return nil
        }
        let winElem = win as! AXUIElement
        let winTitle = (copyAXAttribute(winElem, kAXTitleAttribute) as? String)?
            .replacingOccurrences(of: " — Mozilla Firefox", with: "")
            .replacingOccurrences(of: " - Mozilla Firefox", with: "") ?? appName

        if let urlStr = findAXURLInHierarchy(winElem, maxDepth: 8), !urlStr.isEmpty {
            return CapturedContext(title: winTitle, uri: urlStr, filePath: nil, appName: appName, bundleID: bundleID)
        }
        return nil
    }

    private func captureAppleMail(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application "Mail"
            set sel to selection
            if (count of sel) > 0 then
                set msg to item 1 of sel
                set subj to subject of msg
                set mid to message id of msg
                return subj & "\\n" & mid
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let rawMsgID = lines[1].trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#[]@!$&'()*+,;=")
        let encodedID = rawMsgID.addingPercentEncoding(withAllowedCharacters: allowed) ?? rawMsgID
        let messageURI = "message://%3C\(encodedID)%3E"
        let title = lines[0].isEmpty ? "无主题邮件" : lines[0]
        return CapturedContext(title: title, uri: messageURI, filePath: nil, appName: appName, bundleID: bundleID)
    }

    private func captureAirmail(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            set msg to selectedMessage
            set subj to subject of msg
            set u to selectedMessageUrl
            return subj & "\\n" & u
        end tell
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        return CapturedContext(title: lines[0].isEmpty ? "Airmail 邮件" : lines[0], uri: lines[1], filePath: nil, appName: appName, bundleID: bundleID)
    }

    private func captureAppleNotes(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application "Notes"
            set sel to selection
            if (count of sel) > 0 then
                set n to item 1 of sel
                return (name of n) & "\\n" & (id of n)
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let encoded = lines[1].addingPercentEncoding(withAllowedCharacters: .urlHostAllowed.union(.urlPathAllowed)) ?? lines[1]
        let uri = "mylink-note://\(encoded)"
        return CapturedContext(title: lines[0].isEmpty ? "备忘录" : lines[0], uri: uri, filePath: nil, appName: appName, bundleID: bundleID)
    }

    private func captureDEVONthink(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            set theRec to missing value
            try
                if (count of think windows) > 0 then
                    set theRec to content record of think window 1
                end if
            end try
            if theRec is missing value then
                set sel to selected records
                if (count of sel) > 0 then
                    set theRec to item 1 of sel
                end if
            end if
            if theRec is not missing value then
                return (name of theRec) & "\\n" & (reference URL of theRec)
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        return CapturedContext(title: lines[0], uri: lines[1], filePath: nil, appName: appName, bundleID: bundleID)
    }

    private func captureBibDesk(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            if (count of documents) > 0 then
                set sel to selection of document 1
                if (count of sel) > 0 then
                    set pub to item 1 of sel
                    set t to value of field "Title" of pub
                    if t is "" then set t to title of pub
                    set ck to cite key of pub
                    return t & "\\n" & ck
                end if
            end if
        end tell
        return ""
        """
        if let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty {
            let cleanTitle = lines[0]
                .replacingOccurrences(of: "{", with: "")
                .replacingOccurrences(of: "}", with: "")
            let encodedKey = lines[1].addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? lines[1]
            let uri = "x-bdsk://\(encodedKey)"
            return CapturedContext(
                title: cleanTitle.isEmpty ? "BibDesk [\(lines[1])]" : cleanTitle,
                uri: uri,
                filePath: nil,
                appName: appName,
                bundleID: bundleID
            )
        }
        return nil
    }

    private func captureBookends(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            if (count of library windows) > 0 then
                set sel to selected publication items of front library window
                if (count of sel) > 0 then
                    set pub to item 1 of sel
                    return (title of pub) & "\\n" & (id of pub)
                end if
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let uri = "bookends://sonnysoftware.com/\(lines[1])"
        return CapturedContext(
            title: lines[0].isEmpty ? "Bookends #\(lines[1])" : lines[0],
            uri: uri,
            filePath: nil,
            appName: appName,
            bundleID: bundleID
        )
    }

    private func captureZotero(app: NSRunningApplication, appName: String, bundleID: String) -> CapturedContext? {
        // Strategy 1: Inspect Accessibility focused UI element / window title in Zotero and match against
        // Zotero's local SQLite database (`~/Zotero/zotero.sqlite` opened immutable read-only).
        var candidateTitle: String?
        if AXIsProcessTrusted() {
            let appElem = AXUIElementCreateApplication(app.processIdentifier)
            if let focused = copyAXAttribute(appElem, kAXFocusedUIElementAttribute) {
                let fElem = focused as! AXUIElement
                if let val = copyAXAttribute(fElem, kAXTitleAttribute) as? String, !val.isEmpty {
                    candidateTitle = val
                } else if let val = copyAXAttribute(fElem, kAXDescriptionAttribute) as? String, !val.isEmpty {
                    candidateTitle = val
                }
            }
            if candidateTitle == nil,
               let win = copyAXAttribute(appElem, kAXFocusedWindowAttribute) ?? copyAXAttribute(appElem, kAXMainWindowAttribute) {
                let wElem = win as! AXUIElement
                if let wTitle = copyAXAttribute(wElem, kAXTitleAttribute) as? String {
                    let cleaned = wTitle
                        .replacingOccurrences(of: " - Zotero", with: "")
                        .replacingOccurrences(of: " — Zotero", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty && cleaned != "Zotero" {
                        candidateTitle = cleaned
                    }
                }
            }
        }

        if let zoteroHit = queryZoteroSQLite(matchingTitle: candidateTitle) {
            return CapturedContext(
                title: zoteroHit.title,
                uri: "zotero://select/library/items/\(zoteroHit.key)",
                filePath: nil,
                appName: appName,
                bundleID: bundleID
            )
        }

        // Strategy 2: Check if clipboard already holds a `zotero://` link recently copied by user
        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           clip.hasPrefix("zotero://") {
            return CapturedContext(
                title: candidateTitle ?? "Zotero 文献 (\(URL(string: clip)?.lastPathComponent ?? ""))",
                uri: clip,
                filePath: nil,
                appName: appName,
                bundleID: bundleID
            )
        }

        return nil
    }

    private func queryZoteroSQLite(matchingTitle: String?) -> (key: String, title: String)? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let zoteroDBPath = "\(home)/Zotero/zotero.sqlite"
        guard FileManager.default.fileExists(atPath: zoteroDBPath) else { return nil }

        // Open with URI `immutable=1` & `SQLITE_OPEN_READONLY` so we NEVER contend with running Zotero locks
        let encodedPath = zoteroDBPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? zoteroDBPath
        let uri = "file:\(encodedPath)?immutable=1"
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db = db else {
            if let h = db { sqlite3_close(h) }
            return nil
        }
        defer { sqlite3_close(db) }

        if let searchTitle = matchingTitle, !searchTitle.isEmpty {
            let sql = """
            SELECT i.key, idv.value
            FROM items i
            JOIN itemData id ON id.itemID = i.itemID
            JOIN fields f ON f.fieldID = id.fieldID AND f.fieldName = 'title'
            JOIN itemDataValues idv ON idv.valueID = id.valueID
            LEFT JOIN deletedItems di ON di.itemID = i.itemID
            WHERE di.itemID IS NULL AND idv.value LIKE ?
            ORDER BY i.clientDateModified DESC
            LIMIT 1;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                let pat = "%\(searchTitle.prefix(80))%"
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(stmt, 1, (pat as NSString).utf8String, -1, transient)
                if sqlite3_step(stmt) == SQLITE_ROW,
                   let kPtr = sqlite3_column_text(stmt, 0),
                   let tPtr = sqlite3_column_text(stmt, 1) {
                    return (String(cString: kPtr), String(cString: tPtr))
                }
            }
        }

        // Fallback: most recently modified/accessed non-attachment item in Zotero library
        let recentSQL = """
        SELECT i.key, idv.value
        FROM items i
        JOIN itemData id ON id.itemID = i.itemID
        JOIN fields f ON f.fieldID = id.fieldID AND f.fieldName = 'title'
        JOIN itemDataValues idv ON idv.valueID = id.valueID
        JOIN itemTypes it ON it.itemTypeID = i.itemTypeID AND it.typeName NOT IN ('attachment', 'note', 'annotation')
        LEFT JOIN deletedItems di ON di.itemID = i.itemID
        WHERE di.itemID IS NULL
        ORDER BY i.clientDateModified DESC
        LIMIT 1;
        """
        var stmt2: OpaquePointer?
        if sqlite3_prepare_v2(db, recentSQL, -1, &stmt2, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt2) }
            if sqlite3_step(stmt2) == SQLITE_ROW,
               let kPtr = sqlite3_column_text(stmt2, 0),
               let tPtr = sqlite3_column_text(stmt2, 1) {
                return (String(cString: kPtr), String(cString: tPtr))
            }
        }
        return nil
    }

    private func captureObsidian(app: NSRunningApplication, appName: String, bundleID: String) -> CapturedContext? {
        // Read Obsidian's `obsidian.json` -> open vault -> `.obsidian/workspace.json` -> `lastOpenFiles[0]`
        // This resolves the exact underlying Markdown file on disk so file rename/move tracking AND iCloud sync work!
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let obsConfigPath = "\(home)/Library/Application Support/obsidian/obsidian.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: obsConfigPath)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let vaults = json["vaults"] as? [String: [String: Any]] {

            // Prefer vault marked `"open": true` with the newest workspace.json modification date
            var bestCandidate: (fileURL: URL, modDate: Date)?
            for (_, vInfo) in vaults {
                guard let vaultPath = vInfo["path"] as? String else { continue }
                let isOpen = (vInfo["open"] as? Bool) ?? false
                let wsPath = "\(vaultPath)/.obsidian/workspace.json"
                guard FileManager.default.fileExists(atPath: wsPath),
                      let wsAttrs = try? FileManager.default.attributesOfItem(atPath: wsPath),
                      let modDate = wsAttrs[.modificationDate] as? Date,
                      let wsData = try? Data(contentsOf: URL(fileURLWithPath: wsPath)),
                      let wsJSON = try? JSONSerialization.jsonObject(with: wsData) as? [String: Any],
                      let lastFiles = wsJSON["lastOpenFiles"] as? [String],
                      let topRelFile = lastFiles.first else {
                    continue
                }
                let fullFileURL = URL(fileURLWithPath: vaultPath).appendingPathComponent(topRelFile).standardizedFileURL
                guard FileManager.default.fileExists(atPath: fullFileURL.path) else { continue }
                let effectiveScoreDate = isOpen ? modDate.addingTimeInterval(10_000_000) : modDate
                if bestCandidate == nil || effectiveScoreDate > bestCandidate!.modDate {
                    bestCandidate = (fullFileURL, effectiveScoreDate)
                }
            }

            if let hit = bestCandidate {
                return CapturedContext(
                    title: hit.fileURL.lastPathComponent,
                    uri: hit.fileURL.absoluteString,
                    filePath: hit.fileURL.path,
                    appName: appName,
                    bundleID: bundleID
                )
            }
        }
        return captureViaAccessibilityDocument(app: app, appName: appName, bundleID: bundleID)
    }

    private func captureSkim(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            if (count of documents) > 0 then
                set p to POSIX path of (file of document 1 as alias)
                set n to name of document 1
                return n & "\\n" & p
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let url = URL(fileURLWithPath: lines[1]).standardizedFileURL
        return CapturedContext(title: lines[0], uri: url.absoluteString, filePath: url.path, appName: appName, bundleID: bundleID)
    }

    // MARK: - Universal Document Path Fallbacks (Accessibility `AXDocument` + Generic AppleScript)

    private func captureViaAccessibilityDocument(
        app: NSRunningApplication,
        appName: String,
        bundleID: String
    ) -> CapturedContext? {
        guard AXIsProcessTrusted() else { return nil }
        let appElem = AXUIElementCreateApplication(app.processIdentifier)

        var candidateWindows: [AXUIElement] = []
        if let focused = copyAXAttribute(appElem, kAXFocusedWindowAttribute) {
            candidateWindows.append(focused as! AXUIElement)
        }
        if let mainWin = copyAXAttribute(appElem, kAXMainWindowAttribute) {
            candidateWindows.append(mainWin as! AXUIElement)
        }
        if let allWins = copyAXAttribute(appElem, kAXWindowsAttribute) as? [AXUIElement] {
            candidateWindows.append(contentsOf: allWins.prefix(4))
        }

        for win in candidateWindows {
            if let docStr = copyAXAttribute(win, kAXDocumentAttribute) as? String, !docStr.isEmpty {
                let winTitle = copyAXAttribute(win, kAXTitleAttribute) as? String
                if let url = URL(string: docStr), url.isFileURL {
                    let std = url.standardizedFileURL
                    let title = (winTitle?.isEmpty == false) ? winTitle! : std.lastPathComponent
                    return CapturedContext(title: title, uri: std.absoluteString, filePath: std.path, appName: appName, bundleID: bundleID)
                } else if docStr.hasPrefix("/") {
                    let std = URL(fileURLWithPath: docStr).standardizedFileURL
                    let title = (winTitle?.isEmpty == false) ? winTitle! : std.lastPathComponent
                    return CapturedContext(title: title, uri: std.absoluteString, filePath: std.path, appName: appName, bundleID: bundleID)
                } else if docStr.contains("://") {
                    return CapturedContext(title: winTitle ?? docStr, uri: docStr, filePath: nil, appName: appName, bundleID: bundleID)
                }
            }
        }
        return nil
    }

    private func captureViaGenericAppleScriptDocument(appName: String, bundleID: String) -> CapturedContext? {
        let script = """
        tell application id "\(bundleID)"
            if (count of documents) > 0 then
                set d to document 1
                set n to name of d
                try
                    set p to path of d
                    if p is not missing value and p is not "" then
                        return n & "\\n" & p
                    end if
                end try
                try
                    set f to file of d
                    if f is not missing value then
                        set p2 to POSIX path of (f as alias)
                        return n & "\\n" & p2
                    end if
                end try
            end if
        end tell
        return ""
        """
        guard let lines = runAppleScriptLines(script, expectedCount: 2), !lines[1].isEmpty else { return nil }
        let rawPath = lines[1]
        if rawPath.hasPrefix("file://"), let u = URL(string: rawPath) {
            let std = u.standardizedFileURL
            return CapturedContext(title: lines[0].isEmpty ? std.lastPathComponent : lines[0], uri: std.absoluteString, filePath: std.path, appName: appName, bundleID: bundleID)
        }
        let std = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: std.path) else { return nil }
        return CapturedContext(
            title: lines[0].isEmpty ? std.lastPathComponent : lines[0],
            uri: std.absoluteString,
            filePath: std.path,
            appName: appName,
            bundleID: bundleID
        )
    }

    // MARK: - AppleScript & Accessibility Helpers

    private func runAppleScriptLines(_ source: String, expectedCount: Int) -> [String]? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var err: NSDictionary?
        let desc = script.executeAndReturnError(&err)
        guard err == nil, let str = desc.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else {
            return nil
        }
        let parts = str.components(separatedBy: "\n")
        guard parts.count >= expectedCount else { return nil }
        return parts
    }

    private func copyAXAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success, let unwrapped = value else { return nil }
        return unwrapped
    }

    private func findAXURLInHierarchy(_ element: AXUIElement, maxDepth: Int) -> String? {
        if maxDepth <= 0 { return nil }
        if let urlObj = copyAXAttribute(element, kAXURLAttribute) {
            if let u = urlObj as? URL { return u.absoluteString }
            if let s = urlObj as? String, !s.isEmpty { return s }
        }
        if let role = copyAXAttribute(element, kAXRoleAttribute) as? String,
           role == "AXTextField",
           let val = copyAXAttribute(element, kAXValueAttribute) as? String,
           (val.hasPrefix("https://") || val.hasPrefix("http://")) {
            return val
        }
        if let children = copyAXAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children.prefix(25) {
                if let hit = findAXURLInHierarchy(child, maxDepth: maxDepth - 1) {
                    return hit
                }
            }
        }
        return nil
    }
}
