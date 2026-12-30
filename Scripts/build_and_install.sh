#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/5] 生成高清矢量应用图标 (AppIcon.icns & LaunchBar icon.png)..."
rm -f "$ROOT_DIR/Packaging/AppIconPreview.png"
swift "$ROOT_DIR/Scripts/generate_icon.swift"

echo "==> [2/5] 编译 MyLink Release 版本 (MyLinkApp + 无 Dock 图标后台 mylink CLI)..."
swift build -c release

APP_DIR="$ROOT_DIR/dist/MyLink.app"
BIN_DIR="$ROOT_DIR/dist/bin"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
RES_BIN_DIR="$RESOURCES_DIR/bin"

echo "==> [3/5] 组装独立运行的原生应用包: $APP_DIR"
rm -rf "$APP_DIR" "$BIN_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$RES_BIN_DIR" "$BIN_DIR"

cp "$ROOT_DIR/Packaging/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Packaging/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT_DIR/.build/release/MyLinkApp" "$MACOS_DIR/MyLinkApp"
chmod +x "$MACOS_DIR/MyLinkApp"

# 注意：将命令行工具存放在独立 bin 目录及 Resources/bin 下（而非 Contents/MacOS 下），
# 配合内嵌的 LSUIElement Info.plist，确保被 LaunchBar 或脚本调用时绝不触发 Dock 栏图标闪烁！
cp "$ROOT_DIR/.build/release/mylink" "$BIN_DIR/mylink"
cp "$ROOT_DIR/.build/release/mylink" "$RES_BIN_DIR/mylink"
chmod +x "$BIN_DIR/mylink" "$RES_BIN_DIR/mylink"

codesign --force --sign - "$BIN_DIR/mylink"
codesign --force --deep --sign - "$APP_DIR"

# 刷新 Finder 图标缓存与注册 LaunchServices URL Scheme (mylink://)
touch "$APP_DIR"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$APP_DIR" || true
fi

echo "==> [4/5] 安装命令行工具软链接 -> ~/.local/bin/mylink"
mkdir -p "$HOME/.local/bin"
ln -sf "$BIN_DIR/mylink" "$HOME/.local/bin/mylink"

echo "==> [5/5] 安装 LaunchBar Action -> ~/Library/Application Support/LaunchBar/Actions/MyLink.lbaction"
LB_ACTIONS_DIR="$HOME/Library/Application Support/LaunchBar/Actions"
if [[ -d "$LB_ACTIONS_DIR" || -L "$LB_ACTIONS_DIR" ]]; then
    rm -rf "$LB_ACTIONS_DIR/MyLink.lbaction"
    cp -R "$ROOT_DIR/LaunchBar/MyLink.lbaction" "$LB_ACTIONS_DIR/MyLink.lbaction"
    touch "$LB_ACTIONS_DIR/MyLink.lbaction"
    echo "    已安装到: $LB_ACTIONS_DIR/MyLink.lbaction"
fi

echo ""
echo "✅ 构建与安装全部完成！"
echo "   • 独立应用程序: $APP_DIR (已配备专属 AppIcon.icns)"
echo "   • 后台命令行:   $BIN_DIR/mylink -> $HOME/.local/bin/mylink (无 Dock 闪烁)"
echo "   • LaunchBar:    打开 LaunchBar 输入 'MyLink' 或缩写 'ml' 即可使用"
