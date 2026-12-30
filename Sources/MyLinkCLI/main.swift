import Foundation
import AppKit
import MyLinkCore

/// `mylink` CLI: Standalone & LaunchBar-friendly command line interface for MyLink.
struct MyLinkCLI {
    static func main() {
        do {
            try run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            if CommandLine.arguments.contains("--json") {
                let errObj: [String: Any] = ["ok": false, "error": msg]
                if let data = try? JSONSerialization.data(withJSONObject: errObj, options: [.prettyPrinted]),
                   let str = String(data: data, encoding: .utf8) {
                    print(str)
                }
            } else {
                fputs("错误: \(msg)\n", stderr)
            }
            exit(1)
        }
    }

    static func run(arguments: [String]) throws {
        guard let subcommand = arguments.first else {
            printUsage()
            return
        }

        if subcommand == "--help" || subcommand == "-h" || subcommand == "help" {
            printUsage()
            return
        }

        let rest = Array(arguments.dropFirst())
        let jsonMode = rest.contains("--json")
        let store = try MyLinkStore.shared()
        let capturer = ContextCapturer()

        switch subcommand {
        case "current":
            let ctx = try capturer.captureCurrentContext()
            let register = rest.contains("--register")
            var registeredItem: LinkItem?
            if register {
                registeredItem = try store.registerContext(ctx)
            } else {
                registeredItem = store.lookupExistingItem(ctx.filePath ?? ctx.uri)
            }
            let neighbors = registeredItem.map { store.linkedNeighbors(for: $0.id).neighbors } ?? []
            if jsonMode {
                printJSON(CurrentContextOutput(context: ctx, item: registeredItem, neighbors: neighbors, hookBuffer: store.getHookBuffer()))
            } else {
                print("应用: \(ctx.appName) (\(ctx.bundleID))")
                print("标题: \(ctx.title)")
                print("地址: \(ctx.filePath ?? ctx.uri)")
                if let item = registeredItem {
                    print("ID:   \(item.id)")
                    print("永久链接: \(item.permanentURL)")
                    print("关联数量: \(neighbors.count)")
                }
            }

        case "add":
            let positional = positionalArgs(rest, flagsWithValues: ["--title", "--tags", "--notes"])
            let pin = rest.contains("--pin") ? true : (rest.contains("--unpin") ? false : nil)
            let title = optionValue("--title", in: rest)
            let tags = optionValue("--tags", in: rest)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let notes = optionValue("--notes", in: rest)

            let item: LinkItem
            if rest.contains("--current") {
                let ctx = try capturer.captureCurrentContext()
                item = try store.registerOrGetItem(
                    target: ctx.filePath ?? ctx.uri,
                    preferredTitle: title ?? ctx.title,
                    sourceApp: ctx.appName,
                    tags: tags,
                    notes: notes,
                    isPinned: pin
                )
            } else {
                guard let target = positional.first else {
                    throw MyLinkError.invalidInput("用法: mylink add <路径或URL | --current> [--title 标题] [--tags a,b] [--notes 备注] [--pin]")
                }
                item = try store.registerOrGetItem(
                    target: target,
                    preferredTitle: title,
                    tags: tags,
                    notes: notes,
                    isPinned: pin
                )
            }
            if jsonMode {
                printJSON(item)
            } else {
                print("已登记项目: \(item.title)")
                print("  ID:       \(item.id)")
                print("  类型:     \(item.kind.displayName)")
                print("  永久链接: \(item.permanentURL)")
                print("  Markdown: \(item.markdownLink)")
            }

        case "link":
            let label = optionValue("--label", in: rest) ?? ""
            let notes = optionValue("--notes", in: rest) ?? ""
            let titleA = optionValue("--title-a", in: rest)
            let titleB = optionValue("--title-b", in: rest)
            let positional = positionalArgs(rest, flagsWithValues: ["--label", "--notes", "--title-a", "--title-b"])

            var targetA: String
            var targetB: String
            var autoTitleA = titleA
            let autoTitleB = titleB

            if rest.contains("--current") && rest.contains("--buffer") {
                let ctx = try capturer.captureCurrentContext()
                guard let buf = store.getHookBuffer() else {
                    throw MyLinkError.invalidInput("暂存区为空，请先执行 `mylink buffer` 暂存一个项目")
                }
                targetA = ctx.filePath ?? ctx.uri
                autoTitleA = autoTitleA ?? ctx.title
                targetB = buf.itemID
            } else if rest.contains("--current") {
                guard let other = positional.first else {
                    throw MyLinkError.invalidInput("用法: mylink link --current <目标路径/URL/ID> [--label 关系名]")
                }
                let ctx = try capturer.captureCurrentContext()
                targetA = ctx.filePath ?? ctx.uri
                autoTitleA = autoTitleA ?? ctx.title
                targetB = other
            } else if rest.contains("--buffer") {
                guard let other = positional.first else {
                    throw MyLinkError.invalidInput("用法: mylink link --buffer <目标路径/URL/ID> [--label 关系名]")
                }
                guard let buf = store.getHookBuffer() else {
                    throw MyLinkError.invalidInput("暂存区为空，请先暂存一个项目")
                }
                targetA = buf.itemID
                targetB = other
            } else {
                guard positional.count >= 2 else {
                    throw MyLinkError.invalidInput("用法: mylink link <项目A> <项目B> [--label 关系标签]")
                }
                targetA = positional[0]
                targetB = positional[1]
            }

            let res = try store.linkItems(targetA, targetB, titleA: autoTitleA, titleB: autoTitleB, label: label, notes: notes)
            if jsonMode {
                printJSON(LinkResultOutput(ok: true, itemA: res.itemA, itemB: res.itemB, edge: res.edge))
            } else {
                let rel = res.edge.label.isEmpty ? "↔" : "—[\(res.edge.label)]→"
                print("已建立关联: \(res.itemA.title) \(rel) \(res.itemB.title)")
            }

        case "unlink":
            let positional = positionalArgs(rest, flagsWithValues: [])
            let targetA: String
            let targetB: String
            if rest.contains("--current"), let other = positional.first {
                let ctx = try capturer.captureCurrentContext()
                targetA = ctx.filePath ?? ctx.uri
                targetB = other
            } else {
                guard positional.count >= 2 else {
                    throw MyLinkError.invalidInput("用法: mylink unlink <项目A> <项目B>")
                }
                targetA = positional[0]
                targetB = positional[1]
            }
            try store.unlinkItems(targetA, targetB)
            if jsonMode {
                printJSON(["ok": true])
            } else {
                print("已解除关联")
            }

        case "links":
            let positional = positionalArgs(rest, flagsWithValues: [])
            let target: String
            var capturedContext: CapturedContext?
            if rest.contains("--current") || positional.isEmpty {
                let ctx = try capturer.captureCurrentContext()
                capturedContext = ctx
                target = ctx.filePath ?? ctx.uri
            } else {
                target = positional[0]
            }
            let result = store.linkedNeighbors(for: target)
            if jsonMode {
                printJSON(LinksQueryOutput(
                    anchor: result.anchor,
                    capturedContext: capturedContext,
                    neighbors: result.neighbors,
                    hookBuffer: store.getHookBuffer()
                ))
            } else {
                guard let anchor = result.anchor else {
                    print("该项目尚未记录任何关联 (\(target))")
                    return
                }
                print("[\(anchor.kind.displayName)] \(anchor.title)")
                print("永久链接: \(anchor.permanentURL)")
                if result.neighbors.isEmpty {
                    print("暂无关联项目。")
                } else {
                    print("共 \(result.neighbors.count) 个关联项目:")
                    for (idx, n) in result.neighbors.enumerated() {
                        let tagStr = n.edge.label.isEmpty ? "" : " [\(n.edge.label)]"
                        let loc = n.resolvedPath ?? n.item.rawURI
                        print("  \(idx + 1). [\(n.item.kind.displayName)]\(tagStr) \(n.item.title)")
                        print("     \(loc)  (ID: \(n.item.id))")
                    }
                }
            }

        case "search", "list":
            let kindFilter = optionValue("--kind", in: rest).flatMap(ItemKind.init(rawValue:))
            let limit = optionValue("--limit", in: rest).flatMap(Int.init) ?? 100
            let pinnedOnly = rest.contains("--pinned")
            let positional = positionalArgs(rest, flagsWithValues: ["--kind", "--limit"])
            let query = positional.joined(separator: " ")
            let items = store.searchItems(query: query.isEmpty ? nil : query, kind: kindFilter, pinnedOnly: pinnedOnly, limit: limit)
            let edgeCounts = store.db.allActiveEdgeCounts()
            if jsonMode {
                let enriched = items.map { SearchItemEntry(item: $0, linkCount: edgeCounts[$0.id] ?? 0) }
                printJSON(SearchOutput(items: enriched, hookBuffer: store.getHookBuffer()))
            } else {
                if items.isEmpty {
                    print("未找到匹配项目。")
                } else {
                    for item in items {
                        let cnt = edgeCounts[item.id] ?? 0
                        let pinMark = item.isPinned ? "★ " : ""
                        print("\(pinMark)[\(item.kind.displayName)] \(item.title) (关联: \(cnt))")
                        print("  ID: \(item.id) | \(item.rawURI)")
                    }
                }
            }

        case "update":
            let newTitle = optionValue("--title", in: rest)
            let newURI = optionValue("--uri", in: rest)
            let tags = optionValue("--tags", in: rest)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let notes = optionValue("--notes", in: rest)
            let pin: Bool? = rest.contains("--pin") ? true : (rest.contains("--unpin") ? false : nil)
            let edgeLabel = optionValue("--edge-label", in: rest)
            let withPeer = optionValue("--with", in: rest)

            let positional = positionalArgs(rest, flagsWithValues: ["--title", "--uri", "--tags", "--notes", "--edge-label", "--with"])
            guard let target = positional.first else {
                throw MyLinkError.invalidInput("用法: mylink update <ID或路径或URL> [--title 新标题] [--uri 新地址] [--tags a,b] [--notes 备注] [--pin|--unpin] [--with <另一项> --edge-label <关系标签>]")
            }

            if let peer = withPeer, let edgeLabel = edgeLabel {
                let updatedEdge = try store.updateEdge(itemA: target, itemB: peer, label: edgeLabel, notes: notes)
                if jsonMode {
                    printJSON(updatedEdge)
                } else {
                    print("已更新关系标签为: \(updatedEdge.label)")
                }
                return
            }

            let updated = try store.updateItem(
                idOrTarget: target,
                newTitle: newTitle,
                newRawURI: newURI,
                tags: tags,
                notes: notes,
                isPinned: pin
            )
            if jsonMode {
                printJSON(updated)
            } else {
                print("已更新项目: \(updated.title) (\(updated.id))")
            }

        case "delete":
            let positional = positionalArgs(rest, flagsWithValues: [])
            guard let target = positional.first else {
                throw MyLinkError.invalidInput("用法: mylink delete <ID或路径或URL>")
            }
            try store.deleteItem(idOrTarget: target)
            if jsonMode {
                printJSON(DeleteOutput(ok: true, deleted: target))
            } else {
                print("已删除项目及其所有关联: \(target)")
            }

        case "buffer":
            if rest.contains("--clear") {
                store.clearHookBuffer()
                if jsonMode { printJSON(["ok": true, "cleared": true]) } else { print("已清空关联暂存区") }
                return
            }
            if rest.contains("--status") {
                let buf = store.getHookBuffer()
                if jsonMode {
                    printJSON(buf)
                } else if let buf = buf {
                    print("当前暂存项目: [\(buf.kind.displayName)] \(buf.title) (\(buf.itemID))")
                } else {
                    print("当前暂存区为空")
                }
                return
            }

            let positional = positionalArgs(rest, flagsWithValues: ["--title"])
            let title = optionValue("--title", in: rest)
            let item: LinkItem
            if rest.contains("--current") || positional.isEmpty {
                let ctx = try capturer.captureCurrentContext()
                item = try store.registerOrGetItem(
                    target: ctx.filePath ?? ctx.uri,
                    preferredTitle: title ?? ctx.title,
                    sourceApp: ctx.appName
                )
            } else {
                item = try store.registerOrGetItem(target: positional[0], preferredTitle: title)
            }
            try store.setHookBuffer(item: item)
            if rest.contains("--copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.markdownLink, forType: .string)
            }
            if jsonMode {
                printJSON(HookBufferState(item: item))
            } else {
                print("已暂存项目（可前往另一项目执行关联）: \(item.title)")
                print("Markdown 链接: \(item.markdownLink)")
            }

        case "copy-markdown":
            let positional = positionalArgs(rest, flagsWithValues: [])
            let item: LinkItem
            if rest.contains("--current") || positional.isEmpty {
                let ctx = try capturer.captureCurrentContext()
                item = try store.registerContext(ctx)
            } else {
                item = try store.registerOrGetItem(target: positional[0])
            }
            let md = rest.contains("--universal") ? item.universalMarkdownLink : item.markdownLink
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(md, forType: .string)
            try store.setHookBuffer(item: item)
            if jsonMode {
                printJSON(CopyMarkdownOutput(ok: true, markdown: md, permanentURL: item.permanentURL, itemID: item.id))
            } else {
                print(md)
            }

        case "open":
            let reveal = rest.contains("--reveal")
            let positional = positionalArgs(rest, flagsWithValues: [])
            guard let target = positional.first else {
                throw MyLinkError.invalidInput("用法: mylink open <ID | 路径 | URL | mylink://...> [--reveal]")
            }
            let opened = try store.openItem(target, revealInFinder: reveal)
            if jsonMode {
                printJSON(opened)
            } else {
                print("已打开: \(opened.title) -> \(opened.rawURI)")
            }

        case "heal":
            let stats = store.healAllTrackedFiles()
            if jsonMode {
                printJSON(["checked": stats.checked, "relocated": stats.relocated, "missing": stats.missing])
            } else {
                print("文件位置自检完成：共检查 \(stats.checked) 个文件，自动修复改名/移动 \(stats.relocated) 个，离线/缺失 \(stats.missing) 个。")
            }

        case "sync":
            let status = rest.contains("--status") ? store.syncStatus() : try store.syncNow()
            if jsonMode {
                printJSON(status)
            } else {
                print("同步目录: \(status.syncDirectory) \(status.isICloudBacked ? "(iCloud Drive)" : "(自定义/本地)")")
                print("本机设备: \(status.deviceName) [\(status.deviceID)]")
                print("已发现设备分片: \(status.peerDeviceFiles.count) 个 (\(status.peerDeviceFiles.joined(separator: ", ")))")
                print("有效项目总数: \(status.totalActiveItems) | 有效关联总数: \(status.totalActiveEdges)")
            }

        default:
            throw MyLinkError.invalidInput("未知子命令 '\(subcommand)'，运行 `mylink --help` 查看帮助。")
        }
    }

