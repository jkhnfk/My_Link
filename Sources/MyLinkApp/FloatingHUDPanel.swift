import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MyLinkCore

/// Floating Spotlight / Hookmark-style borderless HUD window (`⌃⌥Space`).
public final class FloatingHUDController {
    private var panel: KeyableHUDPanel?
    private let viewModel: AppViewModel
    public var onVisibilityChanged: (() -> Void)?

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    @MainActor
    public var isVisible: Bool {
        panel?.isVisible == true
    }

    @MainActor
    public func toggleHUD() {
        if let panel = panel, panel.isVisible {
            hideHUD()
        } else {
            showHUD()
        }
    }

    @MainActor
    public func showHUD() {
        viewModel.captureForHUD()
        if panel == nil {
            let p = KeyableHUDPanel(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 470),
                styleMask: [.titled, .fullSizeContentView, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isFloatingPanel = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isMovableByWindowBackground = true
            p.backgroundColor = .windowBackgroundColor
            p.standardWindowButton(.miniaturizeButton)?.isHidden = true
            p.standardWindowButton(.zoomButton)?.isHidden = true

            let host = NSHostingView(rootView: ContextHUDView(viewModel: viewModel, onClose: { [weak self] in
                self?.hideHUD()
            }))
            p.contentView = host
            p.onEscapePressed = { [weak self] in
                self?.hideHUD()
            }
            self.panel = p
        }

        guard let panel = panel else { return }
        // Position near center-top of the active screen
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            let x = frame.midX - panel.frame.width / 2
            let y = frame.midY - panel.frame.height / 2 + 80
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        onVisibilityChanged?()
    }

    @MainActor
    public func hideHUD() {
        panel?.orderOut(nil)
        onVisibilityChanged?()
    }
}

final class KeyableHUDPanel: NSPanel {
    var onEscapePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

public struct ContextHUDView: View {
    @ObservedObject var viewModel: AppViewModel
    let onClose: () -> Void

    @State private var newLinkInput: String = ""
    @State private var newLinkLabel: String = ""
    @State private var isDropTargeted: Bool = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top bar
            HStack {
                Image(systemName: "link.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                Text("MyLink 上下文快速关联")
                    .font(.headline)
                Spacer()
                Button {
                    viewModel.captureForHUD()
                } label: {
                    Label("重新抓取", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)

                Button {
                    onClose()
                    viewModel.onOpenMainWindowRequested?()
                } label: {
                    Label("管理中心", systemImage: "macwindow")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
            }

            Divider()

            // Current captured context card
            if let ctx = viewModel.hudCapturedContext {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: viewModel.hudAnchorItem?.kind.systemImage ?? "sparkles")
                            .font(.title2)
                            .foregroundStyle(.tint)
                            .frame(width: 28)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(ctx.appName)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15))
                                    .clipShape(Capsule())

                                Text(viewModel.hudAnchorItem?.title ?? ctx.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }

                            Text(ctx.filePath ?? ctx.uri)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }

