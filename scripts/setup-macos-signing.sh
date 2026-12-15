#!/bin/bash
# 一台 Mac 只需初始化一次。打包时只读取固定指纹，不会因为钥匙串锁定或证书丢失而另建身份。
set -euo pipefail
umask 077
name="Codex Remote Local Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
config="$HOME/.config/codex-remote/macos-signing-identity"

if [[ -e "$config" ]]; then
    echo "已有本机签名配置，保留原指纹：$config"
    exit 0
fi
[[ -f "$keychain" ]] || { echo "找不到当前用户的登录钥匙串。" >&2; exit 1; }
# 配置文件可能单独被删除。存在同名证书时让用户核对指纹，避免产生两个同名身份。
if /usr/bin/security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "已存在 ${name}，请用 security find-identity -p codesigning 核对原指纹并写回 ${config}。" >&2
    exit 1
fi

mkdir -p "$(dirname "$config")"
temp="$(mktemp -d "${TMPDIR:-/tmp}/codex-remote-cert.XXXXXXXX")"
trap 'rm -rf -- "$temp"' EXIT
trap 'exit 1' HUP INT TERM

# 仅创建代码签名用途的终端证书，不授予 CA 能力，也不将它添加到受信任根证书列表。
# 系统自带的 LibreSSL 能生成 security import 可读的 PKCS#12。中间私钥以随机口令加密，
# 口令通过文件描述符交给 openssl；临时文件位于仅当前用户可读写的独立目录。
password="$(/usr/bin/openssl rand -hex 32)"
/usr/bin/openssl req -new -x509 -sha256 -newkey rsa:3072 -days 3650 -subj "/CN=$name" \
    -addext 'basicConstraints=critical,CA:FALSE' -addext 'keyUsage=critical,digitalSignature' \
    -addext 'extendedKeyUsage=critical,codeSigning' \
    -keyout "$temp/key.pem" -passout fd:3 -out "$temp/cert.pem" 3<<<"$password"
/usr/bin/openssl pkcs12 -export -inkey "$temp/key.pem" -in "$temp/cert.pem" \
    -out "$temp/identity.p12" -passin fd:3 -passout fd:4 3<<<"$password" 4<<<"$password"
fingerprint="$(/usr/bin/openssl x509 -in "$temp/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')"
[[ "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]] || { echo "无法读取证书指纹。" >&2; exit 1; }

# 只允许 codesign 直接使用新私钥，禁止导出，不更改登录钥匙串内其他密钥的访问控制。
# 导入成功后才保存公开指纹，避免留下指向不存在身份的配置。
/usr/bin/security import "$temp/identity.p12" -k "$keychain" -P "$password" -x -T /usr/bin/codesign
(set -C; printf '%s\n' "$fingerprint" > "$config")
echo "已创建 ${name}，指纹保存在 ${config}。"
