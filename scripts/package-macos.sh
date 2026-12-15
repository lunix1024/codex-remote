#!/bin/bash
# 将原生主机和 Rust 服务一起打包。发布包不包含开发目录、配置或口令。
set -euo pipefail
cd "$(dirname "$0")/.."

# 默认固定到一张证书。只允许显式选择临时签名，避免钥匙串异常时生成身份已变化的更新包。
# 40 位 SHA-1 在此是 codesign 用来精确选择证书的指纹，不是可执行文件的签名摘要算法。
config="$HOME/.config/codex-remote/macos-signing-identity"
if [[ $# -eq 1 && "$1" == --ad-hoc ]]; then
    identity="-"
    echo "警告：本次显式使用临时签名，更新后 macOS 可能再次询问文件访问权限。" >&2
elif [[ $# -eq 0 ]]; then
    identity="${MACOS_SIGNING_IDENTITY:-}"
    if [[ -z "$identity" && -f "$config" ]]; then
        identity="$(cat "$config")"
    fi
    if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
        echo "需要固定的签名证书。首次使用请运行 bash scripts/setup-macos-signing.sh，或将 MACOS_SIGNING_IDENTITY 设为 40 位证书指纹。" >&2
        exit 1
    fi
    # 本机自签名证书没有系统信任链，使用 -v 会把它过滤掉。只按完整指纹查找带私钥的身份，
    # 不根据证书名称模糊匹配，也不要求用户更改系统信任。实际签名后再校验证书和应用标识。
    if ! security find-identity -p codesigning | awk -v pin="$identity" '
        toupper($2) == toupper(pin) { found=1 }
        END { exit !found }'; then
        echo "钥匙串中找不到指定的代码签名身份，请检查原证书及私钥。已停止打包。" >&2
        exit 1
    fi
else
    echo "用法：bash scripts/package-macos.sh [--ad-hoc]" >&2
    exit 1
fi

version=$(cat VERSION)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION 格式错误" >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=13.0
targets=(aarch64-apple-darwin x86_64-apple-darwin)
binaries=()
for target in "${targets[@]}"; do
    cargo build --locked --release --bin codex-remote --target "$target" --target-dir target
    binaries+=("target/$target/release/codex-remote")
done

# 在空目录中生成整个包。签名被拒绝或验签失败时，dist 中原有的可用版本仍然完整。
mkdir -p dist
stage="$(mktemp -d "dist/.macos.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Codex Remote.app"
contents="$app/Contents"
executable="$contents/MacOS/codex-remote"
archive="$stage/codex-remote-macos-universal.zip"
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
# 保留 codesign 按证书生成的指定要求，交给系统按签名者和稳定的应用标识识别后续构建。
# -R 是验签约束，不改写应用自身的指定要求。两个架构都必须由指定的证书签名。
codesign --force --sign "$identity" "$app"
verify=(--verify --strict --all-architectures --verbose=2)
if [[ "$identity" != "-" ]]; then
    verify+=(-R="identifier \"dev.codexremote.host\" and certificate leaf = H\"$identity\"")
fi
codesign "${verify[@]}" "$app"
ditto -c -k --norsrc --keepParent "$app" "$archive"
if [[ -d "dist/Codex Remote.app" ]]; then
    mv "dist/Codex Remote.app" "$stage/previous.app"
fi
mv "$app" "$archive" dist/
echo "已生成 dist/Codex Remote.app 和 dist/codex-remote-macos-universal.zip"
