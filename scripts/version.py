"""统一维护主机、Flutter 和鸿蒙原生客户端版本，仅使用 Python 3.11+ 标准库。"""

import argparse
import json
import os
from pathlib import Path
import re
import sys
import tomllib


VERSION_PATTERN = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
# Flutter 的 ARM64 分包在内部编号上加 2000，最终 APK 的版本码仍要在安卓上限内。
MAX_ANDROID_BUILD = 2_100_000_000 - 2_000
# 鸿蒙 versionCode 的上限取自 SDK 的 app 清单校验规则。已有 HAP 的编号独立于安卓。
MAX_HARMONY_BUILD = 2_147_483_647
HARMONY_APP = "HarmonyOS/AppScope/app.json5"
HARMONY_PACKAGES = ("HarmonyOS/oh-package.json5", "HarmonyOS/entry/oh-package.json5")
FILES = (
    "VERSION",
    "Cargo.toml",
    "Cargo.lock",
    "APP/pubspec.yaml",
    HARMONY_APP,
    *HARMONY_PACKAGES,
)


def version_tuple(value: str) -> tuple[int, int, int]:
    """限制为项目采用的三段发行版本，拒绝四段号、前导零及标签前缀。"""
    if not isinstance(value, str) or re.fullmatch(VERSION_PATTERN, value) is None:
        raise ValueError(f"版本号必须为三段数字，例如 0.3.0，收到：{value!r}")
    return tuple(int(part) for part in value.split("."))


def harmony_manifest(text: str, name: str) -> dict:
    """本工程的 JSON5 清单也由 Node 的 JSON.parse 读取，校验时使用相同的 JSON 子集。"""
    def unique_fields(pairs):
        # 标准库默认只保留最后一个重名字段。若不拒绝重复键，检查与替换可能定位到不同的值。
        obj = dict(pairs)
        if len(obj) != len(pairs):
            raise ValueError(f"{name} 包含重复字段。")
        return obj

    obj = json.loads(text, object_pairs_hook=unique_fields)
    if name == HARMONY_APP and isinstance(obj, dict):
        obj = obj.get("app")
    if not isinstance(obj, dict):
        raise ValueError(f"{name} 缺少有效的版本配置。")
    return obj


def load_state(root: Path) -> tuple[dict[str, str], dict[str, str], int, int]:
    """先解析所有文件，任何文件损坏都在写入前报告，避免只更新一部分版本。"""
    # 通过字节读取保留原来的换行形式；写回时显式使用无 BOM 的 UTF-8。
    texts = {name: (root / name).read_bytes().decode("utf-8") for name in FILES}
    cargo = tomllib.loads(texts["Cargo.toml"])["package"]
    locked = [
        package for package in tomllib.loads(texts["Cargo.lock"])["package"]
        if package["name"] == cargo["name"]
    ]
    if len(locked) != 1:
        raise ValueError("Cargo.lock 必须恰好包含一个当前项目的包记录。")
    flutter = re.findall(
        rf"^version:[ \t]*({VERSION_PATTERN})\+([1-9][0-9]*)[ \t]*\r?$",
        texts["APP/pubspec.yaml"], re.MULTILINE,
    )
    if len(flutter) != 1:
        raise ValueError("APP/pubspec.yaml 必须包含一行 version: 三段版本号+正整数构建编号。")
    build_number = int(flutter[0][1])
    if not 1 <= build_number <= MAX_ANDROID_BUILD:
        raise ValueError("安卓构建编号超出有效范围。")
    app = harmony_manifest(texts[HARMONY_APP], HARMONY_APP)
    harmony_build = app.get("versionCode")
    # Python 的 bool 是 int 子类，不能把 JSON 的 true 当作构建号 1。
    if type(harmony_build) is not int or not 1 <= harmony_build <= MAX_HARMONY_BUILD:
        raise ValueError(f"{HARMONY_APP} 的 versionCode 必须是 1 到 {MAX_HARMONY_BUILD} 的整数。")
    versions = {
        "VERSION": texts["VERSION"].strip(),
        "Cargo.toml": cargo["version"],
        "Cargo.lock": locked[0]["version"],
        "APP/pubspec.yaml": flutter[0][0],
        HARMONY_APP: app.get("versionName"),
        **{name: harmony_manifest(texts[name], name).get("version") for name in HARMONY_PACKAGES},
    }
    for version in versions.values():
        version_tuple(version)
    return texts, versions, build_number, harmony_build


def check_versions(root: Path, tag: str | None = None) -> str:
    """只读检查各端版本；标签构建还必须与 VERSION 精确对应。"""
    _, versions, _, _ = load_state(root)
    target = versions["VERSION"]
    problems = [f"{name}: {value}，应为 {target}" for name, value in versions.items() if value != target]
    if tag is not None and tag != f"v{target}":
        problems.append(f"发布标签 {tag!r} 与 VERSION 不一致，应为 v{target}。")
    if problems:
        raise ValueError("版本校验失败：\n" + "\n".join(problems))
    return target


def replace_once(text: str, pattern: str, value: str, name: str) -> str:
    """只替换已定位的版本字段；模板不匹配时停止，不猜测或改写其他配置。"""
    updated, count = re.subn(pattern, lambda match: match[1] + value + match[2], text)
    if count != 1:
        raise ValueError(f"无法唯一定位 {name} 的版本字段。")
    return updated


