import XCTest
@testable import MyLinkCore

final class MyLinkTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyLinkTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot = tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testURLClassificationAndCrossMacPortablePaths() {
        let homeA = "/Users/alice"
        let homeB = "/Users/bob"

        let icloudPathA = "\(homeA)/Library/Mobile Documents/com~apple~CloudDocs/Research/paper.pdf"
        let encoded = PortablePath.encode(icloudPathA, homeDir: homeA)
        XCTAssertEqual(encoded, "$ICLOUD/Research/paper.pdf")

        let decodedOnB = PortablePath.decode(encoded, homeDir: homeB)
        XCTAssertEqual(decodedOnB, "\(homeB)/Library/Mobile Documents/com~apple~CloudDocs/Research/paper.pdf")

        XCTAssertEqual(PortablePath.classifyAndNormalize("https://hookproductivity.com").kind, .web)
        XCTAssertEqual(PortablePath.classifyAndNormalize("message://%3Cabc123@mail.gmail.com%3E").kind, .mail)
        XCTAssertEqual(PortablePath.classifyAndNormalize("x-devonthink-item://12345678-ABCD").kind, .devonthink)
        XCTAssertEqual(PortablePath.classifyAndNormalize("zotero://select/library/items/9XYZ1234").kind, .zotero)
        XCTAssertEqual(PortablePath.classifyAndNormalize("x-bdsk:// Vaswani2017").kind, .bibdesk)
        XCTAssertEqual(PortablePath.classifyAndNormalize("mylink-note://x-coredata%3A%2F%2F123").kind, .notes)
        XCTAssertEqual(PortablePath.classifyAndNormalize("obsidian://open?vault=Notes&file=Daily.md").kind, .obsidian)

