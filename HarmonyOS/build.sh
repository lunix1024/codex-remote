#!/bin/zsh
# 在项目目录内构建。允许用 DEVECO_HOME 指定 Studio 的 Contents 目录，或解压后的
# command-line-tools。依赖和证书都使用当前用户已有配置，脚本不会安装到或操作真机。
set -eu
setopt pipefail
cd -- "${0:A:h}"
mode="${1:-debug}"
case "$mode" in
  debug|release) task=assembleHap ;;
  app) task=assembleApp; mode=release ;;
  check) task=check ;;
  # Hvigor 的调试包与发布包默认同名。批量构建时每次先核对并归档当前包，
  # 再调用下一次构建，避免两次拿到的其实都是最后一次产出的 release 包。
  all) exec node tools/packages.mjs ;;
  *) print -u2 '用法 ./build.sh [check|debug|release|app|all]'; exit 2 ;;
esac

# 单测刻意使用开发机的 Node。DevEco 内置版本可能还没有 stripTypeScriptTypes。
if [[ "$task" == check ]]; then
  node --input-type=module -e 'import { stripTypeScriptTypes } from "node:module";'
  node --test tests/*.test.mjs
  exit 0
fi

# 命令行工具可独立安装在当前用户目录，不修改系统 Node、Java 和登录 shell。
# 手动指定的 DEVECO_HOME 优先，其次是本机独立工具和两个常见的 Studio 安装目录。
default_home="$HOME/.local/share/harmonyos/command-line-tools"
if [[ ! -x "$default_home/bin/hvigorw" ]]; then
  default_home="/Applications/DevEco-Studio.app/Contents"
fi
if [[ ! -d "$default_home" && -d "/Applications/DevEco Studio.app/Contents" ]]; then
  default_home="/Applications/DevEco Studio.app/Contents"
fi
home_path="${DEVECO_HOME:-$default_home}"
if [[ -d "$home_path" ]]; then
  export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$home_path/sdk}"
  export PATH="$home_path/tools/node/bin:$home_path/tools/ohpm/bin:$home_path/tools/hvigor/bin:$home_path/bin:$PATH"
  if [[ -d "$home_path/jbr/Contents/Home" ]]; then
    export JAVA_HOME="$home_path/jbr/Contents/Home"
  elif [[ -d "$home_path/jdk/Contents/Home" ]]; then
    export JAVA_HOME="$home_path/jdk/Contents/Home"
  fi
fi
if ! command -v hvigorw >/dev/null || ! command -v ohpm >/dev/null; then
  print -u2 '未找到 HarmonyOS 的 hvigorw 和 ohpm。请安装 DevEco Studio 或用 DEVECO_HOME 指定华为命令行工具根目录。'
  print -u2 'OpenHarmony API 20 可做离线预览，但缺少 RemoteCommunicationKit、ScanKit 和正式打包工具。'
  exit 69
fi

# 优先构建指定产品的 entry。签名信息仅由用户在本机 DevEco 配置，缺少签名时
# 保留 Hvigor 自己生成的 unsigned 文件名，避免把未签名产物误认为可安装包。
ohpm install --all
if [[ "$task" == assembleHap ]]; then
  hvigorw --mode module -p product=default -p module=entry@default -p "buildMode=$mode" assembleHap --no-daemon
  find "entry/build/default/outputs" -name '*.hap' -type f -print
else
  hvigorw --mode project -p product=default -p "buildMode=$mode" assembleApp --no-daemon
  find "build/outputs" -name '*.app' -type f -print
fi
