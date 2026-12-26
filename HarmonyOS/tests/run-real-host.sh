#!/bin/sh
# 在仓库任意位置执行本脚本即可。需要 Node 22.13+、项目 Rust 工具链和 Cargo.lock
# 对应的本地依赖。首次可在仓库根目录执行 cargo fetch --locked，联调本身完全离线。
set -eu
cd "$(dirname "$0")/../.."
root="$(pwd -P)"

# Harness 与 Backend 属于 http_contract 单个测试模块的私有类型。将现有合同测试和
# 联调入口拼入临时 crate，可以同步复用最新 fixture，无需给生产库暴露测试接口，也不会
# 在开发者正编辑的 tests/ 下新增、覆盖或移动文件。单独保留编译缓存以便重复联调。
work="$(mktemp -d "${TMPDIR:-/tmp}/codex-harmony-host.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/tests" "$work/tmp"
cp -R Cargo.toml Cargo.lock build.rs src assets "$work/"
cat tests/http_contract.rs HarmonyOS/tests/real-host.rs > "$work/tests/harmony_host.rs"

# Rust 主机和模拟桌面都动态绑定 127.0.0.1。测试任何时候都不应把临时凭据交给代理，
# 也不读取开发者的主机配置。所有 fixture 均随临时目录回收，失败、中断也执行清理。
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy NODE_USE_ENV_PROXY
export NO_PROXY='*' no_proxy='*' TMPDIR="$work/tmp"
export HARMONY_TEST_CLIENT="$root/HarmonyOS/tests/real-host.mjs"
cargo test --offline --locked --manifest-path "$work/Cargo.toml" \
  --target-dir "$root/target/harmony-host" --test harmony_host harmony_real_host \
  -- --exact --ignored --nocapture