                    // Primary Hookmark-like 2-step buttons
                    HStack(spacing: 8) {
                        Button {
                            viewModel.copyAndBufferHUDItem()
                        } label: {
                            Label("复制链接并暂存", systemImage: "doc.on.doc")
                        }
                        .keyboardShortcut("c", modifiers: [.command])
                        .buttonStyle(.borderedProminent)

                        if let buf = viewModel.hookBuffer,
                           buf.itemID != viewModel.hudAnchorItem?.id {
                            Button {
                                viewModel.linkHUDItemWithBuffer(label: newLinkLabel)
                            } label: {
                                Label("关联暂存项「\(buf.title)」", systemImage: "link.badge.plus")
                                    .lineLimit(1)
                            }
                            .keyboardShortcut("v", modifiers: [.command])
                            .buttonStyle(.bordered)
                        }

                        if let anchor = viewModel.hudAnchorItem {
                            Button {
                                viewModel.togglePin(anchor)
                            } label: {
                                Image(systemName: anchor.isPinned ? "star.fill" : "star")
                                    .foregroundStyle(anchor.isPinned ? .yellow : .secondary)
                            }
                            .help("星标收藏")
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label(viewModel.hudErrorMessage ?? "未检测到可抓取的前台窗口", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                    Text("提示：你可以直接将任意文件或网址拖入下方区域，或在主管理中心管理所有关联。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
            }

            // Quick link input / search / drag-drop
            if viewModel.hudCapturedContext != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField("输入网址 / 文件路径 / 搜索已有项目进行关联…", text: $newLinkInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                linkDirectInput()
                            }

                        TextField("关系标签(可选)", text: $newLinkLabel)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)

                        Button("关联") {
                            linkDirectInput()
                        }
                        .disabled(newLinkInput.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button {
                            pickFileToLink()
                        } label: {
                            Image(systemName: "folder.badge.plus")
                        }
                        .help("选择本地文件或文件夹进行关联")
                    }

                    // Live autocomplete suggestions from existing items when typing non-URL search text
                    let suggestions = matchingExistingItems()
                    if !suggestions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(suggestions.prefix(6)) { candidate in
                                    Button {
                                        if let anchor = viewModel.ensureHUDItemRegistered() {
                                            viewModel.link(anchor.id, with: candidate.id, label: newLinkLabel)
                                            newLinkInput = ""
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: candidate.kind.systemImage)
                                            Text(candidate.title)
                                                .lineLimit(1)
                                        }
                                        .font(.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.accentColor.opacity(0.12))
                                        .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }

            // Linked Neighbors List
            HStack {
                Text("已关联项目 (\(viewModel.hudNeighbors.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("支持直接拖入文件或 URL 建立关联 · 按 Esc 关闭")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            List {
                if viewModel.hudNeighbors.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("暂无关联项目")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("在另一个文件/网页按「复制链接并暂存」，再回到此处点「关联暂存项」，或直接拖入文件即可建立双向关联。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(viewModel.hudNeighbors) { neighbor in
                        HStack(spacing: 10) {
                            Image(systemName: neighbor.item.kind.systemImage)
                                .foregroundStyle(.blue)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(neighbor.item.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if !neighbor.edge.label.isEmpty {
                                        Text(neighbor.edge.label)
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.blue.opacity(0.15))
                                            .clipShape(Capsule())
                                    }
                                    if neighbor.fileExists == false {
                                        Text("文件离线")
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                    }
                                }
                                Text(neighbor.resolvedPath ?? neighbor.item.rawURI)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            if neighbor.item.kind.isFileSystemItem {
                                Button {
                                    viewModel.open(neighbor.item.id, revealInFinder: true)
                                } label: {
                                    Image(systemName: "magnifyingglass.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("在 Finder 中显示")
                            }

                            Button("打开") {
                                viewModel.open(neighbor.item.id)
                                onClose()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if let anchor = viewModel.hudAnchorItem {
                                Button(role: .destructive) {
                                    viewModel.unlink(anchor.id, neighbor.item.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .help("解除关联")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: isDropTargeted ? 2 : 1)
            )
            .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }

            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .frame(minWidth: 580, minHeight: 430)
    }

    private func matchingExistingItems() -> [LinkItem] {
        let q = newLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !q.contains("://"), !q.hasPrefix("/"), !q.hasPrefix("~/") else {
            return []
        }
        let anchorID = viewModel.hudAnchorItem?.id
        let alreadyLinked = Set(viewModel.hudNeighbors.map(\.item.id))
        return viewModel.allItems.filter { item in
            item.id != anchorID
                && !alreadyLinked.contains(item.id)
                && (item.title.localizedCaseInsensitiveContains(q) || item.rawURI.localizedCaseInsensitiveContains(q))
        }
    }

    private func linkDirectInput() {
        let trimmed = newLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let anchor = viewModel.ensureHUDItemRegistered() else { return }
        if let firstMatch = matchingExistingItems().first,
           !trimmed.contains("://"), !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~/") {
            viewModel.link(anchor.id, with: firstMatch.id, label: newLinkLabel)
        } else {
            viewModel.link(anchor.id, with: trimmed, label: newLinkLabel)
        }
        newLinkInput = ""
    }

    private func pickFileToLink() {
        guard let anchor = viewModel.ensureHUDItemRegistered() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "建立关联"
        if panel.runModal() == .OK {
            for url in panel.urls {
                viewModel.link(anchor.id, with: url.path, label: newLinkLabel)
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let anchor = viewModel.ensureHUDItemRegistered() else { return false }
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) {
                        Task { @MainActor in
                            viewModel.link(anchor.id, with: url.path, label: newLinkLabel)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    if let url = item as? URL {
                        Task { @MainActor in
                            viewModel.link(anchor.id, with: url.absoluteString, label: newLinkLabel)
                        }
                    } else if let data = item as? Data,
                              let str = String(data: data, encoding: .utf8) {
                        Task { @MainActor in
                            viewModel.link(anchor.id, with: str, label: newLinkLabel)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    if let str = item as? String {
                        Task { @MainActor in
                            viewModel.link(anchor.id, with: str, label: newLinkLabel)
                        }
                    }
                }
            }
        }
        return handled
    }
}