def next_build(platform: str, previous: int, requested: int | None, changed: bool, maximum: int) -> int:
    """各平台只在自己的应用版本变化时自动加一。同版重打允许单独指定更大的内部编号。"""
    if requested is not None:
        if type(requested) is not int or not previous < requested <= maximum:
            raise ValueError(f"显式指定的{platform}构建编号必须大于当前编号且不超过 {maximum}。")
        return requested
    if changed and previous == maximum:
        raise ValueError(f"{platform}构建编号已达到上限。")
    return previous + int(changed)


def synchronize(root: Path, target: str | None = None, build_number: int | None = None,
                harmony_build_number: int | None = None) -> tuple[str, int, list[str]]:
    texts, versions, previous_build, previous_harmony = load_state(root)
    target = target if target is not None else versions["VERSION"]
    target_tuple = version_tuple(target)
    # 统一版本也必须向前推进，防止把已安装或已分发的包意外改成较低版本。
    if any(target_tuple < version_tuple(value) for value in versions.values()):
        raise ValueError("目标版本低于某个现有版本，拒绝降级。")
    android_build = next_build("安卓", previous_build, build_number,
                               target != versions["APP/pubspec.yaml"], MAX_ANDROID_BUILD)
    harmony_build = next_build("鸿蒙", previous_harmony, harmony_build_number,
                               target != versions[HARMONY_APP], MAX_HARMONY_BUILD)

    updated = dict(texts)
    updated["VERSION"] = target + "\n"
    updated["Cargo.toml"] = replace_once(
        texts["Cargo.toml"], r'(?ms)(^\[package\]\r?\n(?:(?!^\[).)*?^version[ \t]*=[ \t]*")[^"]+(")',
        target, "Cargo.toml",
    )
    package_name = re.escape(tomllib.loads(texts["Cargo.toml"])["package"]["name"])
    updated["Cargo.lock"] = replace_once(
        texts["Cargo.lock"],
        rf'(?m)(^\[\[package\]\]\r?\nname[ \t]*=[ \t]*"{package_name}"\r?\nversion[ \t]*=[ \t]*")[^"]+(")',
        target, "Cargo.lock 当前项目",
    )
    updated["APP/pubspec.yaml"] = replace_once(
        texts["APP/pubspec.yaml"], rf"(?m)(^version:[ \t]*){VERSION_PATTERN}\+[1-9][0-9]*([ \t]*\r?$)",
        f"{target}+{android_build}", "APP/pubspec.yaml",
    )
    # 只改应用版本字段，保留模型版本、依赖、缩进和换行。两份 oh-package 不参与内部编号递增。
    updated[HARMONY_APP] = replace_once(
        texts[HARMONY_APP], r'("versionName"\s*:\s*")[^"]+(")', target, HARMONY_APP,
    )
    updated[HARMONY_APP] = replace_once(
        updated[HARMONY_APP], r'("versionCode"\s*:\s*)[0-9]+(\s*[,}])', str(harmony_build), HARMONY_APP,
    )
    for name in HARMONY_PACKAGES:
        updated[name] = replace_once(texts[name], r'("version"\s*:\s*")[^"]+(")', target, name)

    # 所有替换均成功后再落盘，只修改确实发生变化的文件。
    changed = [name for name in FILES if updated[name] != texts[name]]
    for name in changed:
        (root / name).write_bytes(updated[name].encode("utf-8"))
    return target, android_build, changed


def main() -> int:
    parser = argparse.ArgumentParser(description="同步或校验项目统一版本，安卓和鸿蒙构建编号独立递增。")
    parser.add_argument("version", nargs="?", help="新的三段版本号；省略时读取 VERSION")
    parser.add_argument("--check", action="store_true", help="只校验，不修改任何文件")
    parser.add_argument("--tag", help="校验指定发布标签，例如 v0.3.0")
    parser.add_argument("--build-number", type=int, help="为同版本重新发包指定更大的安卓构建编号")
    parser.add_argument("--harmony-build-number", type=int, help="为同版本重新发包指定更大的鸿蒙 versionCode")
    args = parser.parse_args()
    if args.check and any(v is not None for v in (args.version, args.build_number, args.harmony_build_number)):
        parser.error("--check 不能同时更新版本或构建编号。")
    if args.tag is not None and not args.check:
        parser.error("--tag 只能与 --check 一起使用。")
    root = Path(__file__).resolve().parents[1]
    try:
        if args.check:
            # GitHub 标签构建自动校验标签，分支构建与本机检查不会误用分支名称。
            tag = args.tag
            if tag is None and os.environ.get("GITHUB_REF_TYPE") == "tag":
                tag = os.environ.get("GITHUB_REF_NAME", "")
            version = check_versions(root, tag)
            print(f"版本校验通过：{version}" + (f"，标签 {tag}" if tag is not None else ""))
        else:
            version, number, changed = synchronize(root, args.version, args.build_number, args.harmony_build_number)
            harmony = harmony_manifest((root / HARMONY_APP).read_text(encoding="utf-8"), HARMONY_APP)
            print(f"统一版本 {version}，安卓内部编号 {number}，鸿蒙内部编号 {harmony['versionCode']}。")
            print("已更新：" + ", ".join(changed) if changed else "版本已经一致，无需修改。")
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
