# MyLink — 跨应用双向关联与知识连接引擎 (类似 Hookmark)

**MyLink** 是一款原生 macOS 独立应用程序、命令行工具与 LaunchBar 深度集成套件，用于将本地**文件/文件夹**与任意**网页、邮件 (Apple Mail / Airmail)、DEVONthink、Zotero、BibDesk、Bookends、Apple 备忘录、Obsidian、PDF 文档**建立稳固的双向关联网络。

## 核心特性

1. **原生独立运行 + 全局悬浮窗 (`⌃⌥Space`) + 菜单栏常驻**
   - **全局快捷键 `⌃⌥Space`**：在任意前台应用中一键呼出上下文悬浮窗，自动抓取当前选中的文件、正在浏览的网页、选中的邮件、文献或任意窗口打开的文档路径。
   - **两步快速关联 (`⌘C` 暂存 → `⌘V` 关联)**：在项目 A 点击「复制链接并暂存」，切换到项目 B 点击「关联暂存项」（或直接拖拽任意文件/URL 进入窗口），立即建立双向连接。
   - **三栏主管理中心**：按类型/星标/关键词检索、增删改项目属性与关系标签、探索**二度关联网络**，并支持生成防改名的永久链接 `mylink://open/<uuid>` 与 Markdown 链接。
   - **Dock 图标智能显隐**：打开主管理中心时自动切回常规应用（显示 Dock 图标），关闭最后一个主窗口后立即隐藏 Dock 图标并常驻菜单栏；通过 Dock/Spotlight 重新打开、`mylink://show/<id>` 深链或菜单栏菜单均可可靠恢复窗口与 Dock 图标。
2. **LaunchBar 深度集成 (`MyLink.lbaction`) — 完整增、删、查、改**
   - **直接回车 (`MyLink` / 缩写 `ml`)**：自动识别当前前台窗口项目，直接在 LaunchBar 列表中展示其所有关联项目（回车即打开，按 `→` 展开解除关联/修改关系标签/跳转关联列表等操作）以及一键「暂存当前项」或「与暂存项建立关联」。
   - **`Tab` 发送单个文件/文件夹**：立即列出该文件的全部关联项，并提供暂存、关联已有项目、重命名标题、修改标签、修改备注、星标及删除操作。
   - **`Tab` 批量发送 2 个及以上文件**：一键将所选多个文件建立双向关联。
   - **`Space` 输入文本或 URL**：输入任意 URL（如 `https://`、`message://`、`x-devonthink-item://`、`zotero://`、`x-bdsk://`）可一键与当前窗口或暂存项关联；输入普通关键词则检索所有已记录项目并展开增删查改菜单。
3. **跨 Mac iCloud Drive 无冲突同步**
   - 默认自动使用 `~/Library/Mobile Documents/com~apple~CloudDocs/MyLinkSync/devices/<deviceID>.json`（也可在设置中指定 Dropbox、Syncthing 等任意云盘目录）。
   - **零写冲突设计**：每台 Mac 仅独占写入以自身 `deviceID` 命名的 JSON 分片文件，读取所有设备的分片并通过 LWW-Element-Set CRDT（时间戳 + 删除墓碑）合并至本地高速 WAL SQLite 索引库，彻底杜绝多设备同时编辑时的 `Conflicted Copy` 文件损坏问题。
4. **四层文件防改名与跨目录移动稳定性**
   - **第 1 层：macOS APFS `BookmarkData` (Inode 追踪)**：本机内无论文件如何改名或跨目录移动（只要未放入废纸篓），均可毫秒级自动定位并自愈更新路径。
   - **第 2 层：跨 Mac 可移植路径 (`$ICLOUD/...`, `$HOME/...`, `$DROPBOX/...`)**：不同 Mac 用户名不同也可无缝映射定位。
   - **第 3 层：文件系统扩展属性 (`com.mylink.itemid` xattr)**：写入文件扩展属性，随 APFS 改名/移动及 iCloud Drive 跨设备同步保留；即使另一台 Mac 在离线期间移动并重命名了文件，也能精准找回。
   - **第 4 层：内容指纹 (`size:sha256_head_tail`)**：即使经过剥离扩展属性的第三方网盘传输后被改名移动，仍可通过头尾块指纹找回关联。

