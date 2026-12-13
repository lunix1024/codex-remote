#!/bin/bash
# 将原生主机和 Rust 服务一起打包。发布包不包含开发目录、配置或口令。
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(cat VERSION)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION 格式错误" >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=13.0
targets=(aarch64-apple-darwin x86_64-apple-darwin)
binaries=()
for target in "${targets[@]}"; do
    cargo build --locked --release --bin codex-remote --target "$target" --target-dir target
    binaries+=("target/$target/release/codex-remote")
done

app="dist/Codex Remote.app"
contents="$app/Contents"
executable="$contents/MacOS/codex-remote"
archive="dist/codex-remote-macos-universal.zip"
icons="target/macos/AppIcon.iconset"
mkdir -p "$contents/MacOS" "$contents/Resources" "$icons"
lipo -create "${binaries[@]}" -output "$executable"
lipo "$executable" -verify_arch arm64
lipo "$executable" -verify_arch x86_64

# macOS 图标沿用桌面与安卓共用的品牌图。
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" APP/design/logo/2026-12-14/icon-b.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" APP/design/logo/2026-12-14/icon-b.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$icons" --output "$contents/Resources/AppIcon.icns"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.codexremote.host</string>
    <key>CFBundleName</key><string>Codex Remote</string>
    <key>CFBundleDisplayName</key><string>Codex Remote</string>
    <key>CFBundleExecutable</key><string>codex-remote</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>$MACOSX_DEPLOYMENT_TARGET</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key><string>允许手机在局域网内连接这台 Mac 上的 Codex Remote 服务。</string>
</dict>
</plist>
PLIST
plutil -lint "$contents/Info.plist"
# 本地 ad-hoc 签名用于校验完整性，未使用 Developer ID 或提交公证。
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
ditto -c -k --norsrc --keepParent "$app" "$archive"
echo "已生成 $app 和 $archive"
