#!/bin/bash
# 比较两个已打包版本的更新身份。只读取应用，无需访问签名私钥或启动主机。
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "用法：bash scripts/test-macos-signing.sh <旧版.app> <新版.app>" >&2
    exit 1
fi

verify_update() {
    local original="$1" candidate="$2" requirement
    # codesign 的临时签名会输出以 # 开头的推导规则。即使两次恰好构建出相同字节，
    # 也不能把依赖 cdhash 的身份当成可跨版本复用的证书签名。
    requirement="$(codesign -d -r- "$original" 2>&1 | sed -n 's/^designated => //p')"
    if [[ -z "$requirement" || "$requirement" == *cdhash* ]]; then
        echo "应用没有稳定的签名身份：$original" >&2
        exit 1
    fi
    # 各自验签成功并不能证明互认。模拟系统保存旧版指定要求、再用它检查新版的过程。
    codesign --verify --all-architectures --strict --verbose=2 \
        -R="identifier \"dev.codexremote.host\" and ($requirement)" "$candidate"
}

verify_update "$1" "$2"
verify_update "$2" "$1"
echo "两个版本的签名身份兼容。"
