#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# 默认编译通用二进制 (Apple Silicon arm64 + Intel x86_64)。
# 设置 MYLINK_NATIVE_ONLY=1 可只编译本机架构，开发调试时编译速度快一倍。
if [[ "${MYLINK_NATIVE_ONLY:-0}" == "1" ]]; then
    BUILD_ARGS=(-c release)
    BUILD_PRODUCTS_DIR="$ROOT_DIR/.build/release"
    REQUIRED_ARCHS=("$(uname -m)")
    ARCH_LABEL="$(uname -m) (本机架构)"
else
    BUILD_ARGS=(-c release --arch arm64 --arch x86_64)
    BUILD_PRODUCTS_DIR="$ROOT_DIR/.build/apple/Products/Release"
    REQUIRED_ARCHS=(arm64 x86_64)
    ARCH_LABEL="arm64 + x86_64 通用二进制"
fi

# 校验产物包含全部目标架构（通用二进制自检，避免误发单架构包）
verify_archs() {
    local bin="$1"
    local actual
    actual="$(lipo -archs "$bin")"
    for arch in "${REQUIRED_ARCHS[@]}"; do
        if [[ " $actual " != *" $arch "* ]]; then
            echo "❌ $bin 缺少架构 $arch (实际: $actual)" >&2
            exit 1
        fi
    done
    echo "    ✔ $(basename "$bin"): $(lipo -info "$bin")"
}

echo "==> [1/6] 生成高清矢量应用图标 (AppIcon.icns & LaunchBar icon.png)..."
rm -f "$ROOT_DIR/Packaging/AppIconPreview.png"
swift "$ROOT_DIR/Scripts/generate_icon.swift"

echo "==> [2/6] 编译 MyLink Release 版本：$ARCH_LABEL (MyLinkApp + 无 Dock 图标后台 mylink CLI)..."
swift build "${BUILD_ARGS[@]}"

echo "==> 校验通用二进制架构..."
verify_archs "$BUILD_PRODUCTS_DIR/MyLinkApp"
verify_archs "$BUILD_PRODUCTS_DIR/mylink"

APP_DIR="$ROOT_DIR/dist/MyLink.app"
BIN_DIR="$ROOT_DIR/dist/bin"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
RES_BIN_DIR="$RESOURCES_DIR/bin"

echo "==> [3/6] 组装独立运行的原生应用包: $APP_DIR"
rm -rf "$APP_DIR" "$BIN_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$RES_BIN_DIR" "$BIN_DIR"

cp "$ROOT_DIR/Packaging/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Packaging/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$BUILD_PRODUCTS_DIR/MyLinkApp" "$MACOS_DIR/MyLinkApp"
chmod +x "$MACOS_DIR/MyLinkApp"

# 注意：将命令行工具存放在独立 bin 目录及 Resources/bin 下（而非 Contents/MacOS 下），
# 配合内嵌的 LSUIElement Info.plist，确保被 LaunchBar 或脚本调用时绝不触发 Dock 栏图标闪烁！
cp "$BUILD_PRODUCTS_DIR/mylink" "$BIN_DIR/mylink"
cp "$BUILD_PRODUCTS_DIR/mylink" "$RES_BIN_DIR/mylink"
chmod +x "$BIN_DIR/mylink" "$RES_BIN_DIR/mylink"

codesign --force --sign - "$BIN_DIR/mylink"
codesign --force --deep --sign - "$APP_DIR"

# 刷新 Finder 图标缓存与注册 LaunchServices URL Scheme (mylink://)
touch "$APP_DIR"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$APP_DIR" || true
fi

echo "==> [4/6] 安装命令行工具软链接 -> ~/.local/bin/mylink"
mkdir -p "$HOME/.local/bin"
ln -sf "$BIN_DIR/mylink" "$HOME/.local/bin/mylink"

echo "==> [5/6] 安装 LaunchBar Action -> ~/Library/Application Support/LaunchBar/Actions/MyLink.lbaction"
LB_ACTIONS_DIR="$HOME/Library/Application Support/LaunchBar/Actions"
if [[ -d "$LB_ACTIONS_DIR" || -L "$LB_ACTIONS_DIR" ]]; then
    rm -rf "$LB_ACTIONS_DIR/MyLink.lbaction"
    cp -R "$ROOT_DIR/LaunchBar/MyLink.lbaction" "$LB_ACTIONS_DIR/MyLink.lbaction"
    touch "$LB_ACTIONS_DIR/MyLink.lbaction"
    echo "    已安装到: $LB_ACTIONS_DIR/MyLink.lbaction"
fi

echo "==> [6/6] 校验最终分发产物..."
verify_archs "$APP_DIR/Contents/MacOS/MyLinkApp"
verify_archs "$APP_DIR/Contents/Resources/bin/mylink"
verify_archs "$BIN_DIR/mylink"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Packaging/Info.plist")"

echo ""
echo "✅ 构建与安装全部完成！(MyLink v$VERSION / $ARCH_LABEL)"
echo "   • 独立应用程序: $APP_DIR (已配备专属 AppIcon.icns)"
echo "   • 后台命令行:   $BIN_DIR/mylink -> $HOME/.local/bin/mylink (无 Dock 闪烁)"
echo "   • LaunchBar:    打开 LaunchBar 输入 'MyLink' 或缩写 'ml' 即可使用"