        // Verify .app bundles are classified as launchable .file items rather than plain folders
        let fakeApp = tempRoot.appendingPathComponent("DemoApp.app", isDirectory: true)
        try? FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        let appClassified = PortablePath.classifyAndNormalize(fakeApp.path)
        XCTAssertEqual(appClassified.kind, .file)
        XCTAssertEqual(appClassified.filePath, fakeApp.standardizedFileURL.path)
    }

    func testFallbackToAppPathWhenNoDocumentOpen() throws {
        // Test against a guaranteed running background/system GUI app with no AppleScript document (e.g. loginwindow / Dock / Finder / SystemUIServer)
        let capturer = ContextCapturer()
        let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        if let dockApp = dockApp {
            let ctx = try capturer.captureCurrentContext(preferredApp: dockApp)
            XCTAssertNotNil(ctx.filePath)
            XCTAssertTrue(ctx.filePath!.hasSuffix(".app"), "Expected .app bundle path fallback, got \(String(describing: ctx.filePath))")
        }
    }

    func testFullCRUDAndTwoHopDiscovery() throws {
        let appSupport = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let syncDir = tempRoot.appendingPathComponent("Sync", isDirectory: true)
        let store = try MyLinkStore(appSupportDirectory: appSupport, overrideSyncDirectory: syncDir, homeDir: tempRoot.path)

        let docURL = tempRoot.appendingPathComponent("notes.md")
        try "# Project Notes".write(to: docURL, atomically: true, encoding: .utf8)

        let mailURI = "message://%3Cproject-kickoff@company.com%3E"
        let dtURI = "x-devonthink-item://AAAA-BBBB-CCCC"
        let zoteroURI = "zotero://select/library/items/KEY9988"

        // Create & Link: notes.md <-> mail (with label), mail <-> devonthink, notes.md <-> zotero
        let link1 = try store.linkItems(docURL.path, mailURI, titleB: "项目启动邮件", label: "邮件背景")
        _ = try store.linkItems(mailURI, dtURI, titleB: "DEVONthink 归档资料", label: "归档")
        let link3 = try store.linkItems(docURL.path, zoteroURI, titleB: "Attention Is All You Need", label: "核心文献")

        // Query neighbors of notes.md
        let query1 = store.linkedNeighbors(for: docURL.path)
        XCTAssertEqual(query1.anchor?.id, link1.itemA.id)
        XCTAssertEqual(query1.neighbors.count, 2)

        // Verify 2-hop discovery: notes.md -> mail -> devonthink
        let hop2 = store.secondHopNeighbors(for: link1.itemA.id)
        XCTAssertEqual(hop2.count, 1)
        XCTAssertEqual(hop2.first?.rawURI, dtURI)

        // Update item title, tags, notes, pin & edge label
        let updatedDoc = try store.updateItem(
            idOrTarget: link1.itemA.id,
            newTitle: "2026 核心研究笔记",
            tags: ["AI", "2026"],
            notes: "重要主文档",
            isPinned: true
        )
        XCTAssertEqual(updatedDoc.title, "2026 核心研究笔记")
        XCTAssertTrue(updatedDoc.isCustomTitle)
        XCTAssertTrue(updatedDoc.isPinned)
        XCTAssertEqual(updatedDoc.tags, ["AI", "2026"])

        let updatedEdge = try store.updateEdge(itemA: link1.itemA.id, itemB: link3.itemB.id, label: "精读文献")
        XCTAssertEqual(updatedEdge.label, "精读文献")

        // Lookup via permanent `mylink://open/<id>` URL
        let viaPerm = store.lookupExistingItem(updatedDoc.permanentURL)
        XCTAssertEqual(viaPerm?.id, updatedDoc.id)

        // Unlink notes.md <-> zotero
        try store.unlinkItems(docURL.path, zoteroURI)
        XCTAssertEqual(store.linkedNeighbors(for: docURL.path).neighbors.count, 1)

        // Delete mail item -> removes remaining link from notes.md too
        try store.deleteItem(idOrTarget: mailURI)
        XCTAssertNil(store.lookupExistingItem(mailURI))
        XCTAssertEqual(store.linkedNeighbors(for: docURL.path).neighbors.count, 0)
    }

    func testFileRenameAndMoveStabilityLocallyAndAcrossMacs() throws {
        let homeDir = tempRoot.appendingPathComponent("Home", isDirectory: true)
        let workspaceDir = homeDir.appendingPathComponent("Documents/Drafts", isDirectory: true)
        let archiveDir = homeDir.appendingPathComponent("Documents/Published/2026/Final", isDirectory: true)
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)

        let syncDir = tempRoot.appendingPathComponent("SharedICloudSync", isDirectory: true)
        let storeMacA = try MyLinkStore(
            appSupportDirectory: tempRoot.appendingPathComponent("MacA_Support"),
            overrideSyncDirectory: syncDir,
            homeDir: homeDir.path
        )

        // 1. Create file and link it to a BibDesk entry
        let originalFile = workspaceDir.appendingPathComponent("manuscript_v1.tex")
        try "\\section{Introduction}\nDeep associative links across macOS.".write(to: originalFile, atomically: true, encoding: .utf8)

        let bibURI = "x-bdsk:// Bush1945Memex".replacingOccurrences(of: " ", with: "")
        let linked = try storeMacA.linkItems(originalFile.path, bibURI, titleB: "As We May Think (1945)")
        let trackedFileID = linked.itemA.id

        // Verify xattr was written
        XCTAssertEqual(storeMacA.fileTracker.readXattrID(at: originalFile.path), trackedFileID)

        // 2. Rename AND move the file to a deeply nested folder outside Drafts
        let movedAndRenamedFile = archiveDir.appendingPathComponent("memex_survey_camera_ready.tex")
        try FileManager.default.moveItem(at: originalFile, to: movedAndRenamedFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalFile.path))

        // 3. Query from the BibDesk side -> Mac A heals via BookmarkData automatically!
        let fromBib = storeMacA.linkedNeighbors(for: bibURI)
        XCTAssertEqual(fromBib.neighbors.count, 1)
        XCTAssertEqual(fromBib.neighbors.first?.resolvedPath, movedAndRenamedFile.standardizedFileURL.path)
        XCTAssertEqual(fromBib.neighbors.first?.item.title, "memex_survey_camera_ready.tex")

        // Also querying directly by the NEW moved path finds the exact existing item & links!
        let fromNewPath = storeMacA.linkedNeighbors(for: movedAndRenamedFile.path)
        XCTAssertEqual(fromNewPath.anchor?.id, trackedFileID)
        XCTAssertEqual(fromNewPath.neighbors.first?.item.rawURI, bibURI)

        // 4. Simulate Mac B (NO local BookmarkData!) where file was moved again before sync path updated
        var cfgB = AppConfig()
        cfgB.extraSearchRoots = [homeDir.appendingPathComponent("Documents").path]

        let movedAgainOnCloud = homeDir.appendingPathComponent("Documents/ relocated_without_bookmark.tex")
        try FileManager.default.moveItem(at: movedAndRenamedFile, to: movedAgainOnCloud)

        let storeMacB = try MyLinkStore(
            appSupportDirectory: tempRoot.appendingPathComponent("MacB_Support"),
            overrideSyncDirectory: syncDir,
            homeDir: homeDir.path
        )
        try storeMacB.updateConfig(cfgB)
        // Re-point sync dir after updateConfig
        storeMacB.syncEngine.updateSyncDirectory(syncDir)
        _ = try storeMacB.syncNow()

        // Mac B has zero BookmarkData, and portablePath still points to `memex_survey_camera_ready.tex`,
        // yet Mac B resolves `relocated_without_bookmark.tex` via xattr/fingerprint scan!
        let resolvedOnMacB = storeMacB.linkedNeighbors(for: bibURI)
        XCTAssertEqual(resolvedOnMacB.neighbors.count, 1)
        XCTAssertEqual(resolvedOnMacB.neighbors.first?.resolvedPath, movedAgainOnCloud.standardizedFileURL.path)
    }

    func testConflictFreeConcurrentMultiMacSync() throws {
        let sharedICloudSync = tempRoot.appendingPathComponent("ICloudDrive_MyLinkSync", isDirectory: true)

        let macA = try MyLinkStore(
            appSupportDirectory: tempRoot.appendingPathComponent("MacA"),
            overrideSyncDirectory: sharedICloudSync,
            homeDir: tempRoot.path
        )
        let macB = try MyLinkStore(
            appSupportDirectory: tempRoot.appendingPathComponent("MacB"),
            overrideSyncDirectory: sharedICloudSync,
            homeDir: tempRoot.path
        )

        // Concurrent independent writes on Mac A and Mac B
        let pairA = try macA.linkItems(
            "https://arxiv.org/abs/1706.03762",
            "zotero://select/library/items/ATTN2017",
            titleA: "ArXiv: Attention",
            titleB: "Zotero: Attention",
            label: "原文与文献库"
        )
        let pairB = try macB.linkItems(
            "x-devonthink-item://DT-999",
            "message://%3Creview-comments@conf.org%3E",
            titleA: "审稿意见 PDF",
            titleB: "审稿通知邮件",
            label: "审稿回复"
        )

        // Both sync via shared folder -> verify each wrote ONLY its own device JSON file
        let statusA1 = try macA.syncNow()
        let statusB1 = try macB.syncNow()
        let statusA2 = try macA.syncNow()

        XCTAssertEqual(statusA1.peerDeviceFiles.count, 2)
        XCTAssertEqual(statusB1.totalActiveItems, 4)
        XCTAssertEqual(statusB1.totalActiveEdges, 2)
        XCTAssertEqual(statusA2.totalActiveItems, 4)
        XCTAssertEqual(statusA2.totalActiveEdges, 2)

        // Mac B modifies title of item created on Mac A, and adds cross-link between Mac A's item and Mac B's item!
        _ = try macB.updateItem(idOrTarget: pairA.itemA.id, newTitle: "ArXiv: Transformer 原文 (MacB 批注)")
        _ = try macB.linkItems(pairA.itemA.id, pairB.itemA.id, label: "参考文献")
        _ = try macB.syncNow()

        // Mac A pulls -> sees updated title AND new cross-device edge!
        _ = try macA.syncNow()
        let syncedItemOnA = macA.lookupExistingItem(pairA.itemA.id)
        XCTAssertEqual(syncedItemOnA?.title, "ArXiv: Transformer 原文 (MacB 批注)")
        XCTAssertEqual(macA.linkedNeighbors(for: pairA.itemA.id).neighbors.count, 2)
    }
}
