"""把 GitHub Actions Secrets 还原为本机 Gradle 同样使用的签名文件。"""

import base64
import binascii
import os
from pathlib import Path


def escape_property(value: str) -> str:
    """按 Java Properties 规则转义，确保空格、反斜杠和中文口令不会变化。"""
    special = {"\\": "\\\\", "\n": "\\n", "\r": "\\r", "\t": "\\t", "\f": "\\f", " ": "\\ "}
    result = []
    for character in value:
        if character in special:
            result.append(special[character])
        elif 0x21 <= ord(character) <= 0x7E:
            result.append(character)
        else:
            # Properties.load 按 UTF-16 转义读取；非 BMP 字符要分别写出代理对。
            encoded = character.encode("utf-16-be")
            result.extend(
                f"\\u{int.from_bytes(encoded[index:index + 2], 'big'):04x}"
                for index in range(0, len(encoded), 2)
            )
    return "".join(result)


def main() -> None:
    required = (
        "ANDROID_KEYSTORE_BASE64",
        "ANDROID_STORE_PASSWORD",
        "ANDROID_KEY_ALIAS",
        "ANDROID_KEY_PASSWORD",
    )
    missing = [name for name in required if not os.environ.get(name)]
    if missing:
        # 错误只列出缺少的变量名，不回显密码或 Base64 密钥内容。
        raise SystemExit("缺少 GitHub Actions Secrets：" + ", ".join(missing))
    try:
        keystore = base64.b64decode(
            "".join(os.environ["ANDROID_KEYSTORE_BASE64"].split()), validate=True
        )
    except (ValueError, binascii.Error):
        raise SystemExit("ANDROID_KEYSTORE_BASE64 不是有效的 Base64 密钥文件。") from None
    if not keystore:
        raise SystemExit("ANDROID_KEYSTORE_BASE64 解码后的密钥文件为空。")

    android = Path(__file__).resolve().parents[2] / "APP" / "android"
    values = {
        "storeFile": "codex-remote-release.jks",
        "storePassword": os.environ["ANDROID_STORE_PASSWORD"],
        "keyAlias": os.environ["ANDROID_KEY_ALIAS"],
        "keyPassword": os.environ["ANDROID_KEY_PASSWORD"],
    }
    properties = "".join(f"{name}={escape_property(value)}\n" for name, value in values.items())
    files = {
        android / "codex-remote-release.jks": keystore,
        android / "key.properties": properties.encode("ascii"),
    }
    if any(path.exists() for path in files):
        raise SystemExit("签名文件已存在，停止以免覆盖本机密钥或口令。")
    for path, content in files.items():
        # 独占创建并限制权限，防止误覆盖；文件只在当前 CI 作业内使用。
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(content)
    print("正式签名文件已还原，未输出密钥或密码。")


if __name__ == "__main__":
    main()
