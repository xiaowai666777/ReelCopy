#!/bin/bash
#
# build.sh — ReelCopy（拓卡）构建脚本
#
# 用法：
#   ./build.sh            # 编译 release 并打包 dist/ReelCopy.app
#   ./build.sh debug      # 编译 debug 并打包
#   ./build.sh release run  # 编译打包后立即启动
#
# 说明：SPM 可执行文件本身不是 .app，必须构造 bundle 才能正常获得
#       Dock 图标、菜单栏、访问存储卡时的隐私授权弹窗。
#

set -euo pipefail

CONFIG="release"
DO_RUN="no"

for arg in "$@"; do
    case "$arg" in
        debug|release) CONFIG="$arg" ;;
        run) DO_RUN="yes" ;;
        *) echo "未知参数：$arg"; exit 1 ;;
    esac
done

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

APP_NAME="ReelCopy"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"

echo "==> 编译 (${CONFIG})"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"
if [ ! -f "$BIN_PATH" ]; then
    echo "编译产物不存在：$BIN_PATH"
    exit 1
fi

echo "==> 构造 App Bundle"
mkdir -p "$MACOS_DIR"
cp -f "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
cp -f "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
    mkdir -p "$CONTENTS/Resources"
    cp -f "$ROOT_DIR/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
    echo "==> 已嵌入应用图标 AppIcon.icns"
else
    echo "==> 未找到 Resources/AppIcon.icns，使用系统默认图标"
fi

echo "==> 代码签名（ad-hoc）"
plutil -lint "$CONTENTS/Info.plist"
codesign --force --sign - "$APP_DIR"
codesign --verify --strict --verbose=2 "$APP_DIR"

echo "==> 完成：$APP_DIR"

if [ "$DO_RUN" = "yes" ]; then
    echo "==> 启动"
    open "$APP_DIR"
fi