---

## 编译与安装

在工程根目录执行一键构建与安装脚本：

```bash
./Scripts/build_and_install.sh
```

脚本将自动完成：
1. Release 编译**通用二进制**（Apple Silicon `arm64` + Intel `x86_64`）的原生应用与 CLI，并用 `lipo` 自动校验两个架构都存在；
2. 打包签名 `dist/MyLink.app` 并向系统注册 `mylink://` URL Scheme；
3. 创建命令行软链接 `~/.local/bin/mylink`；
4. 安装 `MyLink.lbaction` 至 `~/Library/Application Support/LaunchBar/Actions/`。

> 开发调试时可设置 `MYLINK_NATIVE_ONLY=1 ./Scripts/build_and_install.sh`，仅编译本机架构以加快编译速度。

### 发布版本打包

```bash
./Scripts/package_release.sh
```

脚本会先执行通用二进制编译与安装，然后生成可分发的发布物：

- `dist/release/MyLink-<version>/`：`MyLink.app`、`MyLink.lbaction`、`bin/mylink` 与 `INSTALL.txt`；
- `dist/MyLink-<version>-universal.zip`：可直接上传到 GitHub Release 的通用二进制压缩包；
- `dist/MyLink-<version>-universal.zip.sha256`：压缩包 SHA-256 校验和。

其中 `<version>` 取自 `Packaging/Info.plist` 的 `CFBundleShortVersionString`。

### 发布到 GitHub Release

```bash
# 1. 打包（生成 dist/MyLink-<version>-universal.zip 与 .sha256）
./Scripts/package_release.sh

# 2. 写发布说明（可用 --tag 指定版本，默认取 Info.plist 版本号）
#    Docs/release-notes/v<version>.md

# 3. 打标签并推送
git tag -a v<version> -m "MyLink v<version>"
git push origin main --tags

# 4. 上传发布资产（幂等：已存在则更新说明并覆盖同名资产）
python3 Scripts/publish_release.py            # 可加 --dry-run 预览
```

`publish_release.py` 通过 `git credential-osxkeychain` 读取 `github.com` 令牌、解析 `origin` 得到仓库名，上传 `MyLink-<version>-universal.zip` 与同名 `.sha256`，并校验远端摘要与本地 SHA-256 是否一致。

---

## CLI 命令行速查 (`mylink`)

```bash
# 抓取当前前台窗口项目
mylink current

# 查看某文件/URL/当前窗口的所有关联项
mylink links --current
mylink links /path/to/paper.pdf

# 两步关联工作流 (类似 Hookmark)
mylink buffer --current --copy          # 暂存当前项目并复制 Markdown 链接
mylink link --current --buffer          # 切到另一应用窗口后，与暂存项建立关联

# 直接关联任意两个项目 (支持文件、网页、邮件、DEVONthink、Zotero、BibDesk 等)
mylink link ~/Docs/draft.md "zotero://select/library/items/ABCD1234" --label "核心文献"

# 修改项目属性或关系标签
mylink update ~/Docs/draft.md --title "终稿论文" --tags "论文,2026" --pin
mylink update ~/Docs/draft.md --with "zotero://select/library/items/ABCD1234" --edge-label "引用"

# 解除关联 / 删除项目
mylink unlink ~/Docs/draft.md "zotero://select/library/items/ABCD1234"
mylink delete "zotero://select/library/items/ABCD1234"

# 搜索、自检改名/移动文件、立即执行 iCloud 同步
mylink search "论文"
mylink heal
mylink sync
```
