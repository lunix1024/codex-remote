"""统一维护 EXE、安卓、网页及锁文件版本；只使用 Python 3.11+ 标准库。"""

import argparse
import json
import os
from pathlib import Path
import re
import sys
import tomllib


VERSION_PATTERN = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
MAX_ANDROID_BUILD = 2_100_000_000
FILES = (
    "VERSION",
    "Cargo.toml",
    "Cargo.lock",
    "APP/pubspec.yaml",
    "web/package.json",
    "web/package-lock.json",
)


def version_tuple(value: str) -> tuple[int, int, int]:
    """限制为项目采用的三段发行版本，拒绝四段号、前导零及标签前缀。"""
    if re.fullmatch(VERSION_PATTERN, value) is None:
        raise ValueError(f"版本号必须为三段数字，例如 0.3.0，收到：{value!r}")
    return tuple(int(part) for part in value.split("."))


def load_state(root: Path) -> tuple[dict[str, str], dict[str, str], int]:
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
    web = json.loads(texts["web/package.json"])
    web_lock = json.loads(texts["web/package-lock.json"])
    versions = {
        "VERSION": texts["VERSION"].strip(),
        "Cargo.toml": cargo["version"],
        "Cargo.lock": locked[0]["version"],
        "APP/pubspec.yaml": flutter[0][0],
        "web/package.json": web["version"],
        "web/package-lock.json": web_lock["version"],
        'web/package-lock.json packages[""]': web_lock["packages"][""]["version"],
    }
    for version in versions.values():
        version_tuple(version)
    return texts, versions, build_number


def check_versions(root: Path, tag: str | None = None) -> str:
    """只读检查各端版本；标签构建还必须与 VERSION 精确对应。"""
    _, versions, _ = load_state(root)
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


def encode_json(value: dict, original: str) -> str:
    """保留项目 JSON 的缩进、字段顺序和换行形式，避免无关差异。"""
    newline = "\r\n" if "\r\n" in original else "\n"
    return (json.dumps(value, ensure_ascii=False, indent=2) + "\n").replace("\n", newline)


def synchronize(root: Path, target: str | None = None, build_number: int | None = None) -> tuple[str, int, list[str]]:
    texts, versions, previous_build = load_state(root)
    target = target if target is not None else versions["VERSION"]
    target_tuple = version_tuple(target)
    # 统一版本也必须向前推进，防止把已安装或已分发的包意外改成较低版本。
    if any(target_tuple < version_tuple(value) for value in versions.values()):
        raise ValueError("目标版本低于某个现有版本，拒绝降级。")
    if build_number is not None:
        if not previous_build < build_number <= MAX_ANDROID_BUILD:
            raise ValueError("显式指定的安卓构建编号必须大于当前编号且不超过 2100000000。")
        next_build = build_number
    else:
        # 新的安卓版本自动递增一次；重复同步同一版本保持幂等，不消耗构建编号。
        next_build = previous_build + (target != versions["APP/pubspec.yaml"])
        if next_build > MAX_ANDROID_BUILD:
            raise ValueError("安卓构建编号已达到上限。")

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
        f"{target}+{next_build}", "APP/pubspec.yaml",
    )
    web = json.loads(texts["web/package.json"])
    web["version"] = target
    updated["web/package.json"] = encode_json(web, texts["web/package.json"])
    web_lock = json.loads(texts["web/package-lock.json"])
    web_lock["version"] = web_lock["packages"][""]["version"] = target
    updated["web/package-lock.json"] = encode_json(web_lock, texts["web/package-lock.json"])

    # 所有替换均成功后再落盘，只修改确实发生变化的文件。
    changed = [name for name in FILES if updated[name] != texts[name]]
    for name in changed:
        (root / name).write_bytes(updated[name].encode("utf-8"))
    return target, next_build, changed


def main() -> int:
    parser = argparse.ArgumentParser(description="同步或校验项目统一版本；安卓构建编号自动递增。")
    parser.add_argument("version", nargs="?", help="新的三段版本号；省略时读取 VERSION")
    parser.add_argument("--check", action="store_true", help="只校验，不修改任何文件")
    parser.add_argument("--tag", help="校验指定发布标签，例如 v0.3.0")
    parser.add_argument("--build-number", type=int, help="为同版本重新发包指定更大的安卓构建编号")
    args = parser.parse_args()
    if args.check and (args.version is not None or args.build_number is not None):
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
            version, number, changed = synchronize(root, args.version, args.build_number)
            print(f"统一版本：{version}；安卓内部构建编号：{number}。")
            print("已更新：" + ", ".join(changed) if changed else "版本已经一致，无需修改。")
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
