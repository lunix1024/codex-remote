"""检查即将公开的鸿蒙 Release HAP，仅使用 Python 标准库。"""

import argparse
import json
from pathlib import Path
import re
import struct
import zipfile


HAP_NAME = "codex-remote-client-harmonyos-unsigned.hap"
BUNDLE = "dev.codexremote.client"
# 只开放当前发布包需要的资源。原始文件和配置采用明确清单，防止一份设备信息
# 或签名配置混入 resources 后，仅因为后缀也是 JSON 就跟着发到 GitHub。
PUBLIC_FILES = {
    "module.json", "pack.info", "ets/modules.abc", "resources.index",
    "resources/rawfile/privacy.md", "resources/base/media/app_layered_image.json",
    "resources/base/profile/main_pages.json", "resources/base/profile/network_config.json",
}
MEDIA = re.compile(r"resources/base/media/[\w-]+\.(?:png|svg)")


def verify_hap(path: Path, tag: str, build: int | None = None) -> None:
    """打包后和发布前均检查实际产物，防止拿错同名的调试包或真机签名包。"""
    try:
        with path.open("rb") as src, zipfile.ZipFile(src) as archive:
            if not archive.infolist() or archive.testzip() is not None:
                raise ValueError("鸿蒙 HAP 为空或校验失败。")

            # HAP 签名块不属于 ZIP 文件条目，普通解压和 CRC 校验无法识别。
            # 本项目 SDK 生成的未签名包最后一个成员紧接中央目录。根据本地头部中
            # 的名称和扩展字段长度定位数据末端，不依赖中央目录中的同名字段长度。
            last = max(archive.infolist(), key=lambda item: item.header_offset)
            src.seek(last.header_offset + 26)
            name_size, extra_size = struct.unpack("<HH", src.read(4))
            end = last.header_offset + 30 + name_size + extra_size + last.compress_size
            if end != archive.start_dir:
                raise ValueError("鸿蒙 HAP 含签名块或无法识别的尾部数据，拒绝公开。")

            names = archive.namelist()
            if len(names) != len(set(names)):
                raise ValueError("鸿蒙 HAP 含重名条目。")
            if any(name not in PUBLIC_FILES and not MEDIA.fullmatch(name) for name in names):
                raise ValueError("鸿蒙 HAP 含未预期的文件，请检查构建产物。")
            if not archive.getinfo("ets/modules.abc").file_size or not archive.getinfo("resources.index").file_size:
                raise ValueError("鸿蒙 HAP 的字节码或资源索引为空。")

            manifest = json.loads(archive.read("module.json"))
            app, module = manifest["app"], manifest["module"]
            packed = json.loads(archive.read("pack.info"))["summary"]["app"]
            if (app["bundleName"] != BUNDLE or packed["bundleName"] != BUNDLE or
                    module["type"] != "entry" or module["name"] != "entry" or module["mainElement"] != "EntryAbility"):
                raise ValueError("鸿蒙 HAP 包名或入口不匹配。")
            if app["buildMode"] != "release" or app["debug"] is not False:
                raise ValueError("鸿蒙 HAP 必须使用 Release 构建。")
            if f"v{app['versionName']}" != tag or packed["version"]["name"] != app["versionName"]:
                raise ValueError("鸿蒙 HAP 的 versionName 与发布版本不一致。")
            code = app["versionCode"]
            if (type(code) is not int or code <= 0 or packed["version"]["code"] != code or
                    (build is not None and code != build)):
                raise ValueError("鸿蒙 HAP 的 versionCode 无效或与源码不一致。")
    except (zipfile.BadZipFile, KeyError, TypeError, struct.error, json.JSONDecodeError) as error:
        raise ValueError("鸿蒙 HAP 归档或清单格式不正确。") from error


def main() -> None:
    parser = argparse.ArgumentParser(description="按源码版本校验未签名的鸿蒙 Release HAP")
    parser.add_argument("hap", type=Path)
    parser.add_argument("manifest", type=Path, help="HarmonyOS/AppScope/app.json5")
    args = parser.parse_args()
    try:
        app = json.loads(args.manifest.read_text(encoding="utf-8"))["app"]
        if app["bundleName"] != BUNDLE:
            raise ValueError("工程包名与公开客户端不匹配。")
        verify_hap(args.hap, f"v{app['versionName']}", app["versionCode"])
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.error(str(error))
    print(f"未签名 Release HAP 校验通过，版本 {app['versionName']}（{app['versionCode']}）")


if __name__ == "__main__":
    main()