    // MARK: - Output DTOs

    struct CurrentContextOutput: Codable {
        let context: CapturedContext
        let item: LinkItem?
        let neighbors: [LinkedNeighbor]
        let hookBuffer: HookBufferState?
    }

    struct LinkResultOutput: Codable {
        let ok: Bool
        let itemA: LinkItem
        let itemB: LinkItem
        let edge: LinkEdge
    }

    struct LinksQueryOutput: Codable {
        let anchor: LinkItem?
        let capturedContext: CapturedContext?
        let neighbors: [LinkedNeighbor]
        let hookBuffer: HookBufferState?
    }

    struct SearchItemEntry: Codable {
        let item: LinkItem
        let linkCount: Int
    }

    struct SearchOutput: Codable {
        let items: [SearchItemEntry]
        let hookBuffer: HookBufferState?
    }

    struct DeleteOutput: Codable {
        let ok: Bool
        let deleted: String
    }

    struct CopyMarkdownOutput: Codable {
        let ok: Bool
        let markdown: String
        let permanentURL: String
        let itemID: String
    }

    // MARK: - Argument Parsing Helpers

    static func optionValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static func positionalArgs(_ args: [String], flagsWithValues: Set<String>) -> [String] {
        var result: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if flagsWithValues.contains(arg) {
                i += 2
                continue
            }
            if arg.hasPrefix("--") || arg.hasPrefix("-") {
                i += 1
                continue
            }
            result.append(arg)
            i += 1
        }
        return result
    }

    static func printJSON<T: Encodable>(_ value: T) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value),
           let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    static func printUsage() {
        print("""
        MyLink (mylink) — 跨应用文件与 URL 双向关联工具 (支持 iCloud 无冲突同步 & 文件改名/移动追踪)

        用法:
          mylink current [--register] [--json]               抓取当前前台应用中的文件/网页/邮件/文献
          mylink links [<路径/URL/ID> | --current] [--json]  查询某项目(或当前前台项目)的所有关联项
          mylink buffer [<路径/URL/ID> | --current] [--copy] 暂存项目到关联缓冲区 (类似 Hookmark ⌘C)
          mylink buffer --status | --clear                   查看或清空暂存区
          mylink link <项目A> <项目B> [--label 标签]          建立双向关联 (支持 --current 与 --buffer)
          mylink unlink <项目A> <项目B>                       解除两项目之间的关联
          mylink add <路径/URL | --current> [--title 标题]    登记项目并生成永久 mylink://open/<id> 链接
          mylink update <目标> [--title 标题] [--tags a,b]    修改项目的标题、URI、标签、备注、星标或关系名
          mylink delete <目标>                               删除项目及其所有关联 (同步墓碑至其它 Mac)
          mylink search [关键词] [--kind 类型] [--pinned]     搜索所有已记录的项目
          mylink copy-markdown [<目标> | --current]          复制 Markdown 链接到剪贴板并暂存该项目
          mylink open <ID | 路径 | URL | mylink://...>       自动追踪改名/移动后的文件并打开 (--reveal 在 Finder 显示)
          mylink heal [--json]                               批量扫描并自动修复所有改名或移动过的文件路径
          mylink sync [--status] [--json]                    立即执行 iCloud 多设备同步合并
        """)
    }
}

MyLinkCLI.main()
