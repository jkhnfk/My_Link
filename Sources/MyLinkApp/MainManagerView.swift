import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MyLinkCore

public struct MainManagerView: View {
    @ObservedObject var viewModel: AppViewModel

    @State private var showingAddItemSheet = false
    @State private var showingSettingsSheet = false

    public var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 260)
        } content: {
            itemListContent
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 450)
        } detail: {
            if let selected = viewModel.selectedItem {
                ItemInspectorView(viewModel: viewModel, item: selected)
                    .id(selected.id)
            } else {
                ContentUnavailableView(
                    "选择一个项目查看与编辑关联",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text("你也可以按 ⌃⌥Space 在任意前台应用中一键呼出关联悬浮窗，或通过 LaunchBar 快速操作。")
                )
            }
        }
        .searchable(text: $viewModel.searchQuery, placement: .toolbar, prompt: "搜索标题、路径、URL、标签或备注…")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.onShowHUDRequested?()
                } label: {
                    Label("抓取当前窗口", systemImage: "viewfinder")
                }
                .help("抓取最近活动窗口中的文件/网页/邮件/文献 (⌃⌥Space)")

                Button {
                    showingAddItemSheet = true
                } label: {
                    Label("新建项目", systemImage: "plus")
                }
                .help("手动添加文件、文件夹或任意 URL")

                Button {
                    viewModel.syncAndHealNow()
                } label: {
                    Label("同步与自检", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("立即执行 iCloud 多设备合并及改名/移动文件自检修复")

                Button {
                    showingSettingsSheet = true
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = viewModel.toastMessage {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 6)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.toastMessage)
        .sheet(isPresented: $showingAddItemSheet) {
            AddItemSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingSettingsSheet) {
            SettingsSheetView(viewModel: viewModel)
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $viewModel.sidebarFilter) {
                Section("分类浏览") {
                    ForEach([
                        SidebarFilter.all,
                        .pinned,
                        .files,
                        .web,
                        .mailAndNotes,
                        .academic,
                        .appsAndObsidian
                    ]) { filter in
                        Label(filter.title, systemImage: filter.icon)
                            .tag(filter)
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            // Hook Buffer Card
            if let buf = viewModel.hookBuffer {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("关联暂存区", systemImage: "paperclip")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                        Spacer()
                        Button {
                            viewModel.store.clearHookBuffer()
                            viewModel.refreshAll()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("清空暂存项目")
                    }
                    Text(buf.title)
                        .font(.caption)
                        .lineLimit(1)
                }
                .padding(10)
                .background(Color.blue.opacity(0.08))
            }

            // Sync Status Footer
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: viewModel.syncSummary.isICloudBacked ? "icloud.fill" : "externaldrive.fill.badge.icloud")
                        .foregroundStyle(.green)
                    Text(viewModel.syncSummary.isICloudBacked ? "iCloud 无冲突同步已启用" : "自定义目录同步已启用")
                        .font(.caption.weight(.medium))
                }
                Text("\(viewModel.syncSummary.totalActiveItems) 项目 · \(viewModel.syncSummary.totalActiveEdges) 组关联 · \(max(1, viewModel.syncSummary.peerDeviceFiles.count)) 台设备")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
        }
    }

    // MARK: - Middle Item List

    private var itemListContent: some View {
        List(selection: Binding(
            get: { viewModel.selectedItemID },
            set: { viewModel.selectItem($0) }
        )) {
            ForEach(viewModel.filteredItems) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.kind.systemImage)
                        .foregroundStyle(.tint)
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if item.isPinned {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.yellow)
                            }
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }

                        Text(item.portablePath ?? item.rawURI)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    let count = viewModel.edgeCounts[item.id] ?? 0
                    if count > 0 {
                        Text("\(count)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                .padding(.vertical, 3)
                .tag(item.id)
                .contextMenu {
                    Button("打开项目") { viewModel.open(item.id) }
                    if item.kind.isFileSystemItem {
                        Button("在 Finder 中显示") { viewModel.open(item.id, revealInFinder: true) }
                    }
                    Divider()
                    Button("复制 Markdown 链接并暂存") { viewModel.copyMarkdownAndBuffer(item) }
                    Button("复制永久链接 (mylink://)") { viewModel.copyPermanentURL(item) }
                    if let buf = viewModel.hookBuffer, buf.itemID != item.id {
                        Button("与暂存项「\(buf.title)」建立关联") {
                            viewModel.link(item.id, with: buf.itemID)
                        }
                    }
                    Divider()
                    Button(item.isPinned ? "取消星标" : "设为星标") { viewModel.togglePin(item) }
                    Button("删除项目及其关联", role: .destructive) { viewModel.deleteItem(item) }
                }
            }
        }
        .overlay {
            if viewModel.filteredItems.isEmpty {
                ContentUnavailableView(
                    "暂无匹配项目",
                    systemImage: "tray",
                    description: Text("点击右上角「+」添加文件或 URL，或按 ⌃⌥Space 从当前活动应用一键抓取。")
                )
            }
        }
    }
}

