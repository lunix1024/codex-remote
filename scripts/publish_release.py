"""从 dist 发布五个程序包。下载链接、校验文件和上传列表共用一份清单。"""
import hashlib
import json
import os
from pathlib import Path
import subprocess

from verify_hap import HAP_NAME, verify_hap


PACKAGES = {
    "codex-remote.exe": ("主机", "Windows x64", "双击运行，等待“服务已就绪”"),
    "codex-remote-macos-universal.zip": (
        "主机", "macOS 13+（M 系列和 Intel 通用）", "解压后将 Codex Remote.app 拖到“应用程序”"),
    "codex-remote-client-windows-x64.zip": (
        "客户端", "Windows x64 便携版", "完整解压，运行 `codex_remote_client.exe`，粘贴连接链接"),
    "codex-remote-client.apk": ("客户端", "Android 7.0+（ARM64）", "安装后扫码或粘贴连接链接"),
    HAP_NAME: ("客户端", "HarmonyOS 5.0.5+（手机、平板）", "**未签名 HAP**，真机安装前须自行签名"),
}
CHECKSUMS = "SHA256SUMS.txt"
NOTES_DIR = Path(__file__).resolve().parent / "release-notes"
START = "<!-- codex-remote:downloads -->"
END = "<!-- /codex-remote:downloads -->"


def notes(repo, tag, previous=""):
    base = f"https://github.com/{repo}/releases/download/{tag}"
    rows = [
        START,
        "## 该下载哪个文件？",
        "",
        "在已登录 Codex 的电脑上运行 **主机**，在用来远程操作的设备上打开 **客户端**。"
        "两端请选择同一版本。",
        "",
        "| 用途 | 设备 | 点击下载 | 使用方法 |",
        "| --- | --- | --- | --- |",
    ]
    for name, (role, system, how) in PACKAGES.items():
        rows.append(f"| {role} | {system} | [{name}]({base}/{name}) | {how} |")
    rows += [
        "",
        "例如，用另一台 Windows 电脑控制 Mac 时，Mac 下载通用主机包，Windows 下载便携客户端。",
        "",
        "Mac 主机已在 M 系列上验证，Intel 尚未实机联调。主机需要兼容的 Codex App。",
        "",
        "鸿蒙真机安装请使用自己的调试证书和包含目标设备的调试 Profile，覆盖升级时沿用原签名密钥。"
        f"[查看鸿蒙安装说明](https://github.com/{repo}/blob/{tag}/HarmonyOS/README.md#安装和签名)",
        "",
        f"[下载 SHA-256 校验文件]({base}/{CHECKSUMS})（可选）",
        END,
    ]
    guide = "\n".join(rows)
    # 重跑标签时只替换下载区，保留维护者填写的说明和 GitHub 自动生成的更新记录。
    before, found, rest = previous.partition(START)
    if found and END in rest:
        return before + guide + rest.partition(END)[2]
    # 发布任务只检出 scripts，并在 dist 中运行。按当前标签从脚本目录读取中文说明，
    # 首次发布时放在下载表后面。重跑优先保留已有正文，避免重复追加或覆盖手工编辑。
    changes = NOTES_DIR / f"{tag}.md"
    if not previous and changes.is_file():
        previous = changes.read_text(encoding="utf-8").strip()
    return guide + "\n\n" + previous


def publish(repo, tag):
    # 收集产物后再次检查最终分发包。文件损坏、误签名或标签不符时，不修改现有 Release。
    verify_hap(Path(HAP_NAME), tag)
    checksums = []
    for name in PACKAGES:
        with Path(name).open("rb") as src:
            if not os.fstat(src.fileno()).st_size:
                raise ValueError(f"构建产物为空：{name}")
            checksums.append(f"{hashlib.file_digest(src, 'sha256').hexdigest()}  {name}\n")
    Path(CHECKSUMS).write_text("".join(checksums), encoding="ascii", newline="\n")

    current = subprocess.run(["gh", "release", "view", tag, "--json", "body"],
                             stdout=subprocess.PIPE)
    if current.returncode == 0:
        body = notes(repo, tag, json.loads(current.stdout)["body"] or "")
        subprocess.run(["gh", "release", "upload", tag, *PACKAGES, CHECKSUMS, "--clobber"],
                       check=True)
        subprocess.run(["gh", "release", "edit", tag, "--notes-file", "-"],
                       input=body.encode("utf-8"), check=True)
    else:
        subprocess.run(["gh", "release", "create", tag, *PACKAGES, CHECKSUMS,
                        "--verify-tag", "--title", tag, "--generate-notes",
                        "--notes", notes(repo, tag)], check=True)


if __name__ == "__main__":
    publish(os.environ["GH_REPO"], os.environ["RELEASE_TAG"])
