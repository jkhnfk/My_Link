#!/usr/bin/env zsh
# 打包通用二进制 (arm64 + x86_64) 发布包：
#   dist/release/MyLink-<version>/   解包后的分发包内容
#   dist/MyLink-<version>-universal.zip      可直接上传 GitHub Release 的压缩包
#   dist/MyLink-<version>-universal.zip.sha256  校验和
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Packaging/Info.plist")"
DIST_DIR="$ROOT_DIR/dist"
STAGE_DIR="$DIST_DIR/release/MyLink-$VERSION"
ARCHIVE_NAME="MyLink-$VERSION-universal.zip"
ARCHIVE_PATH="$DIST_DIR/$ARCHIVE_NAME"

echo "==> [1/3] 编译并组装通用二进制 (arm64 + x86_64) 与本地安装..."
"$ROOT_DIR/Scripts/build_and_install.sh"

echo "==> [2/3] 组装发布目录: $STAGE_DIR"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR/bin"

cp -R "$DIST_DIR/MyLink.app" "$STAGE_DIR/MyLink.app"
cp -R "$ROOT_DIR/LaunchBar/MyLink.lbaction" "$STAGE_DIR/MyLink.lbaction"
cp "$DIST_DIR/bin/mylink" "$STAGE_DIR/bin/mylink"
chmod +x "$STAGE_DIR/bin/mylink"

cat > "$STAGE_DIR/INSTALL.txt" <<EOF
MyLink v$VERSION — 通用二进制 (Universal: Apple Silicon arm64 + Intel x86_64)
需要 macOS 14.0 或更高版本。

一、安装桌面应用
  1. 将 MyLink.app 拖入「应用程序」文件夹 (/Applications)。
  2. 首次启动若被 Gatekeeper 拦截，请在「系统设置 → 隐私与安全性」中点击「仍要打开」。
  3. 应用需要「辅助功能」与「自动化」权限，用于抓取当前前台应用的选中文件 / 网页 / 邮件 / 文献。

二、安装命令行工具 (可选)
  mkdir -p ~/.local/bin
  ln -sf "/Applications/MyLink.app/Contents/Resources/bin/mylink" ~/.local/bin/mylink
  # 或直接使用本压缩包内的命令行：
  ln -sf "\$PWD/bin/mylink" ~/.local/bin/mylink

三、安装 LaunchBar Action (可选)
  cp -R MyLink.lbaction "~/Library/Application Support/LaunchBar/Actions/"
  # 安装后在 LaunchBar 中输入 "MyLink" 或缩写 "ml" 即可使用。

四、跨 Mac 同步
  默认同步目录：~/Library/Mobile Documents/com~apple~CloudDocs/MyLinkSync/devices/<deviceID>.json
  每台 Mac 仅写入以自身 deviceID 命名的分片文件，读取时按 LWW-Element-Set CRDT 合并，无写冲突。
EOF

# 清除扩展属性，避免 zip 内产生 ._ AppleDouble 文件（会导致解压后 codesign 严格校验失败）
xattr -cr "$STAGE_DIR"

echo "==> [3/3] 生成发布压缩包与校验和: $ARCHIVE_PATH"
rm -f "$ARCHIVE_PATH" "$ARCHIVE_PATH.sha256"
ditto -c -k --keepParent --zlibCompressionLevel 9 "$STAGE_DIR" "$ARCHIVE_PATH"
(cd "$DIST_DIR" && shasum -a 256 "$ARCHIVE_NAME" > "$ARCHIVE_NAME.sha256")

echo ""
echo "✅ 发布包打包完成！"
echo "   • 目录:   $STAGE_DIR"
echo "   • 压缩包: $ARCHIVE_PATH ($(du -h "$ARCHIVE_PATH" | cut -f1))"
echo "   • 校验和: $(cat "$ARCHIVE_PATH.sha256")"