// MARK: - Detail Inspector & Relationship Graph Editor

struct ItemInspectorView: View {
    @ObservedObject var viewModel: AppViewModel
    let item: LinkItem

    @State private var editTitle: String
    @State private var editURI: String
    @State private var editTags: String
    @State private var editNotes: String
    @State private var editPinned: Bool

    @State private var newPartnerInput: String = ""
    @State private var newPartnerLabel: String = ""
    @State private var editingEdgeID: String?
    @State private var editingEdgeLabel: String = ""
    @State private var isDropTargeted: Bool = false

    init(viewModel: AppViewModel, item: LinkItem) {
        self.viewModel = viewModel
        self.item = item
        _editTitle = State(initialValue: item.title)
        _editURI = State(initialValue: item.rawURI)
        _editTags = State(initialValue: item.tags.joined(separator: ", "))
        _editNotes = State(initialValue: item.notes)
        _editPinned = State(initialValue: item.isPinned)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header card
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: item.kind.systemImage)
                        .font(.system(size: 28))
                        .foregroundStyle(.blue)
                        .frame(width: 44, height: 44)
                        .background(Color.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.kind.displayName)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15), in: Capsule())

                            if let app = item.sourceApp, !app.isEmpty {
                                Text("来源: \(app)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(item.title)
                            .font(.title3.weight(.semibold))
                        if let portable = item.portablePath {
                            Text("跨设备可移植路径: \(portable)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Button {
                            viewModel.open(item.id)
                        } label: {
                            Label("打开", systemImage: "arrow.up.forward.square")
                        }
                        .buttonStyle(.borderedProminent)

                        if item.kind.isFileSystemItem {
                            Button {
                                viewModel.open(item.id, revealInFinder: true)
                            } label: {
                                Label("Finder", systemImage: "folder")
                            }
                            .buttonStyle(.bordered)
                        }

                        Button {
                            viewModel.copyMarkdownAndBuffer(item)
                        } label: {
                            Label("复制并暂存", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            viewModel.copyPermanentURL(item)
                        } label: {
                            Image(systemName: "link")
                        }
                        .buttonStyle(.bordered)
                        .help("复制防改名永久链接 \(item.permanentURL)")
                    }
                }

                Divider()

                // Metadata Form (Modify / Update)
                GroupBox("项目属性编辑") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("标题") {
                            TextField("标题", text: $editTitle)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("原始地址 / URI") {
                            TextField("file:// 或 https:// / message:// / x-devonthink-item:// …", text: $editURI)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("标签 (逗号分隔)") {
                            TextField("例如: 论文, 2026项目, 待读", text: $editTags)
                                .textFieldStyle(.roundedBorder)
                        }
                        LabeledContent("备注") {
                            TextField("可选备注说明", text: $editNotes)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Toggle("星标收藏", isOn: $editPinned)
                            Spacer()
                            Button(role: .destructive) {
                                viewModel.deleteItem(item)
                            } label: {
                                Label("删除此项目", systemImage: "trash")
                            }
                            Button("保存修改") {
                                viewModel.saveItemEdits(
                                    itemID: item.id,
                                    title: editTitle,
                                    rawURI: editURI,
                                    tagsString: editTags,
                                    notes: editNotes,
                                    isPinned: editPinned
                                )
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(6)
                }

                // Direct Relationships Section
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        // Add link bar
                        HStack(spacing: 6) {
                            TextField("输入路径 / URL / 搜索已有项目建立关联 (或直接拖入文件)…", text: $newPartnerInput)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { addPartnerFromInput() }

                            TextField("关系标签(如:引用)", text: $newPartnerLabel)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 125)

                            Button("添加关联") {
                                addPartnerFromInput()
                            }
                            .disabled(newPartnerInput.trimmingCharacters(in: .whitespaces).isEmpty)

                            Button {
                                pickFilesToLink()
                            } label: {
                                Image(systemName: "folder.badge.plus")
                            }
                            .help("选择本地文件或文件夹进行关联")

                            if let buf = viewModel.hookBuffer, buf.itemID != item.id {
                                Button("关联暂存项「\(buf.title)」") {
                                    viewModel.link(item.id, with: buf.itemID, label: newPartnerLabel)
                                }
                            }
                        }

                        // Autocomplete chips for existing items
                        let matches = autocompleteItems()
                        if !matches.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(matches.prefix(8)) { candidate in
                                        Button {
                                            viewModel.link(item.id, with: candidate.id, label: newPartnerLabel)
                                            newPartnerInput = ""
                                        } label: {
                                            Label(candidate.title, systemImage: candidate.kind.systemImage)
                                                .font(.caption)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        Divider()

                        if viewModel.selectedItemNeighbors.isEmpty {
                            Text("暂无直接关联项目。你可以将文件、邮件链接、网页或文献直接拖入此区域建立关联。")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 16)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(viewModel.selectedItemNeighbors) { neighbor in
                                HStack(spacing: 10) {
                                    Image(systemName: neighbor.item.kind.systemImage)
                                        .foregroundStyle(.blue)
                                        .frame(width: 22)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Button {
                                                viewModel.selectItem(neighbor.item.id)
                                            } label: {
                                                Text(neighbor.item.title)
                                                    .font(.subheadline.weight(.medium))
                                            }
                                            .buttonStyle(.plain)

                                            if editingEdgeID == neighbor.edge.id {
                                                TextField("关系标签", text: $editingEdgeLabel)
                                                    .textFieldStyle(.roundedBorder)
                                                    .frame(width: 110)
                                                    .onSubmit {
                                                        viewModel.updateRelationshipLabel(
                                                            itemA: item.id,
                                                            itemB: neighbor.item.id,
                                                            label: editingEdgeLabel
                                                        )
                                                        editingEdgeID = nil
                                                    }
                                                Button("确定") {
                                                    viewModel.updateRelationshipLabel(
                                                        itemA: item.id,
                                                        itemB: neighbor.item.id,
                                                        label: editingEdgeLabel
                                                    )
                                                    editingEdgeID = nil
                                                }
                                                .controlSize(.mini)
                                            } else {
                                                Button {
                                                    editingEdgeID = neighbor.edge.id
                                                    editingEdgeLabel = neighbor.edge.label
                                                } label: {
                                                    Text(neighbor.edge.label.isEmpty ? "+ 标签" : neighbor.edge.label)
                                                        .font(.caption2)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(
                                                            neighbor.edge.label.isEmpty
                                                                ? Color.secondary.opacity(0.1)
                                                                : Color.blue.opacity(0.15),
                                                            in: Capsule()
                                                        )
                                                }
                                                .buttonStyle(.plain)
                                                .help("点击修改关系标签")
                                            }

                                            if neighbor.fileExists == false {
                                                Text("离线/未同步到本地")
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

                                    Button("跳转详情") {
                                        viewModel.selectItem(neighbor.item.id)
                                    }
                                    .controlSize(.small)

                                    Button("打开") {
                                        viewModel.open(neighbor.item.id)
                                    }
                                    .controlSize(.small)

                                    Button(role: .destructive) {
                                        viewModel.unlink(item.id, neighbor.item.id)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("解除此关联")
                                }
                                .padding(.vertical, 4)
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isDropTargeted ? Color.accentColor : Color.clear, lineWidth: 2)
                    )
                    .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $isDropTargeted) { providers in
                        handleInspectorDrop(providers)
                    }
                } label: {
                    Label("双向关联项目 (\(viewModel.selectedItemNeighbors.count))", systemImage: "point.3.connected.trianglepath.dotted")
                }

                // 2-Hop Indirect Network Discovery
                if !viewModel.selectedItemSecondHop.isEmpty {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(viewModel.selectedItemSecondHop) { indirect in
                                HStack {
                                    Image(systemName: indirect.kind.systemImage)
                                        .foregroundStyle(.secondary)
                                    Text(indirect.title)
                                        .font(.callout)
                                    Spacer()
                                    Button("查看") { viewModel.selectItem(indirect.id) }
                                        .controlSize(.small)
                                    Button("直接关联") { viewModel.link(item.id, with: indirect.id) }
                                        .controlSize(.small)
                                    Button("打开") { viewModel.open(indirect.id) }
                                        .controlSize(.small)
                                }
                            }
                        }
                        .padding(6)
                    } label: {
                        Label("二度关联网络发现 (\(viewModel.selectedItemSecondHop.count))", systemImage: "sparkles")
                    }
                }
            }
            .padding(20)
        }
    }

    private func autocompleteItems() -> [LinkItem] {
        let q = newPartnerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !q.contains("://"), !q.hasPrefix("/"), !q.hasPrefix("~/") else { return [] }
        let linked = Set(viewModel.selectedItemNeighbors.map(\.item.id))
        return viewModel.allItems.filter { candidate in
            candidate.id != item.id
                && !linked.contains(candidate.id)
                && (candidate.title.localizedCaseInsensitiveContains(q) || candidate.rawURI.localizedCaseInsensitiveContains(q))
        }
    }

    private func addPartnerFromInput() {
        let trimmed = newPartnerInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let top = autocompleteItems().first,
           !trimmed.contains("://"), !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~/") {
            viewModel.link(item.id, with: top.id, label: newPartnerLabel)
        } else {
            viewModel.link(item.id, with: trimmed, label: newPartnerLabel)
        }
        newPartnerInput = ""
    }

    private func pickFilesToLink() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "建立关联"
        if panel.runModal() == .OK {
            for u in panel.urls {
                viewModel.link(item.id, with: u.path, label: newPartnerLabel)
            }
        }
    }

    private func handleInspectorDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { raw, _ in
                    if let data = raw as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) {
                        Task { @MainActor in
                            viewModel.link(item.id, with: url.path, label: newPartnerLabel)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { raw, _ in
                    if let url = raw as? URL {
                        Task { @MainActor in
                            viewModel.link(item.id, with: url.absoluteString, label: newPartnerLabel)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { raw, _ in
                    if let str = raw as? String {
                        Task { @MainActor in
                            viewModel.link(item.id, with: str, label: newPartnerLabel)
                        }
                    }
                }
            }
        }
        return handled
    }
}

// MARK: - Add Item Sheet & Settings Sheet

struct AddItemSheet: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var targetURI: String = ""
    @State private var title: String = ""
    @State private var tags: String = ""
    @State private var notes: String = ""
    @State private var linkWithBuffer: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加文件、文件夹或任意应用 URL")
                .font(.headline)

            HStack {
                TextField("文件路径 或 https:// / message:// / x-devonthink-item:// / zotero:// / x-bdsk://", text: $targetURI)
                    .textFieldStyle(.roundedBorder)
                Button("选择文件…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let u = panel.url {
                        targetURI = u.path
                        if title.isEmpty { title = u.lastPathComponent }
                    }
                }
            }

            TextField("自定义标题 (留空自动识别)", text: $title)
                .textFieldStyle(.roundedBorder)

            TextField("标签 (可选，逗号分隔)", text: $tags)
                .textFieldStyle(.roundedBorder)

            TextField("备注 (可选)", text: $notes)
                .textFieldStyle(.roundedBorder)

            if let buf = viewModel.hookBuffer {
                Toggle("创建后立即与当前暂存项「\(buf.title)」建立关联", isOn: $linkWithBuffer)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("添加") {
                    let tagList = tags.split(whereSeparator: { $0 == "," || $0 == "，" })
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    if let created = viewModel.addNewItem(
                        target: targetURI,
                        title: title.isEmpty ? nil : title,
                        tags: tagList,
                        notes: notes
                    ) {
                        if linkWithBuffer, let buf = viewModel.hookBuffer, buf.itemID != created.id {
                            viewModel.link(created.id, with: buf.itemID)
                        }
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(targetURI.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct SettingsSheetView: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var useCustomSyncDir: Bool
    @State private var customSyncDir: String
    @State private var writeXattr: Bool
    @State private var extraRootsText: String

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        let cfg = viewModel.store.config
        _useCustomSyncDir = State(initialValue: cfg.customSyncDirectory != nil && !cfg.customSyncDirectory!.isEmpty)
        _customSyncDir = State(initialValue: cfg.customSyncDirectory ?? "")
        _writeXattr = State(initialValue: cfg.writeExtendedAttributes)
        _extraRootsText = State(initialValue: cfg.extraSearchRoots.joined(separator: "\n"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("MyLink 同步与文件追踪设置")
                .font(.headline)

            GroupBox("多设备同步 (iCloud Drive / 云盘)") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("当前生效同步目录: \(viewModel.syncSummary.syncDirectory)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    Text("本机设备 ID: \(viewModel.syncSummary.deviceID) · 已发现设备分片: \(viewModel.syncSummary.peerDeviceFiles.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Toggle("使用自定义同步文件夹 (默认自动使用 iCloud Drive/MyLinkSync)", isOn: $useCustomSyncDir)

                    if useCustomSyncDir {
                        HStack {
                            TextField("自定义同步文件夹路径", text: $customSyncDir)
                                .textFieldStyle(.roundedBorder)
                            Button("浏览…") {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = false
                                panel.canChooseDirectories = true
                                panel.canCreateDirectories = true
                                if panel.runModal() == .OK, let url = panel.url {
                                    customSyncDir = url.path
                                }
                            }
                        }
                    }
                }
                .padding(6)
            }

            GroupBox("文件防改名与跨目录移动追踪") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("为关联文件写入扩展属性 (com.mylink.itemid，随 iCloud Drive 跨 Mac 保留)", isOn: $writeXattr)
                    Text("额外跨设备文件搜索根目录 (每行一个路径，当另一台 Mac 对文件改名移动后用于快速定位):")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $extraRootsText)
                        .font(.caption.monospaced())
                        .frame(height: 68)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }
                .padding(6)
            }

            HStack {
                Button("在 Finder 打开同步目录") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: viewModel.syncSummary.syncDirectory))
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存设置") {
                    var cfg = viewModel.store.config
                    cfg.customSyncDirectory = (useCustomSyncDir && !customSyncDir.isEmpty) ? customSyncDir : nil
                    cfg.writeExtendedAttributes = writeXattr
                    cfg.extraSearchRoots = extraRootsText
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    try? viewModel.store.updateConfig(cfg)
                    viewModel.refreshAll()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
